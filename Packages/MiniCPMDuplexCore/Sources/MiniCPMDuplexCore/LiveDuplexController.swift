import Foundation
import Observation

@MainActor
@Observable
public final class LiveDuplexController {
    typealias PlaybackPosition = (unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)

    struct DirectUnit {
        let id = UUID()
        let imageJPEG: Data?
        let maxSliceNums: Int
        let userText: String?
        var requestingVisionTier = false
    }

    public internal(set) var lifecycle: LiveLifecycle = .idle
    public internal(set) var turnState: LiveTurnState = .preparing
    public internal(set) var micOn: Bool = true
    public internal(set) var visionChannel: LiveVisionChannel = .off
    public internal(set) var forceListen: Bool = false
    public internal(set) var pauseReason: LivePauseReason?
    public internal(set) var currentPressure: PressureLevel = .nominal
    public internal(set) var visionState: VisionRuntimeState?
    var currentVisionFrame: VisionFrameStatus?

    // 3-Tier All-Day Presence, Proactivity, Ambient Retention & Tiered Interruption Stepping
    public internal(set) var presenceMode: PresenceMode = .standby
    public var proactivityLevel: ProactivityLevel = .quietObserver
    /// Optional camera presence sensing (`live-session.md` §3, default off, available in any presence mode).
    public internal(set) var presenceSensingEnabled: Bool = false
    /// Selected camera unique ID (`nil` = system default camera).
    public internal(set) var selectedCameraDeviceID: String?
    /// Soft desk-presence state (`present` / `away(since:)`); auto-resumes without manual confirmation (`L2`).
    public internal(set) var deskPresence: DeskPresenceState = .present
    /// Latest local Vision face orientation cue (used as addressing cue, never sole `I13` proof).
    public internal(set) var faceOrientation: FaceOrientationCue = .unknown
    /// How long no person must be seen before entering soft `离开桌前` state. **[待实测]**
    public var awayDebounceSeconds: TimeInterval = 20
    @ObservationIgnored var noPersonSince: Date?
    public internal(set) var liveSessionKind: LiveSessionKind = .focusedCall
    public var audioRetention: AudioRetentionPolicy = .allEnabled
    public var idleAutoUnloadPolicy: IdleAutoUnloadPolicy = .defaultPolicy
    public internal(set) var pushToTalk = PushToTalkState()
    public internal(set) var isYieldedForAudioContention: Bool = false
    public internal(set) var audioContentionSource: String?
    public internal(set) var isScreenLocked: Bool = false
    public internal(set) var isAppLocked: Bool = false
    public internal(set) var lockedAt: Date?
    public internal(set) var steppedDownFromMode: PresenceMode?
    public internal(set) var stepDownReason: PresenceStepDownReason?
    public internal(set) var requiresManualPresenceResume: Bool = false
    public internal(set) var pendingAmbientReturnPrompt: AmbientReturnPrompt?
    public internal(set) var pendingAwayReturnSummary: AwayReturnSummary?
    /// Preferred mode after external call/meeting audio contention ends (`live-session.md` Section 2).
    public var postContentionTargetMode: PresenceMode = .wake

    public internal(set) var hardwareCapture = HardwareCaptureTruth()
    public internal(set) var outputRoute: AudioOutputRoute = .privateHeadphones
    public internal(set) var elapsedSeconds: Int = 0
    public var idleTimeoutSeconds: Int? = 600
    public var customSystemPrompt: String = ""
    public internal(set) var idleCountdownSeconds: Int?

    /// Seconds left in the visible conversation-active window (`conversationActiveUntil` in the spec), counted on
    /// the one-second live tick. While it runs a follow-up needs no addressing, and ambient surfaces show 对话中.
    public internal(set) var conversationActiveSecondsRemaining: Int?
    /// Window length after an exchange. Tuning value **[待实测]**.
    public var conversationActiveWindowSeconds = 30
    /// How long 正在想… may wait for the model to start before quietly returning to 聆听中. **[待实测]**
    public var thinkingTimeoutSeconds = 8
    @ObservationIgnored var thinkingSecondsRemaining: Int?

    public var isConversationActive: Bool { conversationActiveSecondsRemaining != nil }

    /// A reply is expected after the user speaks in a focused call (the user started it to talk) or inside the
    /// ambient conversation-active window; otherwise ambient speech may be meant for someone else.
    var expectsReply: Bool { liveSessionKind == .focusedCall || isConversationActive }

    @ObservationIgnored public internal(set) var nextCreditSeq: UInt64?
    public var hasInputCredit: Bool { nextCreditSeq != nil }
    @ObservationIgnored public internal(set) var currentEpoch: UInt64 = 0
    @ObservationIgnored public internal(set) var lastPlaybackAck: (unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)?

