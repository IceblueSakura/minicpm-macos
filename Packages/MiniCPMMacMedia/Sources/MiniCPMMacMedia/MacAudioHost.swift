import AVFoundation
import Foundation
import MiniCPMDuplexCore

/// macOS hardware audio host scaffolding (`AVAudioEngine` + `VoiceProcessingIO` AEC + CoreAudio L3 route monitoring + dual-track recorder).
/// Designed to evolve independently in `Packages/MiniCPMMacMedia` with real hardware verification.
@MainActor
public final class MacAudioHost: MediaHost {
    public private(set) var captureTruth = HardwareCaptureTruth()
    public private(set) var currentOutputRoute: AudioOutputRoute
    public var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)?
    public var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)?
    public var onWaveSample: (@MainActor (WaveLevelSample) -> Void)?

    private let recorder: DualTrackRecorder
    private var isEngineRunning = false
    private var isMicMutedFlag = false

    public init(recordingsDirectory: URL) {
        self.recorder = DualTrackRecorder(baseDirectory: recordingsDirectory)
        self.currentOutputRoute = CoreAudioRouteInspector.currentDefaultOutput().route
    }

    public func refreshRoute() {
        let next = CoreAudioRouteInspector.currentDefaultOutput().route
        let transition = AudioRouteTransition.classify(from: currentOutputRoute, to: next)
        currentOutputRoute = next
        onRouteTransition?(transition)
    }

    public func startAudioCapture(isTemporary: Bool) throws {
        try recorder.begin(isTemporary: isTemporary)
        isEngineRunning = true
        captureTruth.micCapturing = !isMicMutedFlag
        onCaptureTruthChanged?(captureTruth)
    }

    public func stopAudioCapture() {
        isEngineRunning = false
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    public func setMicMuted(_ muted: Bool) {
        isMicMutedFlag = muted
        captureTruth.micCapturing = isEngineRunning && !muted
        onCaptureTruthChanged?(captureTruth)
    }

    public func enqueueModelPlayback(_ pcm24k: Data) {
        recorder.appendModelPCM24k(pcm24k)
    }

    public func flushPlaybackImmediately() {
        // Real AVAudioPlayerNode / ring buffer flush lands in M1 hardware audio pass.
    }

    public func finalizeRecording() -> DualTrackRecordingRef? {
        recorder.finalize()
    }

    public func reclaimRecording(_ ref: DualTrackRecordingRef) {
        recorder.reclaim(ref)
    }
}
