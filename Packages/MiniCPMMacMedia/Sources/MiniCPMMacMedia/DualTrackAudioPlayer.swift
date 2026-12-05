import AVFoundation
import Darwin
import Foundation
import MiniCPMDuplexCore

/// Streams the recorder's two raw PCM tracks through a shared playback clock.
@MainActor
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
                for i in 0..<(count / 2) {
                    let value = pcm.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                    samples[i] = Float(Int16(littleEndian: value)) / 32_768
                }
            }
            remaining -= count
            return buffer
        }
    }

    private enum PlaybackError: LocalizedError {
        case invalidPCM
        var errorDescription: String? { "双轨录音不是有效的单声道 PCM16 文件，或播放期间文件已损坏。" }
    }

    public private(set) var isPlaying = false
    public private(set) var lastError: (any Error)?
    private let directory: URL
    private var engine: AVAudioEngine?
    private var tracks: [Track] = []
    private var generation: UInt64 = 0

    public init(recordingsDirectory: URL) { directory = recordingsDirectory }

    public func play(_ ref: DualTrackRecordingRef) throws {
        stop()
        lastError = nil
        let tracks = try [
            Track(directory: directory, filename: ref.userTrackFilename, rate: 16_000),
            Track(directory: directory, filename: ref.modelTrackFilename, rate: 24_000),
        ]
        guard tracks.contains(where: { !$0.finished }) else { return }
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
        } catch {
            stop()
            throw error
        }
    }

    public func play() throws {
        guard let engine, !isPlaying else { return }
        try engine.start()
        isPlaying = true
    }

    public func pause() {
        engine?.pause()
        isPlaying = false
    }

    public func stop() {
        generation &+= 1
        engine?.stop()
        engine = nil
        tracks = []
        isPlaying = false
    }

    isolated deinit { stop() }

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
}
