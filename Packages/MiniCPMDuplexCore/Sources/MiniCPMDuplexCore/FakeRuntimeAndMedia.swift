import Foundation

/// Deterministic fake runtime for `swift test`, previews, and offline UI iteration.
@MainActor
public final class FakeAssistantRuntime: AssistantRuntime {
    public var capabilities: Set<RuntimeCapability>
    public var onEvent: (@MainActor (RuntimeEvent) -> Void)?

    public private(set) var loadedRequests: [BundleLoadRequest] = []
    public private(set) var suspendCount = 0
    public private(set) var resumeCount = 0
    public private(set) var interruptCount = 0
    public private(set) var finishCount = 0
    public private(set) var latestListenProbScale: Double?
    public var failNextLoadWith: (any Error)?

    public init(capabilities: Set<RuntimeCapability> = [.liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .localDirectoryImport]) {
        self.capabilities = capabilities
    }

    public func loadBundle(_ request: BundleLoadRequest) async throws {
        if let err = failNextLoadWith {
            failNextLoadWith = nil
            throw err
        }
        loadedRequests.append(request)
        onEvent?(.bundleLoading(stage: "validating", progress: 0.2))
        onEvent?(.bundleLoading(stage: "warming_up", progress: 0.9))
        onEvent?(.bundleReady(modelName: request.modelFilename, helperFootprintBytes: 3_650_000_000))
    }

    public func unloadBundle() async throws {
        onEvent?(.bundleUnloaded(helperFootprintBytes: 42_000_000))
    }

    public func startLiveSession(_ request: SessionStartRequest) async throws {
        let kv = LiveKvTelemetry(used: 180, capacity: request.params.nCtx, systemPreserved: 180, droppedTurns: 0, droppedUnits: 0)
        onEvent?(.sessionReady(sessionID: request.sessionID, kv: kv, helperFootprintBytes: 3_660_000_000))
    }

    public func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {}

    public func interrupt() async throws {
        interruptCount += 1
        onEvent?(.interrupted(newEpoch: UInt64(interruptCount)))
    }

    public func setForceListen(_ enabled: Bool) async throws {}

    public func updateLiveParams(listenProbScale: Double) async throws {
        latestListenProbScale = listenProbScale
    }

    public func suspend() async throws {
        suspendCount += 1
        onEvent?(.suspended(kv: nil))
    }

    public func resume() async throws {
        resumeCount += 1
        onEvent?(.resumed(kv: nil, helperFootprintBytes: 3_660_000_000))
    }

    public func finish() async throws {
        finishCount += 1
        onEvent?(.closed(summary: LiveSessionSummary(firstAudioMs: 1800, decisionP50Ms: 240, decisionP95Ms: 310, droppedTurns: 0, kvPeakUsed: 640), helperFootprintBytes: 3_650_000_000))
    }

    public func abortAndTerminate() async {
        onEvent?(.processReaped)
    }

    public func emit(_ event: RuntimeEvent) {
        onEvent?(event)
    }
}

/// Deterministic fake hardware MediaHost enforcing L1, L3, and I5 physical bypass in tests.
@MainActor
public final class FakeMediaHost: MediaHost {
    public private(set) var captureTruth = HardwareCaptureTruth()
    public private(set) var currentOutputRoute: AudioOutputRoute
    public var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)?
    public var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)?
    public var onWaveSample: (@MainActor (WaveLevelSample) -> Void)?

    public private(set) var playbackFlushCount = 0
    public private(set) var recorderOpenedCount = 0
    public private(set) var reclaimedRecordings: [DualTrackRecordingRef] = []
    private var recordingTemporaryBypass = true

    public init(initialRoute: AudioOutputRoute = .privateHeadphones) {
        self.currentOutputRoute = initialRoute
    }

    public func startAudioCapture(isTemporary: Bool) throws {
        recordingTemporaryBypass = isTemporary
        if !isTemporary {
            recorderOpenedCount += 1
        }
        captureTruth.micCapturing = true
        onCaptureTruthChanged?(captureTruth)
    }

    public func stopAudioCapture() {
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    public func setMicMuted(_ muted: Bool) {
        captureTruth.micCapturing = !muted
        onCaptureTruthChanged?(captureTruth)
    }

    public func enqueueModelPlayback(_ pcm24k: Data) {}

    public func flushPlaybackImmediately() {
        playbackFlushCount += 1
    }

    public func finalizeRecording() -> DualTrackRecordingRef? {
        guard !recordingTemporaryBypass else { return nil }
        return DualTrackRecordingRef(userTrackFilename: "user-16k.caf", modelTrackFilename: "model-24k.caf", durationSeconds: 95)
    }

    public func reclaimRecording(_ ref: DualTrackRecordingRef) {
        reclaimedRecordings.append(ref)
    }

    public func simulateRouteChange(to next: AudioOutputRoute) {
        let transition = AudioRouteTransition.classify(from: currentOutputRoute, to: next)
        currentOutputRoute = next
        onRouteTransition?(transition)
    }
}
