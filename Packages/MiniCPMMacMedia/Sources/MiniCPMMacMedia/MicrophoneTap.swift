import AVFoundation
import CoreAudio
import Darwin
import Foundation

/// AVAudioEngine owns the tap's callback thread. The converter, reusable copy buffer, and pending
/// chunks stay under an `os_unfair_lock`; only value snapshots leave the callback thread.
final class MicrophoneTap: @unchecked Sendable {
    private let lock = UnfairLock()
    private let converter: AVAudioConverter
    private var inputCopy: AVAudioPCMBuffer?
    private var converted: AVAudioPCMBuffer?
    private var live = AudioChunkAccumulator()
    private var ordinaryRecording: AudioChunkAccumulator?
    private var recordingMirrorsLive = false
    private var liveUnits: [Data] = []
    private var recordingUnits: [Data] = []

    init?(format: AVAudioFormat, muted: Bool, recordsMicrophone: Bool) {
        guard let pcm16k = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: pcm16k) else { return nil }
        self.converter = converter
        converter.downmix = true
        converter.primeMethod = .none
        live.isMuted = muted
        if recordsMicrophone {
            ordinaryRecording = AudioChunkAccumulator(computesRMS: false)
            recordingMirrorsLive = !muted
        }
        let initialInputCapacity = AVAudioFrameCount(max(4096, Int(ceil(format.sampleRate / 4))))
        inputCopy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: initialInputCapacity)
        let ratio = 16_000.0 / max(1, format.sampleRate)
        let initialOutCapacity = AVAudioFrameCount(ceil(Double(initialInputCapacity) * ratio)) + 64
        converted = AVAudioPCMBuffer(pcmFormat: pcm16k, frameCapacity: initialOutCapacity)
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
            if muted, recordingMirrorsLive {
                ordinaryRecording?.seedPartial(live.peekPartial())
                recordingMirrorsLive = false
            }
            converter.reset()
            live.isMuted = muted
            liveUnits.removeAll(keepingCapacity: true)
        }
    }

    func drain(includeRecordingTail: Bool = false) -> (rms: Double, live: [Data], recording: [Data]) {
        lock.withLock {
            if includeRecordingTail {
                let tail = recordingMirrorsLive ? live.takeTail() : (ordinaryRecording?.takeTail() ?? Data())
                if !tail.isEmpty { recordingUnits.append(tail) }
            }
            let drainedLive = liveUnits
            let drainedRecording = recordingUnits
            liveUnits.removeAll(keepingCapacity: true)
            recordingUnits.removeAll(keepingCapacity: true)
            return (live.rms, drainedLive, drainedRecording)
        }
    }

    func receive(_ input: AVReadOnlyAudioPCMBuffer) {
        lock.withLock {
            let inputFrames = Int(input.frameLength)
            guard inputFrames > 0, !live.isMuted || ordinaryRecording != nil else { return }

            let neededIn = AVAudioFrameCount(inputFrames)
            if inputCopy == nil || inputCopy!.format != input.format || inputCopy!.frameCapacity < neededIn {
                inputCopy = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: neededIn)
            }
            guard let reusableInput = inputCopy else { return }
            reusableInput.frameLength = neededIn
            let copied = input.withUnsafeAudioBufferList { srcPtr -> Bool in
                let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: srcPtr))
                let dstList = UnsafeMutableAudioBufferListPointer(reusableInput.mutableAudioBufferList)
                guard srcList.count == dstList.count else { return false }
                for i in 0..<srcList.count {
                    guard let srcData = srcList[i].mData, let dstData = dstList[i].mData else { return false }
                    let byteCount = min(Int(srcList[i].mDataByteSize), Int(dstList[i].mDataByteSize))
                    memcpy(dstData, srcData, byteCount)
                    dstList[i].mDataByteSize = UInt32(byteCount)
                }
                return true
            }
            guard copied else { return }

            let ratio = converter.outputFormat.sampleRate / input.format.sampleRate
            let capacity = AVAudioFrameCount(ceil(Double(inputFrames) * ratio)) + 32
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
                return reusableInput
            }
            guard status != .error, output.frameLength > 0, let channel = output.int16ChannelData?[0] else { return }
            let count = Int(output.frameLength)
            if live.isMuted { channel.update(repeating: 0, count: count) }
            let samples = UnsafeBufferPointer(start: channel, count: count)
            let chunks = live.append(samples)
            liveUnits.append(contentsOf: chunks)
            if recordingMirrorsLive {
                recordingUnits.append(contentsOf: chunks)
            } else if var recording = ordinaryRecording {
                recordingUnits.append(contentsOf: recording.append(samples))
                ordinaryRecording = recording
            }
        }
    }
}
