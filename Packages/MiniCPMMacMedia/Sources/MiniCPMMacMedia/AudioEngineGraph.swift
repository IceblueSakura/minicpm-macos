import AVFoundation
import Foundation
import OSLog

@MainActor
package final class AudioEngineGraph {
    private static let logger = Logger(subsystem: "com.openbmb.minicpm", category: "AudioEngineGraph")
    let engine = AVAudioEngine()
    let microphone: MicrophoneTap
    let playback: PlaybackRingBuffer
    var isRunning: Bool { engine.isRunning }

    package static func probeAEC() throws -> Bool {
        let graph = try AudioEngineGraph(muted: true, records: false, tryAEC: true)
        defer { graph.stop() }
        return graph.engine.inputNode.isVoiceProcessingEnabled
    }

    static func start(muted: Bool, records: Bool) throws -> AudioEngineGraph {
        do {
            return try AudioEngineGraph(muted: muted, records: records, tryAEC: true)
        } catch StartFailure.voiceProcessing {
            // Some devices allow enabling VPIO but cannot start that I/O graph.
            return try AudioEngineGraph(muted: muted, records: records, tryAEC: false)
        }
    }

    private enum StartFailure: LocalizedError {
        case noInputFormat, voiceProcessing

        var errorDescription: String? { "无法启动麦克风，请检查输入设备与访问权限。" }
    }

    private init(muted: Bool, records: Bool, tryAEC: Bool) throws {
        let input = engine.inputNode
        if tryAEC { try? input.setVoiceProcessingEnabled(true) }
        let aecEnabled = input.isVoiceProcessingEnabled
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
              let mic = MicrophoneTap(format: native, muted: muted, recordsMicrophone: records,
                                      isVoiceProcessing: aecEnabled),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)
        else { throw aecEnabled ? StartFailure.voiceProcessing : StartFailure.noInputFormat }

        microphone = mic
        playback = PlaybackRingBuffer(recordsPlayback: records)
        let source = Self.makeSource(format: output, playback: playback)
        engine.attach(source)
        do {
            try engine.connectNode(source, to: engine.mainMixerNode, format: output)
            if aecEnabled { input.isVoiceProcessingInputMuted = muted }
            try microphone.install(on: input, format: native)
            engine.prepare()
            do { try engine.start() } catch {
                stop()
                throw error
            }
            let layoutTag = native.channelLayout?.layoutTag ?? 0
            Self.logger.info("Audio graph started: aec=\(aecEnabled, privacy: .public) rate=\(native.sampleRate, privacy: .public) ch=\(native.channelCount, privacy: .public) layoutTag=\(layoutTag, privacy: .public)")
        } catch {
            if aecEnabled { throw StartFailure.voiceProcessing }
            throw error
        }
    }

    func setMuted(_ muted: Bool) {
        let input = engine.inputNode
        if muted { microphone.setMuted(true) }
        if input.isVoiceProcessingEnabled { input.isVoiceProcessingInputMuted = muted }
        if !muted { microphone.setMuted(false) }
    }

    func stop() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
    }

    private nonisolated static func makeSource(format: AVAudioFormat, playback: PlaybackRingBuffer) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frames, buffers in
            // The source's fixed format has exactly one Float32 plane.
            guard let samples = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) else { return 0 }
            _ = playback.renderInto(samples, frameCount: Int(frames))
            return 0
        }
    }
}