    @ObservationIgnored var pendingDirectUnit: DirectUnit?
    @ObservationIgnored var pendingAudioUnit: Data?
    @ObservationIgnored var pendingImageJPEG: Data?
    @ObservationIgnored var lastConsumedCredit: UInt64?
    @ObservationIgnored var inputTask: Task<Void, any Error>?
    @ObservationIgnored var playbackAckTask: Task<Void, Never>?
    @ObservationIgnored var elapsedTimerTask: Task<Void, Never>?
    @ObservationIgnored var pendingPlaybackAcks: [PlaybackPosition] = []
    @ObservationIgnored var latestPlayedPosition: PlaybackPosition?
    @ObservationIgnored var liveSessionID: String?
    @ObservationIgnored var playbackControlInProgress = false
    @ObservationIgnored var liveClosing = false
    @ObservationIgnored var isSuspending = false
    @ObservationIgnored var isResuming = false
    @ObservationIgnored var userSpeechHoldTicks = 0
    @ObservationIgnored var idleSilentSeconds = 0
    @ObservationIgnored var pauseStartedElapsed: Int?
    @ObservationIgnored var micMutedBeforePushToTalk: Bool?
    @ObservationIgnored var micMutedBeforeContention: Bool?
    @ObservationIgnored var preLockPresenceMode: PresenceMode?

    public init(hardwareCapture: HardwareCaptureTruth, outputRoute: AudioOutputRoute) {
        self.hardwareCapture = hardwareCapture
        self.outputRoute = outputRoute
    }

    isolated deinit {
        elapsedTimerTask?.cancel()
    }

    /// Authoritative `L1` capture truth across focused live calls, continuous ambient presence, and Push-to-Talk.
    public var isActivelyCapturing: Bool {
        if isLiveNonEnded {
            return lifecycle == .active && turnState.allowsCapture && hardwareCapture.isAnyCapturing
        }
        if isScreenLocked || isAppLocked || isYieldedForAudioContention || requiresManualPresenceResume {
            return false
        }
        if pushToTalk.isActive {
            return hardwareCapture.micCapturing || (presenceSensingEnabled && hardwareCapture.cameraSending)
        }
        if presenceMode == .continuousAmbient {
            return hardwareCapture.isAnyCapturing
        }
        // L1: camera presence sensing is real hardware capture in any presence mode (including Standby & Wake).
        if presenceSensingEnabled && hardwareCapture.cameraSending {
            return true
        }
        return false
    }

    /// Continuous ambient mode disables the 10-minute silence auto-pause threshold.
    public var shouldSuppressIdleSilencePause: Bool {
        presenceMode == .continuousAmbient || liveSessionKind == .ambientListening
    }

    /// Whether raw audio for the current live session writes to disk.
    /// Ambient background listening is always RAM-only; `I5` temporary chats always bypass disk;
    /// focused live calls honor the 3-track `audioRetention` switches.
    public func effectiveAudioWritesToDisk(isTemporary: Bool) -> Bool {
        !isTemporary && liveSessionKind == .focusedCall && audioRetention.retainsAnyTrack
    }

    /// Evaluates whether idle model auto-unload should fire after `idleSeconds`.
    /// Plugged-in `.continuousAmbient` never triggers the 30-minute idle unload.
    public func shouldAutoUnloadIdleModel(
        idleSeconds: Int,
        powerSource: DevicePowerSource,
        isGeneratingTurn: Bool
    ) -> Bool {
        guard idleAutoUnloadPolicy.enabled, idleAutoUnloadPolicy.minutes > 0 else { return false }
        guard !isLiveNonEnded, !isGeneratingTurn, !pushToTalk.isActive else { return false }
        if presenceMode == .continuousAmbient {
            switch powerSource {
            case .acPower, .unknown:
                return false
            case .battery:
                break
            }
        }
        let (threshold, overflow) = idleAutoUnloadPolicy.minutes.multipliedReportingOverflow(by: 60)
        return idleSeconds >= (overflow ? Int.max : threshold)
    }

    public var isLiveNonEnded: Bool {
        switch lifecycle {
        case .connecting, .active, .paused: true
        case .idle, .ended: false
        }
    }

    public var qualityTier: LiveQualityTier {
        if lifecycle == .paused, pauseReason == .thermalCritical || pauseReason == .lowBattery { return .suspended }
        guard let visionState else { return .normal }
        return switch visionState.effectiveTier {
        case .audioOnly: .audioOnly
        case .throttled: .throttled
        case .full: .normal
        }
    }

