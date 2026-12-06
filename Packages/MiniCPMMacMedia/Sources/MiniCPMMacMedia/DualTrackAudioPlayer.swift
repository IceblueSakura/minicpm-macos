import AVFoundation
import Darwin
import Foundation
import MiniCPMDuplexCore
import Observation

/// Streams the recorder's two raw PCM tracks through a shared playback clock.
@MainActor
@Observable
public final class DualTrackAudioPlayer {
    private final class Track {
        let node = AVAudioPlayerNode()
        let file: FileHandle
        let format: AVAudioFormat
        var remaining: Int
        var finished: Bool

        init(directory: URL, filename: String, rate: Double) throws {
            try DualTrackRecorder.validateRelativeFilename(filename)
            let url = directory.appendingPathComponent(filename)
            // Do not follow a symlink or block on a non-regular file named by the recording ref.
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  let size = Int(exactly: info.st_size), size >= 0, size.isMultiple(of: 2),
                  let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
                close(fd)
                throw PlaybackError.invalidPCM
            }
            self.file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            self.format = format
            remaining = size
            finished = size == 0
        }

        func readBuffer() throws -> AVAudioPCMBuffer? {
            guard remaining > 0 else { return nil }
            let count = min(remaining, Int(format.sampleRate) * 2)
            guard let bytes = try file.read(upToCount: count), bytes.count == count,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count / 2)),
                  let samples = buffer.floatChannelData?[0] else { throw PlaybackError.invalidPCM }
            buffer.frameLength = buffer.frameCapacity
            bytes.withUnsafeBytes { (pcm: UnsafeRawBufferPointer) in
                _ = PCM16Codec.decodeLE(pcm, byteOffset: 0, into: samples, frameCount: count / 2)
            }
            remaining -= count
            return buffer
        }
    }

    private enum PlaybackError: LocalizedError {
        case invalidPCM
        var errorDescription: String? { "无法播放这段通话录音，录音文件可能已损坏。" }
    }

    public private(set) var isPlaying = false
    public private(set) var playingRecordingID: UUID?
    public private(set) var elapsedSeconds: Double = 0
    public private(set) var durationSeconds: Double = 0
    public private(set) var lastError: (any Error)?

    public var currentProgress: RecordingPlaybackProgress? {
        guard let playingRecordingID else { return nil }
        return RecordingPlaybackProgress(
            recordingID: playingRecordingID,
            isPlaying: isPlaying,
            elapsedSeconds: elapsedSeconds,
            durationSeconds: durationSeconds
        )
    }

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var tracks: [Track] = []
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var progressTask: Task<Void, Never>?

    public init(recordingsDirectory: URL) { directory = recordingsDirectory }

    public func togglePlayPause(_ ref: DualTrackRecordingRef) throws {
        if playingRecordingID == ref.id, engine != nil {
            if isPlaying { pause() } else { try play() }
        } else {
            try play(ref)
        }
    }

    public func play(_ ref: DualTrackRecordingRef) throws {
        stop()
        lastError = nil
        let tracks = try [
            Track(directory: directory, filename: ref.userTrackFilename, rate: 16_000),
            Track(directory: directory, filename: ref.modelTrackFilename, rate: 24_000),
        ]
        guard tracks.contains(where: { !$0.finished }) else { return }
        let userDuration = Double(tracks[0].remaining / 2) / 16_000.0
        let modelDuration = Double(tracks[1].remaining / 2) / 24_000.0
        durationSeconds = max(Double(ref.durationSeconds), userDuration, modelDuration)
        elapsedSeconds = 0
        playingRecordingID = ref.id

        let engine = AVAudioEngine()
        self.engine = engine
        self.tracks = tracks
        do {
            for (index, track) in tracks.enumerated() where !track.finished {
                engine.attach(track.node)
                try engine.connectNode(track.node, to: engine.mainMixerNode, format: track.format)
                track.node.volume = 0.5
                try schedule(index)
                try schedule(index)
            }
            try engine.start()
            let start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.025))
            for track in tracks where !track.finished { try track.node.playAudio(at: start) }
            isPlaying = true
            startProgressTimer()
        } catch {
            stop()
            throw error
        }
    }

    public func play() throws {
        guard let engine, !isPlaying else { return }
        try engine.start()
        isPlaying = true
        startProgressTimer()
    }

    public func pause() {
        engine?.pause()
        isPlaying = false
        progressTask?.cancel()
        progressTask = nil
    }

    public func stop() {
        generation &+= 1
        progressTask?.cancel()
        progressTask = nil
        engine?.stop()
        engine = nil
        tracks = []
        isPlaying = false
        playingRecordingID = nil
        elapsedSeconds = 0
        durationSeconds = 0
    }

    isolated deinit {
        progressTask?.cancel()
        engine?.stop()
    }

    public func waveformSamples(for ref: DualTrackRecordingRef, barCount: Int = 72) -> [WaveLevelSample] {
        guard barCount > 0 else { return [] }
        let userBins = readPeaks(filename: ref.userTrackFilename, barCount: barCount)
        let modelBins = readPeaks(filename: ref.modelTrackFilename, barCount: barCount)
        return (0..<barCount).map { idx in
            let you = idx < userBins.count ? userBins[idx] : 0
            let model = idx < modelBins.count ? modelBins[idx] : 0
            return WaveLevelSample(you: you, model: model, overlap: you > 0.08 && model > 0.08)
        }
    }

    private func startProgressTimer() {
        progressTask?.cancel()
        let token = generation
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, self.generation == token, self.isPlaying else { return }
                self.elapsedSeconds = min(self.durationSeconds, self.elapsedSeconds + 0.1)
            }
        }
    }

    private func schedule(_ index: Int) throws {
        let track = tracks[index]
        guard let buffer = try track.readBuffer() else { return }
        let isFinal = track.remaining == 0
        let token = generation
        track.node.scheduleBuffer(buffer, completionCallbackType: isFinal ? .dataPlayedBack : .dataConsumed) { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if isFinal {
                    self.tracks[index].finished = true
                    if self.tracks.allSatisfy(\.finished) { self.stop() }
                } else {
                    do { try self.schedule(index) } catch {
                        self.lastError = error
                        self.stop()
                    }
                }
            }
        }
    }

    private func readPeaks(filename: String, barCount: Int) -> [Double] {
        guard (try? DualTrackRecorder.validateRelativeFilename(filename)) != nil else {
            return Array(repeating: 0, count: barCount)
        }
        let url = directory.appendingPathComponent(filename)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return Array(repeating: 0, count: barCount) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              let size = Int(exactly: info.st_size), size >= 2 else {
            return Array(repeating: 0, count: barCount)
        }
        let totalSamples = size / 2
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var bins = [Double](repeating: 0, count: barCount)
        let samplesPerBin = max(1, totalSamples / barCount)
        let bytesPerBin = samplesPerBin * 2
        for bin in 0..<barCount {
            let offset = UInt64(bin * bytesPerBin)
            guard offset < UInt64(size) else { break }
            try? handle.seek(toOffset: offset)
            let chunkBytes = min(bytesPerBin, min(16_384, size - Int(offset)))
            guard let data = try? handle.read(upToCount: chunkBytes), data.count >= 2 else { continue }
            let count = data.count / 2
            let rms = data.withUnsafeBytes { raw -> Double in
                guard let base = raw.baseAddress else { return 0 }
                let ptr = base.assumingMemoryBound(to: Int16.self)
                return PCM16Codec.rms(UnsafeBufferPointer(start: ptr, count: count))
            }
            bins[bin] = min(1, rms * 2.6)
        }
        return bins
    }
}
