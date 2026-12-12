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
    public let systemPrompt: String
    public let params: DuplexTuningParams

    public init(sessionID: String, systemPrompt: String, params: DuplexTuningParams) {
        self.sessionID = sessionID
        self.systemPrompt = systemPrompt
        self.params = params
    }
}

public enum RuntimeEvent: Sendable, Equatable {
    case bundleLoading(stage: String, progress: Double?)
    case bundleReady(modelName: String, helperFootprintBytes: UInt64?)
    case bundleUnloaded(helperFootprintBytes: UInt64?)
    case sessionReady(sessionID: String, kv: LiveKvTelemetry?, helperFootprintBytes: UInt64?, epoch: UInt64 = 0)
    /// One admission, including when offered as prefetch. Nil epoch is for unsequenced runtimes only.
    case inputCredit(nextUnitSeq: UInt64, prefetch: Bool, epoch: UInt64? = nil)
    case decision(kind: DecisionOutcome, text: String, kv: LiveKvTelemetry?, metrics: LiveUnitMetrics?, unitSeq: UInt64? = nil, epoch: UInt64? = nil)
    case unitMetrics(LiveUnitMetrics, helperFootprintBytes: UInt64?, unitSeq: UInt64? = nil, epoch: UInt64? = nil)
    case audioPCM24k(unitSeq: UInt64, epoch: UInt64, data: Data, final: Bool)
    case visionState(VisionRuntimeState, footprintBytes: UInt64?)
    case voiceState(VoiceRuntimeState, footprintBytes: UInt64?)
    case playbackAcked(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)
    case turnTextDelta(messageID: UUID, delta: String, isThinking: Bool)
    case turnCompleted(messageID: UUID, metrics: TurnMetrics, footprintBytes: UInt64?)
    case specialistDispatchUpdated(messageID: UUID, step: SpecialistDispatchStep)
    case actionTraceAppended(messageID: UUID, item: ActionTraceItem)
    case interrupted(newEpoch: UInt64)
    case suspended(kv: LiveKvTelemetry?, epoch: UInt64? = nil)
    case resumed(kv: LiveKvTelemetry?, helperFootprintBytes: UInt64?, epoch: UInt64? = nil)
    case closed(sessionID: String, summary: LiveSessionSummary?, helperFootprintBytes: UInt64?)
    case commandRejected(op: String, reason: String)
    case faulted(quarantined: Bool, reason: String)
    case processReaped
}

public struct RecordingPlaybackProgress: Sendable, Equatable {
    public let recordingID: UUID
    public let isPlaying: Bool
    public let elapsedSeconds: Double
    public let durationSeconds: Double

    public init(recordingID: UUID, isPlaying: Bool, elapsedSeconds: Double, durationSeconds: Double) {
        self.recordingID = recordingID
        self.isPlaying = isPlaying
        self.elapsedSeconds = elapsedSeconds
        self.durationSeconds = durationSeconds
    }

    public var progress: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(1, max(0, elapsedSeconds / durationSeconds))
    }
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
    func pushMediaUnit(pcm16k: Data?, imageJPEG: Data?, maxSliceNums: Int, userText: String?, forceListen: Bool) async throws
    func setVoice(_ profile: VoiceProfileRequest) async throws
    func interrupt() async throws
    func setForceListen(_ enabled: Bool) async throws
    func updateLiveParams(listenProbScale: Double) async throws
    func suspend() async throws
    func resume() async throws
    /// On success publish the session's terminal `.closed` event before returning.
    func finish() async throws
    func abortAndTerminate() async
    /// Reports cumulative frames actually rendered for this unit, not enqueued frames.
    func ackPlayback(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) async throws
    func setVisionEnabled(_ enabled: Bool) async throws
    func setVisionTier(_ tier: VisionTier, stride: Int?) async throws
    func setVisionPolicy(_ policy: VisionPolicyConfig) async throws
    func setPressure(_ level: PressureLevel) async throws
    /// Accepts a request; deltas and completion may arrive before or after this method returns.
    func sendTurnMessage(_ request: TurnMessageRequest) async throws
    /// Returns after the compute slot is drained, so a new turn or profile can safely use it (I4).
    func cancelTurnGeneration() async
    /// Profile-aware runtimes must release incompatible resident weights before loading the new profile.
    /// Emit `bundleReady` only when the new profile is usable for live inference.
    func selectModelProfile(_ profile: ModelProfile) async throws
    /// Whether this runtime supports keeping an Omni duplex bundle resident while dispatching
    /// turn-based LES specialists (e.g. 32 GiB+ dual-engine router). Defaults to `false`.
    var supportsCoResidentSpecialists: Bool { get }
    /// Non-destructively dispatches a turn-based subtask to a specialist profile without unloading
    /// a co-resident Omni bundle when `supportsCoResidentSpecialists` is `true`.
    func dispatchSpecialistTurn(_ request: TurnMessageRequest, specialist: ModelProfile) async throws
}

