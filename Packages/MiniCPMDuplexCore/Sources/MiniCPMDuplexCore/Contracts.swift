import Foundation

// MARK: - Engine-Agnostic AssistantRuntime Contract

public enum ModelBundleState: Sendable, Equatable {
    case unloaded
    case loading(stage: String, progress: Double?)
    case loaded(modelName: String, helperFootprintBytes: UInt64?)
    case unloading
    case quarantined(reason: String, waitingForReap: Bool)
    case failed(reason: String)
}

public struct BundleLoadRequest: Sendable, Equatable {
    public let directoryURL: URL
    public let modelFilename: String
    public let params: DuplexTuningParams
    public let enableVision: Bool

    public init(directoryURL: URL, modelFilename: String, params: DuplexTuningParams, enableVision: Bool = false) {
        self.directoryURL = directoryURL
        self.modelFilename = modelFilename
        self.params = params
        self.enableVision = enableVision
    }
}

public struct SessionStartRequest: Sendable, Equatable {
    public let sessionID: String
    public let scene: SceneID
    public let systemPrompt: String
    public let params: DuplexTuningParams

    public init(sessionID: String, scene: SceneID, systemPrompt: String, params: DuplexTuningParams) {
        self.sessionID = sessionID
        self.scene = scene
        self.systemPrompt = systemPrompt
        self.params = params
    }
}

public enum RuntimeEvent: Sendable, Equatable {
    case bundleLoading(stage: String, progress: Double?)
    case bundleReady(modelName: String, helperFootprintBytes: UInt64?)
    case bundleUnloaded(helperFootprintBytes: UInt64?)
    case sessionReady(sessionID: String, kv: LiveKvTelemetry?, helperFootprintBytes: UInt64?)
    case inputCredit(nextUnitSeq: UInt64, prefetch: Bool)
    case decision(kind: DecisionOutcome, text: String, kv: LiveKvTelemetry?, metrics: LiveUnitMetrics?)
    case unitMetrics(LiveUnitMetrics, helperFootprintBytes: UInt64?)
    case audioPCM24k(Data, final: Bool)
    case interrupted(newEpoch: UInt64)
    case suspended(kv: LiveKvTelemetry?)
    case resumed(kv: LiveKvTelemetry?, helperFootprintBytes: UInt64?)
    case closed(summary: LiveSessionSummary?, helperFootprintBytes: UInt64?)
    case faulted(quarantined: Bool, reason: String)
    case processReaped
}

public enum DecisionOutcome: String, Sendable, Equatable {
    case listen
    case speak
    case listenWithTail
}

/// Abstract local or remote inference runtime. Concrete engines (such as `vendor/omni-duplex`)
/// live behind an outermost adapter in the App layer so core rules never depend on wire formats.
@MainActor
public protocol AssistantRuntime: AnyObject {
    var capabilities: Set<RuntimeCapability> { get }
    var onEvent: (@MainActor (RuntimeEvent) -> Void)? { get set }

    func loadBundle(_ request: BundleLoadRequest) async throws
    func unloadBundle() async throws
    func startLiveSession(_ request: SessionStartRequest) async throws
    func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws
    func interrupt() async throws
    func setForceListen(_ enabled: Bool) async throws
    func updateLiveParams(listenProbScale: Double) async throws
    func suspend() async throws
    func resume() async throws
    func finish() async throws
    func abortAndTerminate() async
}

// MARK: - Authoritative Hardware MediaHost Contract (L1 / L3 / I5 / I9)

public enum AudioOutputRoute: String, Sendable, Equatable {
    case privateHeadphones
    case builtInSpeaker
    case externalSpeaker
    case unknown

    public var isPrivate: Bool { self == .privateHeadphones }
}

public enum AudioRouteTransition: Sendable, Equatable {
    case privateToPublic(from: AudioOutputRoute, to: AudioOutputRoute)
    case publicToPrivate(from: AudioOutputRoute, to: AudioOutputRoute)
    case unchanged(AudioOutputRoute)

    public static func classify(from previous: AudioOutputRoute, to current: AudioOutputRoute) -> AudioRouteTransition {
        if previous.isPrivate && !current.isPrivate && current != .unknown {
            return .privateToPublic(from: previous, to: current)
        }
        if !previous.isPrivate && current.isPrivate {
            return .publicToPrivate(from: previous, to: current)
        }
        return .unchanged(current)
    }
}

/// Authoritative hardware capture truth driving Invariant L1.
public struct HardwareCaptureTruth: Sendable, Equatable {
    public var micCapturing: Bool
    public var screenSending: Bool
    public var cameraSending: Bool

    public init(micCapturing: Bool = false, screenSending: Bool = false, cameraSending: Bool = false) {
        self.micCapturing = micCapturing
        self.screenSending = screenSending
        self.cameraSending = cameraSending
    }

    public var isAnyCapturing: Bool { micCapturing || screenSending || cameraSending }
}

@MainActor
public protocol MediaHost: AnyObject {
    var captureTruth: HardwareCaptureTruth { get }
    var currentOutputRoute: AudioOutputRoute { get }
    var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)? { get set }
    var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)? { get set }
    var onWaveSample: (@MainActor (WaveLevelSample) -> Void)? { get set }

    func startAudioCapture(isTemporary: Bool) throws
    func stopAudioCapture()
    func setMicMuted(_ muted: Bool)
    func enqueueModelPlayback(_ pcm24k: Data)
    func flushPlaybackImmediately()
    func finalizeRecording() -> DualTrackRecordingRef?
    func reclaimRecording(_ ref: DualTrackRecordingRef)
}