    public var l1VisionStatus: L1VisionStatus? {
        let preview = visionChannel != .off
        guard visionState != nil || preview else { return nil }
        return L1VisionStatus(
            isPreviewActive: preview,
            isSessionActive: lifecycle == .active,
            vision: visionState ?? VisionRuntimeState(visionLoaded: false, effectiveTier: .audioOnly, effectiveStride: 1),
            frameStatus: currentVisionFrame
        )
    }

    func setTurnState(_ next: LiveTurnState) {
        guard turnState != next else { return }
        if next != .thinking { thinkingSecondsRemaining = nil }
        turnState = next
    }

    /// The user stopped speaking (voice level fell, or push-to-listen / push-to-talk released).
    func userFinishedSpeaking(forceExpectReply: Bool = false) {
        guard (expectsReply || forceExpectReply), thinkingTimeoutSeconds > 0 else {
            setTurnState(.listening)
            return
        }
        setTurnState(.thinking)
        thinkingSecondsRemaining = thinkingTimeoutSeconds
    }

    /// Opens or refreshes the conversation-active window after the model speaks or the user follows up inside it.
    func refreshConversationWindow() {
        guard conversationActiveWindowSeconds > 0 else { return }
        conversationActiveSecondsRemaining = conversationActiveWindowSeconds
    }

    /// One-second tick while the session is active: expires 正在想… and the conversation-active window.
    func advanceConversationClock() {
        if let remaining = thinkingSecondsRemaining {
            if remaining <= 1 {
                thinkingSecondsRemaining = nil
                if turnState == .thinking { setTurnState(.listening) }
            } else {
                thinkingSecondsRemaining = remaining - 1
            }
        }
        if let remaining = conversationActiveSecondsRemaining {
            conversationActiveSecondsRemaining = remaining <= 1 ? nil : remaining - 1
        }
    }

    func clearConversationClock() {
        thinkingSecondsRemaining = nil
        conversationActiveSecondsRemaining = nil
        if turnState == .thinking { setTurnState(.listening) }
    }

    public func keepLiveSessionAlive() {
        idleSilentSeconds = 0
        idleCountdownSeconds = nil
    }

    func resetPipeline(epoch: UInt64, clearConversationWindow: Bool = true) {
        currentEpoch = epoch
        nextCreditSeq = nil
        lastConsumedCredit = nil
        pendingDirectUnit = nil
        pendingAudioUnit = nil
        pendingImageJPEG = nil
        currentVisionFrame = nil
        pendingPlaybackAcks.removeAll()
        latestPlayedPosition = nil
        userSpeechHoldTicks = 0
        idleSilentSeconds = 0
        idleCountdownSeconds = nil
        thinkingSecondsRemaining = nil
        if clearConversationWindow {
            conversationActiveSecondsRemaining = nil
        }
    }

    func isLater(_ position: PlaybackPosition, than previous: PlaybackPosition) -> Bool {
        position.epoch > previous.epoch || (position.epoch == previous.epoch &&
            (position.unitSeq > previous.unitSeq || (position.unitSeq == previous.unitSeq && position.playedFrames > previous.playedFrames)))
    }

    func recordPlaybackAck(_ position: PlaybackPosition) {
        guard isLiveNonEnded, position.epoch == currentEpoch else { return }
        if let lastPlaybackAck, !isLater(position, than: lastPlaybackAck) { return }
        lastPlaybackAck = position
    }

    func updateTurnStateFromWaveSample(_ sample: WaveLevelSample) {
        guard lifecycle == .active, !liveClosing,
              turnState != .forceListen, turnState != .preparing, turnState != .restarting, turnState != .away else { return }
        let userTalking = micOn && hardwareCapture.micCapturing && sample.you > 0.045
        let modelTalking = sample.model > 0.03
        if userTalking {
            userSpeechHoldTicks = 6
            keepLiveSessionAlive()
        } else if userSpeechHoldTicks > 0 {
            userSpeechHoldTicks -= 1
        }
        let userActive = userSpeechHoldTicks > 0
        if userActive {
            if isConversationActive { refreshConversationWindow() }
            if (turnState == .responding || turnState == .overlap) && (modelTalking || sample.overlap) {
                setTurnState(.overlap)
            } else if turnState == .listening || turnState == .userSpeaking || turnState == .thinking {
                setTurnState(.userSpeaking)
            }
        } else {
            if turnState == .userSpeaking {
                userFinishedSpeaking()
            } else if turnState == .overlap {
                setTurnState(modelTalking ? .responding : .listening)
            }
        }
    }
}