public extension AssistantRuntime {
    var supportsCoResidentSpecialists: Bool { false }
    func pushMediaUnit(pcm16k: Data?, imageJPEG: Data?, maxSliceNums: Int, userText: String?, forceListen: Bool) async throws {
        guard let pcm16k else { throw StoreActionRejection.capabilityUnavailable(.duplexTextInject) }
        try await pushAudioUnit(pcm16k, imageJPEG: imageJPEG, forceListen: forceListen)
    }
    func setVoice(_ profile: VoiceProfileRequest) async throws {
        throw StoreActionRejection.capabilityUnavailable(.voiceCloning)
    }
    func ackPlayback(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) async throws {}
    func setVisionEnabled(_ enabled: Bool) async throws {
        try await setVisionTier(enabled ? .full : .audioOnly, stride: nil)
    }
    func setVisionTier(_ tier: VisionTier, stride: Int?) async throws {}
    func setVisionPolicy(_ policy: VisionPolicyConfig) async throws {}
    func setPressure(_ level: PressureLevel) async throws {}
    func sendTurnMessage(_ request: TurnMessageRequest) async throws {
        throw StoreActionRejection.capabilityUnavailable(.turnBasedText)
    }
    func cancelTurnGeneration() async {}
    func selectModelProfile(_ profile: ModelProfile) async throws {}
    func dispatchSpecialistTurn(_ request: TurnMessageRequest, specialist: ModelProfile) async throws {
        try await sendTurnMessage(request)
    }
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

/// Authoritative hardware capture truth driving Invariant L1 across all four channels.
public struct HardwareCaptureTruth: Sendable, Equatable {
    public var micCapturing: Bool
    public var screenSending: Bool
    public var cameraSending: Bool
    public var systemAudioCapturing: Bool

    public init(
        micCapturing: Bool = false,
        screenSending: Bool = false,
        cameraSending: Bool = false,
        systemAudioCapturing: Bool = false
    ) {
        self.micCapturing = micCapturing
        self.screenSending = screenSending
        self.cameraSending = cameraSending
        self.systemAudioCapturing = systemAudioCapturing
    }

    public var isAnyCapturing: Bool { micCapturing || screenSending || cameraSending || systemAudioCapturing }
}

@MainActor
public protocol MediaHost: AnyObject {
    var captureTruth: HardwareCaptureTruth { get }
    var currentOutputRoute: AudioOutputRoute { get }
    var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)? { get set }
    var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)? { get set }
    var onWaveSample: (@MainActor (WaveLevelSample) -> Void)? { get set }
    /// One second of mono PCM16LE at 16 kHz, from the authoritative capture path.
    var onCapturedAudioUnit: (@MainActor (Data) -> Void)? { get set }
    var onPlayedFramesAdvanced: (@MainActor (_ unitSeq: UInt64, _ epoch: UInt64, _ playedFrames: UInt64) -> Void)? { get set }
    /// Local Vision presence-sensing observations from the camera (`live-session.md` §3, RAM-only).
    var onDeskPresenceObservation: (@MainActor (DeskPresenceObservation) -> Void)? { get set }

    func startAudioCapture(isTemporary: Bool) throws
    func startAudioCapture(isTemporary: Bool, conversationID: UUID?, sessionID: UUID?) throws
    /// Extended capture entry point supporting RAM-only ambient listening and 3-track retention switches.
    func startAudioCapture(
        isTemporary: Bool,
        conversationID: UUID?,
        sessionID: UUID?,
        ramOnly: Bool,
        audioRetention: AudioRetentionPolicy
    ) throws
    func pauseAudioCapture()
    func resumeAudioCapture() throws
    func stopAudioCapture()
    func setMicMuted(_ muted: Bool)
    func enqueueModelPlayback(_ pcm24k: Data, unitSeq: UInt64, epoch: UInt64)
    /// Stops playback synchronously. Any final observed advance must be delivered before returning.
    func flushPlaybackImmediately()
    func finalizeRecording() -> DualTrackRecordingRef?
    func reclaimRecording(_ ref: DualTrackRecordingRef)
    /// Starts low-rate RAM-only camera presence sensing (lights `L1` camera truth while running).
    func startCameraPresenceSensing(deviceUniqueID: String?) throws
    /// Stops camera presence sensing immediately and extinguishes `L1` camera truth.
    func stopCameraPresenceSensing()
}

public extension MediaHost {
    var onDeskPresenceObservation: (@MainActor (DeskPresenceObservation) -> Void)? {
        get { nil }
        set {}
    }

    func startCameraPresenceSensing(deviceUniqueID: String?) throws {}
    func stopCameraPresenceSensing() {}
    func startAudioCapture(isTemporary: Bool, conversationID: UUID?, sessionID: UUID?) throws {
        try startAudioCapture(isTemporary: isTemporary)
    }

    func startAudioCapture(
        isTemporary: Bool,
        conversationID: UUID?,
        sessionID: UUID?,
        ramOnly: Bool,
        audioRetention: AudioRetentionPolicy
    ) throws {
        let bypassDisk = isTemporary || ramOnly || !audioRetention.retainsAnyTrack
        try startAudioCapture(
            isTemporary: bypassDisk,
            conversationID: bypassDisk ? nil : conversationID,
            sessionID: bypassDisk ? nil : sessionID
        )
    }

    func pauseAudioCapture() { stopAudioCapture() }
    func resumeAudioCapture() throws { try startAudioCapture(isTemporary: false) }
}
