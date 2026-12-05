import AVFoundation
import Foundation

/// AVAudioEngine owns the tap's callback thread. The converter and pending data
/// stay under this lock; only value snapshots leave the callback thread.
final class MicrophoneTap: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private var converted: AVAudioPCMBuffer?
    private var live = AudioChunkAccumulator()
    private var ordinaryRecording: AudioChunkAccumulator?
    private var liveUnits: [Data] = []
    private var recordingUnits: [Data] = []

    init?(format: AVAudioFormat, muted: Bool, recordsMicrophone: Bool) {
        guard let pcm16k = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: pcm16k) else { return nil }
        self.converter = converter
        converter.downmix = true
        converter.primeMethod = .none
        live.isMuted = muted
        if recordsMicrophone { ordinaryRecording = AudioChunkAccumulator() }
    }

    func install(on input: AVAudioInputNode, format: AVAudioFormat) throws {
        let frames = AVAudioFrameCount(ceil(format.sampleRate / 10)) // macOS 27 minimum: 100 ms.
        try input.installAudioTap(onBus: 0, bufferSize: frames, format: format) { [self] buffer, _ in
            receive(buffer)
        }
    }

    func setMuted(_ muted: Bool) {
        lock.withLock {
            guard live.isMuted != muted else { return }
            converter.reset()
            live.isMuted = muted
            liveUnits.removeAll()
        }
    }

    func drain(includeRecordingTail: Bool = false) -> (rms: Double, live: [Data], recording: [Data]) {
        lock.withLock {
            if includeRecordingTail, let tail = ordinaryRecording?.takeTail(), !tail.isEmpty {
                recordingUnits.append(tail)
            }
            let snapshot = (live.rms, liveUnits, recordingUnits)
            liveUnits = []
            recordingUnits = []
            return snapshot
        }
    }

    func receive(_ input: AVReadOnlyAudioPCMBuffer) {
        lock.withLock {
            guard input.frameLength > 0, !live.isMuted || ordinaryRecording != nil else { return }
            let ratio = converter.outputFormat.sampleRate / input.format.sampleRate
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio)) + 32
            if converted.map({ $0.frameCapacity < capacity }) ?? true {
                converted = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
            }
            guard let output = converted else { return }
            var supplied = false
            let status = converter.convert(to: output, error: nil) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return AVAudioPCMBuffer(copying: input)
            }
            guard status != .error, output.frameLength > 0, let channel = output.int16ChannelData?[0] else { return }
            let count = Int(output.frameLength)
            if live.isMuted { channel.update(repeating: 0, count: count) }
            let samples = UnsafeBufferPointer(start: channel, count: count)
            liveUnits.append(contentsOf: live.append(samples))
            if let chunks = ordinaryRecording?.append(samples) { recordingUnits.append(contentsOf: chunks) }
        }
    }
}
