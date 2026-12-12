import Foundation
import Observation

public enum StoreActionRejection: LocalizedError, Sendable, Equatable {
    case liveSessionBlocksGlobalSwitch // L4
    case waitingForHelperReap          // Quarantined recovery gate
    case manualResumeRequired          // L2
    case capabilityUnavailable(RuntimeCapability)
    case insufficientMemory(MemoryFitLevel)
    case cannotDeleteAmbientStream     // I9: pinned Today / Ambient Stream cannot be deleted as a topic chat
    case temporaryConversationForbidsReminders // I5: temporary chat cannot create reminders
    case appLocked                     // I8: action blocked while app privacy lock is active
    case invalidState

    public var errorDescription: String? {
        switch self {
        case .liveSessionBlocksGlobalSwitch:
            CoreL10n.string("正在实时通话中，请先结束后再切换设置或模型。")
        case .waitingForHelperReap:
            CoreL10n.string("后台服务正在重置，请稍候再试。")
        case .manualResumeRequired:
            CoreL10n.string("实时通话已暂停，请由你手动点击继续。")
        case .capabilityUnavailable(let capability):
            switch capability {
            case .liveVoice: CoreL10n.string("当前模型不支持实时语音通话。")
            case .visionStillFrame, .screenSharing, .turnBasedVisionDocs: CoreL10n.string("当前模型不支持看图或屏幕识别。")
            case .voiceCloning: CoreL10n.string("当前模型不支持更换音色。")
            case .duplexTextInject: CoreL10n.string("当前会话暂不支持插入文字。")
            case .turnBasedText: CoreL10n.string("当前模型不支持文字对话。")
            default: CoreL10n.string("当前模型暂不支持这项功能。")
            }
        case .insufficientMemory(let level):
            level == .contextTooLong
                ? CoreL10n.string("对话记忆范围过长，请调小后再试。")
                : CoreL10n.string("当前设备可用内存不足，无法加载该模型。")
        case .cannotDeleteAmbientStream:
            CoreL10n.string("「今日伴随流」不可删除，你可以选择清空或清理旧记录。")
        case .temporaryConversationForbidsReminders:
            CoreL10n.string("临时对话不能创建提醒，以保证不留痕。")
        case .appLocked:
            CoreL10n.string("应用已锁定，请先解锁后再继续。")
        case .invalidState:
            CoreL10n.string("当前状态暂时无法执行这项操作，请稍后重试。")
        }
    }
}

/// Core macOS full-duplex session & invariant store (UI-free, engine-agnostic).
/// Coordinates `ModelSlotController`, `LiveDuplexController`, `ConversationTimelineStore`, and `TelemetryStore`.
@MainActor
@Observable
public final class DuplexSessionStore {
    public static let defaultUndoDeletionDelay: Duration = .seconds(7)

    @ObservationIgnored public let runtime: any AssistantRuntime
    @ObservationIgnored public let mediaHost: any MediaHost

    public let modelSlot: ModelSlotController
    public let live: LiveDuplexController
    public let conversation: ConversationTimelineStore
    public let telemetry: TelemetryStore
    public let reminders: ReminderStore
    public let ambientRecall: Ambient24hRecallStore
    public let overlays: ConversationOverlayController

    /// 开发者模式: model names, runtime readings and technical notes in the UI, plus local directory import.
    public var isDeveloperMode: Bool = false
    public var hardwareProfile = DeviceHardwareProfile()
    public private(set) var lastRuntimeError: String?
    public private(set) var activeLiveSessionUUID: UUID?
    /// How long a pending specialist dispatch may stay in 正在准备/正在请… before transitioning to `.failed`. **[待实测]**
    public var specialistDispatchTimeoutSeconds: TimeInterval = 45
    /// Auto-collapse timeout for non-hard-brake informational banners (`AmbientReturnPrompt`, non-confirm `AwayReturnSummary`). **[待实测]**
    public var informationalBannerTimeoutSeconds: TimeInterval = 90
    @ObservationIgnored public var onWillStartLiveSession: (@MainActor () -> Void)?
    /// Called when the user explicitly confirms an oral attention-note addition (`live-session.md` §1).
    @ObservationIgnored public var onAttentionNoteConfirmed: (@MainActor (String) -> Void)?
    /// Called when a user-attributed or confirmed global preference should be persisted (`I13`).
    @ObservationIgnored public var onPreferenceConfirmed: (@MainActor (String) -> Void)?
    @ObservationIgnored private var liveCaptureStarted = false
    @ObservationIgnored private let undoDeletionDelay: Duration
    @ObservationIgnored private(set) var deletionTask: Task<Void, Never>?
    @ObservationIgnored private var dispatchTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var activeDispatchTasks: [UUID: (modelDisplayName: String, taskDescription: String)] = [:]

    public init(
        runtime: any AssistantRuntime,
        mediaHost: any MediaHost,
        modelCapabilities: Set<RuntimeCapability>? = nil,
        platformVerified: Set<RuntimeCapability>? = nil,
        selectedModel: ModelProfile? = nil,
        deviceMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        conversationsDirectory: URL? = nil,
        undoDeletionDelay: Duration = DuplexSessionStore.defaultUndoDeletionDelay,
        remindersPersistenceURL: URL? = nil,
        systemReminderSync: (any SystemReminderSyncing)? = nil,
        ambientRecallPersistenceURL: URL? = nil
    ) {
        self.runtime = runtime
        self.mediaHost = mediaHost
        self.undoDeletionDelay = undoDeletionDelay
        let profile = selectedModel ?? ModelCatalog.omni45
        let capIntersection = CapabilityIntersection(
            model: modelCapabilities ?? profile.capabilities,
            engine: runtime.capabilities,
            platformVerified: platformVerified ?? [.liveVoice, .localDirectoryImport]
        )
        self.modelSlot = ModelSlotController(
            selectedModel: profile,
            capabilities: capIntersection,
            deviceMemoryBytes: deviceMemoryBytes
        )
        self.live = LiveDuplexController(
            hardwareCapture: mediaHost.captureTruth,
            outputRoute: mediaHost.currentOutputRoute
        )
        self.conversation = ConversationTimelineStore(persistenceDirectory: conversationsDirectory)
        self.telemetry = TelemetryStore()
        self.reminders = ReminderStore(persistenceURL: remindersPersistenceURL, systemSync: systemReminderSync)
        self.ambientRecall = Ambient24hRecallStore(isEnabled: false, persistenceURL: ambientRecallPersistenceURL)
        self.overlays = ConversationOverlayController()
        wireCallbacks()
    }

    // MARK: - Facade State Projections

    public var offlineMode: Bool { get { modelSlot.offlineMode } set { modelSlot.offlineMode = newValue } }
    public var backupOn: Bool { get { modelSlot.backupOn } set { modelSlot.backupOn = newValue } }

    public var preset: RunPreset { modelSlot.preset }
    public var params: DuplexTuningParams { get { modelSlot.params } set { modelSlot.params = newValue } }
    public var pendingReloadRequired: Bool { modelSlot.pendingReloadRequired }
    public var bundleState: ModelBundleState { modelSlot.bundleState }
    public var capabilities: CapabilityIntersection { modelSlot.capabilities }
    public var availableModels: [ModelProfile] { modelSlot.availableModels }
    public var selectedModel: ModelProfile { modelSlot.selectedModel }
    public var residentModelIDs: Set<String> { modelSlot.residentModelIDs }
    var deviceMemoryBytes: UInt64 {
        get { modelSlot.deviceMemoryBytes }
        set { modelSlot.deviceMemoryBytes = newValue }
    }
    public var voiceState: VoiceRuntimeState? { modelSlot.voiceState }
    public var capabilityGapPrompt: CapabilityGapPrompt? { modelSlot.capabilityGapPrompt }

    public var isTemporary: Bool {
        get { conversation.isTemporary }
        set { conversation.setTemporary(newValue) }
    }
    public var draftText: String {
        get { conversation.draftText }
        set { conversation.draftText = newValue }
    }
    public var draftAttachments: [TurnAttachment] {
        get { conversation.draftAttachments }
        set { conversation.draftAttachments = newValue }
    }
    public var timeline: [TimelineEntry] { conversation.timeline }
    public var messages: [TurnMessage] { conversation.messages }
    public var transcript: [LiveTranscriptEntry] { conversation.transcript }
    public var isGeneratingTurn: Bool { conversation.isGeneratingTurn }
    public var lastRecording: DualTrackRecordingRef? { conversation.lastRecording }
    public var recordings: [DualTrackRecordingRef] { conversation.recordings }
    public var temporaryMedia: TemporaryMediaVault { conversation.temporaryMedia }

    public var ambientStream: ConversationSummary { conversation.ambientStream }
    public var ambientStreamID: UUID { conversation.ambientStreamID }
    public var isViewingAmbientStream: Bool { conversation.isViewingAmbientStream }
    public var conversations: [ConversationSummary] { conversation.conversations }
    public var allConversations: [ConversationSummary] { conversation.allConversations }
    public var activeConversationID: UUID { conversation.activeConversationID }
    public var liveConversationID: UUID? { conversation.liveConversationID }
    public var liveSessionIsTemporary: Bool { conversation.liveSessionIsTemporary }
    public var searchQuery: String {
        get { conversation.searchQuery }
        set { conversation.searchQuery = newValue }
    }
    public var filteredConversations: [ConversationSummary] { conversation.filteredConversations }
    public var filteredAllConversations: [ConversationSummary] { conversation.filteredAllConversations }
    public func groupedFilteredConversations(now: Date = .now) -> [(group: ConversationDateGroup, items: [ConversationSummary])] {
        conversation.groupedFilteredConversations(now: now)
    }
    public var isViewingOtherConversationDuringLive: Bool { conversation.isViewingOtherConversationDuringLive }
    public var pendingDeletionConversation: ConversationTimelineStore.PendingConversationDeletion? {
        conversation.pendingDeletionConversation
    }

    public var lifecycle: LiveLifecycle { live.lifecycle }
    public var turnState: LiveTurnState { live.turnState }
    public var micOn: Bool { live.micOn }
    public var visionChannel: LiveVisionChannel { live.visionChannel }
    public var forceListen: Bool { live.forceListen }
    /// Visible conversation-active window (对话中); see `LiveDuplexController.conversationActiveSecondsRemaining`.
    public var isConversationActive: Bool { live.isConversationActive }
    public var pauseReason: LivePauseReason? { live.pauseReason }
    public var currentPressure: PressureLevel { live.currentPressure }
    public var visionState: VisionRuntimeState? { live.visionState }
    public var presenceMode: PresenceMode { live.presenceMode }
    public var presenceSensingEnabled: Bool { live.presenceSensingEnabled }
    public var selectedCameraDeviceID: String? { live.selectedCameraDeviceID }
    public var deskPresence: DeskPresenceState { live.deskPresence }
    public var faceOrientation: FaceOrientationCue { live.faceOrientation }
    public var proactivityLevel: ProactivityLevel {
        get { live.proactivityLevel }
        set { live.proactivityLevel = newValue }
    }
    public var liveSessionKind: LiveSessionKind { live.liveSessionKind }
    public var audioRetention: AudioRetentionPolicy {
        get { live.audioRetention }
        set { live.audioRetention = newValue }
    }
    public var idleAutoUnloadPolicy: IdleAutoUnloadPolicy {
        get { live.idleAutoUnloadPolicy }
        set { live.idleAutoUnloadPolicy = newValue }
    }
    public var ambient24hTextRecall: Bool {
        get { ambientRecall.isEnabled }
        set { ambientRecall.isEnabled = newValue }
    }
    public var pushToTalk: PushToTalkState { live.pushToTalk }
    public var isYieldedForAudioContention: Bool { live.isYieldedForAudioContention }
    public var audioContentionSource: String? { live.audioContentionSource }
    public var isScreenLocked: Bool { live.isScreenLocked }
    public var stepDownReason: PresenceStepDownReason? { live.stepDownReason }
    public var requiresManualPresenceResume: Bool { live.requiresManualPresenceResume }
    public var pendingAmbientReturnPrompt: AmbientReturnPrompt? { live.pendingAmbientReturnPrompt }
    public var pendingAwayReturnSummary: AwayReturnSummary? { live.pendingAwayReturnSummary }
    public var isAppLocked: Bool { reminders.isAppLocked }
    public var effectiveAudioWritesToDisk: Bool {
        let temp = live.isLiveNonEnded ? conversation.liveSessionIsTemporary : conversation.isTemporary
        return live.effectiveAudioWritesToDisk(isTemporary: temp)
    }
    public var hardwareCapture: HardwareCaptureTruth { live.hardwareCapture }
    public var outputRoute: AudioOutputRoute { live.outputRoute }
    public var elapsedSeconds: Int { live.elapsedSeconds }
    public var idleTimeoutSeconds: Int? {
        get { live.idleTimeoutSeconds }
        set { live.idleTimeoutSeconds = newValue }
    }
    public var customSystemPrompt: String {
        get { live.customSystemPrompt }
        set { live.customSystemPrompt = newValue }
    }
    public var idleCountdownSeconds: Int? { live.idleCountdownSeconds }
    public var nextCreditSeq: UInt64? { live.nextCreditSeq }
    public var hasInputCredit: Bool { live.hasInputCredit }
    public var currentEpoch: UInt64 { live.currentEpoch }
    public var lastPlaybackAck: (unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)? { live.lastPlaybackAck }

    public var latestTurnMetrics: TurnMetrics? { telemetry.latestTurnMetrics }
    public var lastTelemetrySource: TelemetrySource? { telemetry.lastTelemetrySource }
    public var latestMetrics: LiveUnitMetrics? { telemetry.latestMetrics }
    public var latestKv: LiveKvTelemetry? { telemetry.latestKv }
    public var lastSummary: LiveSessionSummary? { telemetry.lastSummary }
    public var footprint: RuntimeFootprint { telemetry.footprint }
    public var waveSamples: [WaveLevelSample] { telemetry.waveSamples }
    public var telemetryHistory: [TelemetryPoint] { telemetry.telemetryHistory }
    public var benchmarks: [String: ModelBenchmarkRecord] { telemetry.benchmarks }

    public var isActivelyCapturing: Bool { live.isActivelyCapturing }
    public var privacyStatement: PrivacyStatement { modelSlot.privacyStatement }
    public var isLiveNonEnded: Bool { live.isLiveNonEnded }
    public var isModelLoaded: Bool { modelSlot.isModelLoaded }
    public var canModifyLoadedModel: Bool {
        modelSlot.isModelLoaded && !live.isLiveNonEnded && !modelSlot.modelOperationInProgress && !conversation.isGeneratingTurn
    }
    public var qualityTier: LiveQualityTier { live.qualityTier }
    public var canReloadOrStartModel: Bool {
        modelSlot.canReloadOrStartModel && !live.isLiveNonEnded
    }
    public var l1VisionStatus: L1VisionStatus? { live.l1VisionStatus }
    public func memoryFit(for profile: ModelProfile) -> MemoryFitAssessment { modelSlot.memoryFit(for: profile) }
    public var memoryBreakdown: UnifiedMemoryBreakdown { modelSlot.memoryBreakdown }

    // MARK: - Conversation Management

    private func handleConversationSwitchOverlays(leaving previousID: UUID, wasTemporary: Bool) {
        if wasTemporary {
            // I5: temporary chat leaves zero trace in overlay history.
            overlays.clearConversation(previousID)
        } else {
            overlays.collapseForTopicShift(in: previousID)
        }
    }

    public func createNewConversation(isTemporary: Bool = false) throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        if isTemporary && live.isLiveNonEnded { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        let leavingID = conversation.activeConversationID
        let wasTemp = conversation.isTemporary
        conversation.createNewConversation(isTemporary: isTemporary)
        handleConversationSwitchOverlays(leaving: leavingID, wasTemporary: wasTemp)
        modelSlot.capabilityGapPrompt = nil
    }

    /// Toggles temporary conversation mode: enters a fresh temporary chat, or cancels/exits it back to ordinary mode.
    public func toggleTemporaryConversation() throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        guard !live.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        let leavingID = conversation.activeConversationID
        let wasTemp = conversation.isTemporary
        if conversation.isTemporary {
            conversation.exitTemporaryConversation()
        } else {
            conversation.createNewConversation(isTemporary: true)
        }
        handleConversationSwitchOverlays(leaving: leavingID, wasTemporary: wasTemp)
        modelSlot.capabilityGapPrompt = nil
    }

    public func clearAllConversations(makeTemporary: Bool = false) throws {
        guard !live.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        let idsToClear = conversation.conversations.map(\.id) + [conversation.activeConversationID]
        try conversation.clearAllConversations(makeTemporary: makeTemporary) { [mediaHost] rec in
            mediaHost.reclaimRecording(rec)
        }
        for id in Set(idsToClear) { overlays.clearConversation(id) }
        ambientRecall.clearAll()
        deletionTask?.cancel()
        deletionTask = nil
        modelSlot.capabilityGapPrompt = nil
    }

    public func restoreSavedTuning(preset: RunPreset, params: DuplexTuningParams) {
        modelSlot.restoreSavedTuning(preset: preset, params: params)
    }

    public func selectConversation(_ id: UUID) throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        let leavingID = conversation.activeConversationID
        let wasTemp = conversation.isTemporary
        conversation.selectConversation(id)
        if leavingID != conversation.activeConversationID {
            handleConversationSwitchOverlays(leaving: leavingID, wasTemporary: wasTemp)
        }
        modelSlot.capabilityGapPrompt = nil
    }

    public func selectAmbientStream() throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        let leavingID = conversation.activeConversationID
        let wasTemp = conversation.isTemporary
        conversation.selectAmbientStream()
        if leavingID != conversation.activeConversationID {
            handleConversationSwitchOverlays(leaving: leavingID, wasTemporary: wasTemp)
        }
        modelSlot.capabilityGapPrompt = nil
    }

    public func clearAmbientStream() throws {
        try conversation.clearAmbientStream { [mediaHost] rec in
            mediaHost.reclaimRecording(rec)
        }
    }

    @discardableResult
    public func pruneAmbientStream(olderThan cutoffDate: Date) throws -> Int {
        try conversation.pruneAmbientStream(olderThan: cutoffDate) { [mediaHost] rec in
            mediaHost.reclaimRecording(rec)
        }
    }

    public func returnToLiveConversation() throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        conversation.returnToLiveConversation()
    }

    public func deleteConversation(_ id: UUID) throws {
        guard pendingDeletionConversation?.summary.id != id else { return }
        try conversation.deleteConversation(id) { [mediaHost] rec in
            mediaHost.reclaimRecording(rec)
        }
        guard pendingDeletionConversation?.summary.id == id else { return }
        deletionTask?.cancel()
        let deadline = ContinuousClock.now + undoDeletionDelay
        deletionTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, self.pendingDeletionConversation?.summary.id == id else { return }
            self.commitConversationDeletion()
        }
    }

    public func renameConversation(_ id: UUID, title: String) {
        conversation.renameConversation(id, title: title)
    }

    public func deleteConversationImmediately(_ id: UUID) throws {
        let wasPending = pendingDeletionConversation?.summary.id == id
        try conversation.deleteConversationImmediately(id) { [mediaHost] rec in mediaHost.reclaimRecording(rec) }
        if wasPending {
            deletionTask?.cancel()
            deletionTask = nil
        }
    }

    public func undoConversationDeletion() {
        deletionTask?.cancel()
        deletionTask = nil
        conversation.undoConversationDeletion()
    }

    public func commitConversationDeletion() {
        deletionTask?.cancel()
        deletionTask = nil
        do { try conversation.commitConversationDeletion { [mediaHost] rec in mediaHost.reclaimRecording(rec) } }
        catch { lastRuntimeError = error.localizedDescription }
    }

    public func setTranscriptionState(conversationID: UUID, sessionID: UUID, state: SessionTranscriptionState) {
        conversation.setTranscriptionState(conversationID: conversationID, sessionID: sessionID, state: state)
    }

    public func applyUserTranscription(conversationID: UUID, sessionID: UUID, segments: [UserTranscriptSegment]) {
        conversation.applyUserTranscription(conversationID: conversationID, sessionID: sessionID, segments: segments)
    }

    // MARK: - Model & Session Actions

    private func checkModelOperation() throws {
        guard !live.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !live.liveClosing, !modelSlot.modelOperationInProgress else { throw StoreActionRejection.invalidState }
        switch modelSlot.bundleState {
        case .quarantined(_, true): throw StoreActionRejection.waitingForHelperReap
        case .loading, .unloading: throw StoreActionRejection.invalidState
        default: break
        }
    }

    public func loadModel(_ request: BundleLoadRequest) async throws {
        try checkModelOperation()
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        modelSlot.modelOperationInProgress = true
        defer { modelSlot.modelOperationInProgress = false }
        lastRuntimeError = nil
        modelSlot.bundleState = .loading(stage: "validating", progress: nil)
        do {
            try await runtime.loadBundle(request)
            modelSlot.pendingReloadRequired = false
        } catch {
            // I2: failure never switches place.
            if case .loading = modelSlot.bundleState { modelSlot.bundleState = .failed(reason: error.localizedDescription) }
            throw error
        }
    }

    public func unloadModel() async throws {
        try checkModelOperation()
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        modelSlot.modelOperationInProgress = true
        defer { modelSlot.modelOperationInProgress = false }
        let previous = modelSlot.bundleState
        modelSlot.previousLoadedBundleState = previous
        modelSlot.bundleState = .unloading
        do { try await runtime.unloadBundle() } catch {
            if case .unloading = modelSlot.bundleState { modelSlot.bundleState = previous }
            modelSlot.previousLoadedBundleState = nil
            throw error
        }
        modelSlot.previousLoadedBundleState = nil
    }

    public func setVoiceProfile(_ profile: VoiceProfileRequest) async throws {
        guard !live.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !conversation.isGeneratingTurn, !modelSlot.modelOperationInProgress, case .loaded = modelSlot.bundleState else {
            throw StoreActionRejection.invalidState
        }
        guard modelSlot.capabilities.allows(.voiceCloning) else { throw StoreActionRejection.capabilityUnavailable(.voiceCloning) }
        modelSlot.modelOperationInProgress = true
        defer { modelSlot.modelOperationInProgress = false }
        try await runtime.setVoice(profile)
    }

    public func startLiveSession(systemPrompt: String = "", kind: LiveSessionKind = .focusedCall) async throws {
        guard modelSlot.capabilities.allows(.liveVoice) else { throw StoreActionRejection.capabilityUnavailable(.liveVoice) }
        guard case .loaded = modelSlot.bundleState, !live.isLiveNonEnded, !live.liveClosing, !live.isSuspending,
              !live.isResuming, !live.playbackControlInProgress, !modelSlot.modelOperationInProgress,
              !conversation.isGeneratingTurn, live.currentPressure != .critical,
              !live.isScreenLocked, !reminders.isAppLocked else {
            throw StoreActionRejection.invalidState
        }

        onWillStartLiveSession?()
        lastRuntimeError = nil
        live.liveSessionKind = kind
        if kind == .ambientListening {
            live.presenceMode = .continuousAmbient
            live.steppedDownFromMode = nil
            live.stepDownReason = nil
            live.pendingAmbientReturnPrompt = nil
            live.requiresManualPresenceResume = false
        }
        live.lifecycle = .connecting
        live.setTurnState(.preparing)
        live.pauseReason = nil
        live.forceListen = false
        // Every call starts listening; a mute from the previous call must not carry over (push-to-listen re-mutes in the UI).
        live.micOn = true
        conversation.liveConversationID = conversation.activeConversationID
        conversation.liveSessionIsTemporary = conversation.isTemporary
        let sessionID = UUID()
        activeLiveSessionUUID = sessionID
        liveCaptureStarted = false
        conversation.recordLiveStart(sessionID: sessionID)
        live.elapsedSeconds = 0
        telemetry.resetForNewLiveSession()
        live.visionState = nil
        live.resetPipeline(epoch: 0)

        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPrompt = trimmedPrompt.isEmpty
            ? live.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmedPrompt
        let request = SessionStartRequest(sessionID: sessionID.uuidString,
                                          systemPrompt: resolvedPrompt, params: modelSlot.params)
        live.liveSessionID = request.sessionID
        do {
            try await runtime.startLiveSession(request)
        } catch {
            if live.liveSessionID == request.sessionID { closeLivePipeline() }
            throw error
        }
    }

    /// Starts continuous RAM-only ambient listening anchored to the pinned Today / Ambient Stream
    /// (cleanly leaving any temporary chat so `I5` isolation is never breached).
    public func startAmbientListeningSession(systemPrompt: String = "") async throws {
        if !conversation.isViewingAmbientStream {
            try selectAmbientStream()
        }
        try await startLiveSession(systemPrompt: systemPrompt, kind: .ambientListening)
    }

    public func interruptResponse() async throws {
        guard live.lifecycle == .active, !live.liveClosing, !live.playbackControlInProgress else { return }
        live.playbackControlInProgress = true
        live.pendingDirectUnit = nil
        defer { finishPlaybackControl() }
        try await stopPlaybackAndFlushAcks()
        guard live.lifecycle == .active, !live.liveClosing else { return }
        try await runtime.interrupt()
        if live.lifecycle == .active, live.turnState == .responding || live.turnState == .overlap {
            live.setTurnState(.listening)
        }
    }

    public func setForceListen(_ enabled: Bool) async throws {
        guard live.lifecycle == .active, !live.liveClosing, !live.playbackControlInProgress else { return }
        live.playbackControlInProgress = true
        defer { finishPlaybackControl() }
        if enabled {
            try await stopPlaybackAndFlushAcks()
            guard live.lifecycle == .active, !live.liveClosing else { return }
        }
        try await runtime.setForceListen(enabled)
        guard live.lifecycle == .active, !live.liveClosing else { return }
        live.forceListen = enabled
        live.setTurnState(enabled ? .forceListen : .listening)
    }

    public func setMicMuted(_ muted: Bool) {
        live.micOn = !muted
        if live.lifecycle == .active, !live.liveClosing { mediaHost.setMicMuted(muted) }
        if muted { live.pendingAudioUnit = nil }
        if muted && live.turnState == .userSpeaking {
            // Push-to-listen release (or muting mid-sentence) ends the user's turn.
            live.userFinishedSpeaking()
        } else if muted && live.turnState == .overlap {
            live.setTurnState(.listening)
        }
    }

    public func pauseForSystemReason(_ reason: LivePauseReason) async {
        if reason == .userPaused || reason == .headphoneUnplugged || reason == .screenLocked ||
            reason == .thermalCritical || reason == .lowBattery {
            let hardReason: PresenceStepDownReason = switch reason {
            case .headphoneUnplugged: .headphoneUnplugged
            case .screenLocked: .screenLocked
            case .thermalCritical: .thermalCritical
            case .lowBattery: .batteryCritical(percent: nil)
            case .userPaused, .idleTimeout, .appInterrupted: .userPaused
            }
            if live.presenceMode == .continuousAmbient {
                live.stepDownReason = hardReason
                live.requiresManualPresenceResume = true
                live.pendingAmbientReturnPrompt = nil
            }
        }
        guard beginSystemPause(reason) else { return }
        await suspendAfterPausing()
    }

    public func applySystemPressure(_ level: PressureLevel) async {
        await applyOperatingConditions(powerSource: hardwareProfile.powerSource, pressure: level)
    }

    public func applyPowerSource(_ powerSource: DevicePowerSource, at now: Date = .now) async {
        await applyOperatingConditions(powerSource: powerSource, pressure: live.currentPressure, at: now)
    }

    /// Evaluates battery & thermal conditions together (taking the more severe condition; thermal wins ties)
    /// to drive critical safety hard brakes (`L2`) vs smooth operational step-down from `.continuousAmbient`.
    public func applyOperatingConditions(
        powerSource: DevicePowerSource,
        pressure: PressureLevel,
        at now: Date = .now
    ) async {
        hardwareProfile.powerSource = powerSource
        live.currentPressure = pressure

        let batteryPercent: Int? = if case .battery(let percent) = powerSource { percent } else { nil }
        let isOnBattery: Bool = if case .battery = powerSource { true } else { false }
        let isBatteryCritical = batteryPercent.map { $0 < 5 } ?? false

        if pressure == .critical || isBatteryCritical {
            let hardReason: PresenceStepDownReason = pressure == .critical
                ? .thermalCritical
                : .batteryCritical(percent: batteryPercent)
            let pauseReason: LivePauseReason = pressure == .critical ? .thermalCritical : .lowBattery
            if live.pushToTalk.isActive { endPushToTalk() }
            mediaHost.stopCameraPresenceSensing()
            if live.presenceMode == .continuousAmbient || live.presenceMode == .wake {
                live.presenceMode = .standby
                live.steppedDownFromMode = nil
                live.stepDownReason = hardReason
                live.requiresManualPresenceResume = true
                live.pendingAmbientReturnPrompt = nil
            } else if live.presenceSensingEnabled {
                live.stepDownReason = hardReason
                live.requiresManualPresenceResume = true
            }
            let mustSuspend = beginSystemPause(pauseReason)
            if !live.isLiveNonEnded { mediaHost.stopAudioCapture() }
            do { try await runtime.setPressure(pressure) } catch { lastRuntimeError = error.localizedDescription }
            if mustSuspend { await suspendAfterPausing() }
            return
        }

        // Smooth operational step-down when on battery or thermal `.fair` / `.serious`.
        // Reminders remain alive at all times.
        let operationalStepDown: (target: PresenceMode, reason: PresenceStepDownReason)?
        if pressure == .serious {
            operationalStepDown = (.standby, .thermalSerious)
        } else if let percent = batteryPercent, percent < 10 {
            operationalStepDown = (.standby, .onBattery(percent: percent))
        } else if pressure == .fair {
            operationalStepDown = (.wake, .thermalFair)
        } else if isOnBattery {
            operationalStepDown = (.wake, .onBattery(percent: batteryPercent))
        } else {
            operationalStepDown = nil
        }

        if let stepDown = operationalStepDown {
            if live.presenceMode == .continuousAmbient {
                live.steppedDownFromMode = .continuousAmbient
                live.presenceMode = stepDown.target
                live.stepDownReason = stepDown.reason
                live.pendingAmbientReturnPrompt = nil
                if live.lifecycle == .active && live.liveSessionKind == .ambientListening {
                    setMicMuted(true)
                } else if !live.isLiveNonEnded && !live.pushToTalk.isActive {
                    mediaHost.stopAudioCapture()
                }
            } else if live.steppedDownFromMode == .continuousAmbient {
                live.stepDownReason = stepDown.reason
                live.pendingAmbientReturnPrompt = nil
                if stepDown.target == .standby {
                    live.presenceMode = .standby
                    if !live.isLiveNonEnded && !live.pushToTalk.isActive { mediaHost.stopAudioCapture() }
                }
            }
        } else if live.steppedDownFromMode == .continuousAmbient,
                  live.presenceMode != .continuousAmbient,
                  !live.isYieldedForAudioContention,
                  !live.isScreenLocked,
                  !live.requiresManualPresenceResume {
            let reason = live.stepDownReason ?? .onBattery(percent: nil)
            live.pendingAmbientReturnPrompt = AmbientReturnPrompt(
                targetMode: .continuousAmbient,
                stepDownReason: reason,
                headline: RuntimeCopy.ambientReturnHeadline(from: reason),
                createdAt: now
            )
        }

        do { try await runtime.setPressure(pressure) } catch { lastRuntimeError = error.localizedDescription }
    }

    // MARK: - 3-Tier Presence, Push-to-Talk & Tiered Interruption Actions

    /// Switches between `.standby`, `.wake`, and `.continuousAmbient`.
    public func setPresenceMode(_ mode: PresenceMode) {
        if mode == .continuousAmbient {
            guard !live.isScreenLocked, !reminders.isAppLocked, live.currentPressure != .critical else { return }
            if case .battery(let percent?) = hardwareProfile.powerSource, percent < 5 { return }
            live.presenceMode = .continuousAmbient
            live.steppedDownFromMode = nil
            live.stepDownReason = nil
            live.pendingAmbientReturnPrompt = nil
            live.requiresManualPresenceResume = false
            live.idleSilentSeconds = 0
            live.idleCountdownSeconds = nil
            return
        }
        live.presenceMode = mode
        live.steppedDownFromMode = nil
        live.pendingAmbientReturnPrompt = nil
        live.requiresManualPresenceResume = false
        if mode == .standby, !live.isLiveNonEnded, !live.pushToTalk.isActive {
            mediaHost.stopAudioCapture()
        }
    }

    /// Universal Push-to-Talk press available in `.standby`, `.wake`, and `.continuousAmbient`.
    public func beginPushToTalk(at now: Date = .now) throws {
        guard !reminders.isAppLocked, !live.isScreenLocked else { throw StoreActionRejection.appLocked }
        guard live.currentPressure != .critical else { throw StoreActionRejection.invalidState }
        guard !live.pushToTalk.isActive else { return }
        live.pushToTalk = PushToTalkState(isActive: true, previousPresenceMode: live.presenceMode, startedAt: now)
        if live.lifecycle == .active && !live.liveClosing {
            live.micMutedBeforePushToTalk = !live.micOn
            if !live.micOn { setMicMuted(false) }
        } else if !live.isLiveNonEnded {
            try mediaHost.startAudioCapture(
                isTemporary: conversation.isTemporary,
                conversationID: nil,
                sessionID: nil,
                ramOnly: true,
                audioRetention: .none
            )
            mediaHost.setMicMuted(false)
        }
    }

    /// Universal Push-to-Talk release: stops temporary mic capture (extinguishing `L1`) and restores prior mode.
    public func endPushToTalk() {
        guard live.pushToTalk.isActive else { return }
        let previous = live.pushToTalk.previousPresenceMode
        live.pushToTalk = PushToTalkState(isActive: false, previousPresenceMode: previous, startedAt: nil)
        if live.lifecycle == .active && !live.liveClosing {
            let wasSpeaking = live.turnState == .userSpeaking
            if live.micMutedBeforePushToTalk == true {
                setMicMuted(true)
            }
            if wasSpeaking && live.turnState != .thinking {
                // Releasing push-to-talk explicitly addressed the companion, so a reply is expected.
                live.userFinishedSpeaking(forceExpectReply: true)
            }
            live.micMutedBeforePushToTalk = nil
        } else if !live.isLiveNonEnded {
            if live.presenceMode != .continuousAmbient || live.isYieldedForAudioContention || live.requiresManualPresenceResume {
                mediaHost.stopAudioCapture()
            }
        }
        if !live.requiresManualPresenceResume && live.steppedDownFromMode == nil {
            live.presenceMode = previous
        }
    }

    /// Operational transition: external meeting/call audio contention automatically yields & mutes capture
    /// without destroying reminders; ending contention lands safely in `postContentionTargetMode` with a 1-click prompt.
    public func handleAudioContentionChanged(active: Bool, sourceName: String? = nil, at now: Date = .now) {
        if active {
            live.isYieldedForAudioContention = true
            live.audioContentionSource = sourceName
            if live.pushToTalk.isActive { endPushToTalk() }
            mediaHost.stopCameraPresenceSensing()
            if live.lifecycle == .active && !live.liveClosing {
                if live.micMutedBeforeContention == nil { live.micMutedBeforeContention = !live.micOn }
                setMicMuted(true)
            } else if !live.isLiveNonEnded {
                mediaHost.stopAudioCapture()
            }
            if live.presenceMode == .continuousAmbient {
                if live.steppedDownFromMode == nil { live.steppedDownFromMode = .continuousAmbient }
                live.stepDownReason = .audioContention(source: sourceName)
                live.pendingAmbientReturnPrompt = nil
            }
            return
        }

        guard live.isYieldedForAudioContention else { return }
        let previousSource = live.audioContentionSource
        live.isYieldedForAudioContention = false
        live.audioContentionSource = nil
        live.micMutedBeforeContention = nil

        if live.presenceSensingEnabled,
           !live.isScreenLocked,
           !reminders.isAppLocked,
           !live.requiresManualPresenceResume,
           live.currentPressure != .critical {
            try? mediaHost.startCameraPresenceSensing(deviceUniqueID: live.selectedCameraDeviceID)
        }

        if live.steppedDownFromMode == .continuousAmbient {
            let isOnBattery: Bool = if case .battery = hardwareProfile.powerSource { true } else { false }
            if case .audioContention = live.stepDownReason {
                live.presenceMode = live.postContentionTargetMode
            }
            if !isOnBattery && live.currentPressure == .nominal && !live.isScreenLocked && !live.requiresManualPresenceResume {
                let reason = live.stepDownReason ?? .audioContention(source: previousSource)
                live.pendingAmbientReturnPrompt = AmbientReturnPrompt(
                    targetMode: .continuousAmbient,
                    stepDownReason: reason,
                    headline: RuntimeCopy.ambientReturnHeadline(from: reason),
                    createdAt: now
                )
            }
        }
    }

    /// 1-click return to `.continuousAmbient` once plugged back in and cool (or after contention ends).
    public func confirmReturnToContinuousAmbient() throws {
        guard !live.isScreenLocked, !reminders.isAppLocked, !live.requiresManualPresenceResume,
              live.currentPressure != .critical else {
            throw StoreActionRejection.manualResumeRequired
        }
        guard live.pendingAmbientReturnPrompt != nil || live.steppedDownFromMode == .continuousAmbient else {
            throw StoreActionRejection.invalidState
        }
        live.presenceMode = .continuousAmbient
        live.steppedDownFromMode = nil
        live.stepDownReason = nil
        live.pendingAmbientReturnPrompt = nil
        if live.lifecycle == .active && live.liveSessionKind == .ambientListening && !live.isYieldedForAudioContention {
            setMicMuted(false)
        }
    }

    public func dismissAmbientReturnPrompt() {
        live.pendingAmbientReturnPrompt = nil
        live.steppedDownFromMode = nil
    }

    /// Safety hard brake (`L2` / `I8`): screen lock stops capture immediately and records away timestamp.
    public func handleScreenLocked(at now: Date = .now) async {
        live.isScreenLocked = true
        live.lockedAt = now
        live.deskPresence = .away(since: now)
        live.noPersonSince = nil
        if live.pushToTalk.isActive { endPushToTalk() }
        mediaHost.stopCameraPresenceSensing()
        if live.presenceMode == .continuousAmbient {
            live.preLockPresenceMode = .continuousAmbient
            live.stepDownReason = .screenLocked
            live.requiresManualPresenceResume = true
            live.pendingAmbientReturnPrompt = nil
        } else if live.presenceSensingEnabled {
            live.stepDownReason = .screenLocked
            live.requiresManualPresenceResume = true
        }
        if beginSystemPause(.screenLocked) {
            await suspendAfterPausing()
        } else if !live.isLiveNonEnded {
            mediaHost.stopAudioCapture()
        }
    }

    /// Screen unlock / return to desk: computes elapsed away time & missed reminders (`AwayReturnSummary`),
    /// NEVER auto-resuming mic capture (`L2`).
    @discardableResult
    public func handleScreenUnlocked(at now: Date = .now) -> AwayReturnSummary {
        live.isScreenLocked = false
        live.deskPresence = .present
        live.noPersonSince = nil
        let awayStart = live.lockedAt ?? now
        live.lockedAt = nil
        let catchUp = reminders.recordAwayReturn(awayStartedAt: awayStart, returnedAt: now)
        let needsConfirm = live.requiresManualPresenceResume || live.lifecycle == .paused
        let headline = Self.awayReturnHeadline(missed: catchUp.missedReminders, needsConfirm: needsConfirm)
        let summary = AwayReturnSummary(
            awayStartedAt: awayStart,
            returnedAt: now,
            elapsedSeconds: catchUp.elapsedSeconds,
            missedReminders: catchUp.missedReminders,
            headline: headline,
            requiresManualResume: needsConfirm
        )
        // Surface the banner only when it carries an action (manual resume) or something the user missed;
        // an idle return (nothing captured before the lock, nothing missed) shows nothing.
        live.pendingAwayReturnSummary = (needsConfirm || !catchUp.missedReminders.isEmpty) ? summary : nil
        return summary
    }

    /// Neutral banner headline: a question only when there is a resume decision to make.
    static func awayReturnHeadline(missed: [ReminderItem], needsConfirm: Bool) -> String {
        switch (missed.count, needsConfirm) {
        case (0, false):
            return ""
        case (0, true):
            return CoreL10n.string("屏幕锁定期间已停止聆听。是否继续聆听？")
        case (1, false):
            let time = missed[0].fireAt.formatted(date: .omitted, time: .shortened)
            return CoreL10n.string("\(time) 的提醒「\(missed[0].title)」已错过。")
        case (1, true):
            let time = missed[0].fireAt.formatted(date: .omitted, time: .shortened)
            return CoreL10n.string("\(time) 的提醒「\(missed[0].title)」已错过。是否继续聆听？")
        case (let count, false):
            return CoreL10n.string("离开期间错过 \(count) 条提醒。")
        case (let count, true):
            return CoreL10n.string("离开期间错过 \(count) 条提醒。是否继续聆听？")
        }
    }

    /// Explicit manual confirmation after a safety hard brake (`L2`: `L3` unplug, lock return, critical protection).
    public func confirmResumePresenceAfterHardBrake() async throws {
        guard !live.isScreenLocked, !reminders.isAppLocked, live.currentPressure != .critical else {
            throw StoreActionRejection.manualResumeRequired
        }
        if case .battery(let percent?) = hardwareProfile.powerSource, percent < 5 {
            throw StoreActionRejection.manualResumeRequired
        }
        let priorPreLockMode = live.preLockPresenceMode
        let priorStepDownReason = live.stepDownReason
        if live.lifecycle == .paused {
            try await userResumeFromPause()
        }
        let target = priorPreLockMode
            ?? (priorStepDownReason == .headphoneUnplugged ? .continuousAmbient : live.presenceMode)
        live.preLockPresenceMode = nil
        live.requiresManualPresenceResume = false
        live.stepDownReason = nil
        live.pendingAwayReturnSummary = nil
        live.presenceMode = target
        if live.presenceSensingEnabled, !live.isYieldedForAudioContention {
            try? mediaHost.startCameraPresenceSensing(deviceUniqueID: live.selectedCameraDeviceID)
        }
    }

    public func dismissAwayReturnSummary() {
        live.pendingAwayReturnSummary = nil
    }

    // MARK: - Optional Camera Presence Sensing & Soft Away State (`live-session.md` §3)

    /// Enables or disables camera presence sensing (available in any presence mode; lights `L1` camera truth).
    public func setPresenceSensingEnabled(_ enabled: Bool, deviceUniqueID: String? = nil) throws {
        if let deviceUniqueID {
            live.selectedCameraDeviceID = deviceUniqueID.isEmpty ? nil : deviceUniqueID
        }
        guard enabled else {
            live.presenceSensingEnabled = false
            live.noPersonSince = nil
            live.faceOrientation = .unknown
            mediaHost.stopCameraPresenceSensing()
            if !live.isScreenLocked, live.deskPresence.isAway {
                live.deskPresence = .present
                if live.lifecycle == .active, live.turnState == .away {
                    live.setTurnState(live.forceListen ? .forceListen : .listening)
                }
            }
            return
        }

        guard !live.isScreenLocked, !reminders.isAppLocked else {
            throw StoreActionRejection.appLocked
        }
        guard live.currentPressure != .critical else {
            throw StoreActionRejection.invalidState
        }
        if case .battery(let percent?) = hardwareProfile.powerSource, percent < 5 {
            throw StoreActionRejection.invalidState
        }

        live.presenceSensingEnabled = true
        if !live.isYieldedForAudioContention {
            do {
                try mediaHost.startCameraPresenceSensing(deviceUniqueID: live.selectedCameraDeviceID)
            } catch {
                live.presenceSensingEnabled = false
                throw error
            }
        }
    }

    /// Selects a specific camera unique ID (`nil` or empty = follow system default) for presence sensing.
    public func selectCameraDevice(_ deviceUniqueID: String?) throws {
        let normalized = deviceUniqueID.flatMap { $0.isEmpty ? nil : $0 }
        guard live.selectedCameraDeviceID != normalized else { return }
        live.selectedCameraDeviceID = normalized
        if live.presenceSensingEnabled,
           !live.isScreenLocked,
           !reminders.isAppLocked,
           !live.isYieldedForAudioContention,
           live.currentPressure != .critical {
            mediaHost.stopCameraPresenceSensing()
            try mediaHost.startCameraPresenceSensing(deviceUniqueID: normalized)
        }
    }

    /// Processes a local Vision desk-presence observation (`AVCaptureSession` + `Vision`, RAM-only).
    /// Enters soft `.away(since:)` after debounce; auto-resumes on return (NOT an `L2` hard brake)
    /// and surfaces a summary ONLY when reminders were missed while away.
    public func applyDeskPresenceObservation(_ observation: DeskPresenceObservation) {
        guard !live.isScreenLocked, !reminders.isAppLocked else { return }
        live.faceOrientation = observation.faceOrientation

        if observation.personDetected {
            live.noPersonSince = nil
            if case .away(let awayStart) = live.deskPresence {
                live.deskPresence = .present
                if live.lifecycle == .active, live.turnState == .away {
                    live.setTurnState(live.forceListen ? .forceListen : .listening)
                }
                let catchUp = reminders.recordAwayReturn(awayStartedAt: awayStart, returnedAt: observation.observedAt)
                if !catchUp.missedReminders.isEmpty {
                    let headline = Self.awayReturnHeadline(missed: catchUp.missedReminders, needsConfirm: false)
                    live.pendingAwayReturnSummary = AwayReturnSummary(
                        awayStartedAt: awayStart,
                        returnedAt: observation.observedAt,
                        elapsedSeconds: catchUp.elapsedSeconds,
                        missedReminders: catchUp.missedReminders,
                        headline: headline,
                        requiresManualResume: false
                    )
                }
            }
            return
        }

        let missingSince = live.noPersonSince ?? observation.observedAt
        live.noPersonSince = missingSince
        guard !live.deskPresence.isAway else { return }
        if observation.observedAt.timeIntervalSince(missingSince) >= max(0, live.awayDebounceSeconds) {
            live.deskPresence = .away(since: missingSince)
            live.clearConversationClock()
            if live.lifecycle == .active,
               live.turnState != .preparing,
               live.turnState != .paused,
               live.turnState != .restarting {
                live.setTurnState(.away)
            }
        }
    }

    /// `I8` App Lock toggle: locking immediately stops active capture, cancels in-flight turn generation,
    /// and gates reminder notification deep-links (kept distinct from OS screen lock);
    /// unlocking NEVER auto-resumes capture (`L2`) and does not clear an active OS screen lock.
    public func setAppLocked(_ locked: Bool, at now: Date = .now) async {
        reminders.isAppLocked = locked
        live.isAppLocked = locked
        if locked {
            if live.pushToTalk.isActive { endPushToTalk() }
            mediaHost.stopCameraPresenceSensing()
            if live.presenceMode == .continuousAmbient {
                if live.preLockPresenceMode == nil { live.preLockPresenceMode = .continuousAmbient }
                live.stepDownReason = .screenLocked
                live.requiresManualPresenceResume = true
                live.pendingAmbientReturnPrompt = nil
            }
            if beginSystemPause(.screenLocked) {
                await suspendAfterPausing()
            } else if !live.isLiveNonEnded {
                mediaHost.stopAudioCapture()
            }
            await cancelTurnGeneration()
        }
        _ = now
    }

    /// Evaluates whether the idle model auto-unload timer should fire.
    /// Returns `false` while plugged in and in `.continuousAmbient`.
    public func shouldAutoUnloadIdleModel(idleSeconds: Int, powerSource: DevicePowerSource? = nil) -> Bool {
        live.shouldAutoUnloadIdleModel(
            idleSeconds: idleSeconds,
            powerSource: powerSource ?? hardwareProfile.powerSource,
            isGeneratingTurn: conversation.isGeneratingTurn
        )
    }

    // MARK: - Ambient 24h Text Recall Facade (Strict I5 Isolation)

    @discardableResult
    public func recordAmbientRecallText(
        _ text: String,
        speaker: AmbientRecallEntry.Speaker = .contextSummary,
        now: Date = .now
    ) -> AmbientRecallEntry? {
        let isTemp = conversation.isTemporary || (live.isLiveNonEnded && conversation.liveSessionIsTemporary)
        return ambientRecall.record(text: text, speaker: speaker, isTemporaryConversation: isTemp, now: now)
    }

    public func ambientRecallEntries(now: Date = .now) -> [AmbientRecallEntry] {
        let isTemp = conversation.isTemporary || (live.isLiveNonEnded && conversation.liveSessionIsTemporary)
        return ambientRecall.activeEntries(isTemporaryConversation: isTemp, now: now)
    }

    // MARK: - Dialogue Overlay & Card Terminal-State Facade (`information-architecture.md`)

    public var visibleOverlays: [ConversationOverlayCard] {
        overlays.visibleCards(for: conversation.activeConversationID)
    }

    public var retrievableCollapsedOverlays: [ConversationOverlayCard] {
        guard !conversation.isTemporary else { return [] }
        return overlays.retrievableCollapsedCards(for: conversation.activeConversationID)
    }

    public var activeLiveHandoffOverlay: ConversationOverlayCard? {
        overlays.activeLiveHandoff(for: conversation.activeConversationID)
    }

    /// Card-first active due-reminder overlays for HUD/main-window rendering (hidden when locked or away).
    /// Filtered against authoritative `reminders.items` (`I13`) so resolving a reminder on any surface clears its overlay.
    public var activeDueReminderOverlays: [ConversationOverlayCard] {
        guard !live.isScreenLocked, !reminders.isAppLocked, !live.deskPresence.isAway else { return [] }
        return overlays.activeDueReminderCards.filter { card in
            guard case .dueReminder(let reminderID, _) = card.kind else { return false }
            guard let item = reminders.items.first(where: { $0.id == reminderID }) else { return false }
            return item.status == .triggered || item.status == .missedWhileAway
        }
    }

    @discardableResult
    public func presentOverlay(
        _ kind: ConversationOverlayKind,
        in conversationID: UUID? = nil,
        timeoutSeconds: Int? = nil,
        at now: Date = .now
    ) -> ConversationOverlayCard {
        overlays.present(kind, in: conversationID ?? conversation.activeConversationID, timeoutSeconds: timeoutSeconds, at: now)
    }

    /// Confirms an overlay card via click or user-attributed voice, running the exact same underlying action.
    public func confirmOverlay(
        id: UUID,
        by source: OverlayResolutionSource = .click,
        at now: Date = .now
    ) async throws {
        guard let card = overlays.card(id: id), card.state == .active else { return }
        switch card.kind {
        case .liveHandoff(let targetModelID, _, _):
            if live.isLiveNonEnded {
                await endLiveSession()
            }
            if let profile = modelSlot.availableModels.first(where: { $0.id == targetModelID }),
               profile.id != modelSlot.selectedModel.id {
                try await switchModel(to: profile)
            }
            overlays.settle(id: id, confirmed: true, by: source, at: now)

        case .reminderProposal(let title, let fireAt, let tier, let snippet):
            guard !conversation.isTemporary else {
                throw StoreActionRejection.temporaryConversationForbidsReminders
            }
            _ = try await scheduleReminder(
                title: title,
                contextSnippet: snippet,
                tier: tier,
                fireAt: fireAt,
                conversationID: card.conversationID,
                now: now
            )
            overlays.settle(id: id, confirmed: true, by: source, at: now)

        case .attentionNoteProposal(let note):
            guard !conversation.isTemporary else {
                throw StoreActionRejection.invalidState
            }
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw StoreActionRejection.invalidState }
            onAttentionNoteConfirmed?(trimmed)
            overlays.settle(id: id, confirmed: true, by: source, at: now)

        case .preferenceProposal(let text):
            guard !conversation.isTemporary else {
                throw StoreActionRejection.invalidState
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw StoreActionRejection.invalidState }
            onPreferenceConfirmed?(trimmed)
            overlays.settle(id: id, confirmed: true, by: source, at: now)

        case .dueReminder(let reminderID, _):
            _ = try await reminders.completeReminder(id: reminderID, now: now)
            overlays.settle(id: id, confirmed: true, by: source, at: now)

        case .waitingTask, .informationalNotice:
            overlays.settle(id: id, confirmed: true, by: source, at: now)
        }
    }

    /// Dismisses an overlay card without executing any pending side effect.
    public func dismissOverlay(
        id: UUID,
        by source: OverlayResolutionSource = .click,
        at now: Date = .now
    ) {
        overlays.settle(id: id, confirmed: false, by: source, at: now)
    }

    /// Snoozes a due-reminder overlay by `bySeconds` (default 10 minutes) and closes the card.
    public func snoozeDueReminderOverlay(
        id: UUID,
        bySeconds: TimeInterval = 600,
        by source: OverlayResolutionSource = .click,
        at now: Date = .now
    ) async throws {
        guard let card = overlays.card(id: id), card.state == .active,
              case .dueReminder(let reminderID, _) = card.kind else { return }
        _ = try await reminders.snoozeReminder(id: reminderID, by: bySeconds, now: now)
        overlays.settle(id: id, confirmed: true, by: source, at: now)
    }

    /// Re-opens an unhandled confirmation card that previously collapsed into conversation history.
    @discardableResult
    public func reopenCollapsedOverlay(id: UUID, at now: Date = .now) -> ConversationOverlayCard? {
        overlays.reopenCollapsedCard(id: id, at: now)
    }

    /// Applies a spoken response ("好" / "不用" / "知道了" / "延后") to the top active overlay.
    /// Enforces `I13` (only `.userMicrophone` attribution may act) and `L2` (never bypasses safety hard brakes).
    @discardableResult
    public func handleSpokenOverlayResponse(
        _ utterance: String,
        attribution: UtteranceAttribution,
        at now: Date = .now
    ) async -> Bool {
        guard attribution.allowsUserFactOrAction else { return false }
        guard let intent = SpokenOverlayIntent.parse(utterance) else { return false }

        let targetCard = visibleOverlays.last(where: { $0.state == .active }) ?? activeDueReminderOverlays.last
        if let activeCard = targetCard {
            switch intent {
            case .confirm:
                do {
                    try await confirmOverlay(id: activeCard.id, by: .voiceUser, at: now)
                    return true
                } catch {
                    lastRuntimeError = error.localizedDescription
                    return false
                }
            case .dismiss:
                if case .dueReminder(let reminderID, _) = activeCard.kind {
                    await reminders.cancelReminder(id: reminderID, now: now)
                }
                dismissOverlay(id: activeCard.id, by: .voiceUser, at: now)
                return true
            case .acknowledge:
                if activeCard.category == .informational {
                    dismissOverlay(id: activeCard.id, by: .voiceUser, at: now)
                    return true
                }
                if case .dueReminder = activeCard.kind {
                    dismissOverlay(id: activeCard.id, by: .voiceUser, at: now)
                    return true
                }
                return false
            case .snooze:
                if case .dueReminder = activeCard.kind {
                    do {
                        try await snoozeDueReminderOverlay(id: activeCard.id, by: .voiceUser, at: now)
                        return true
                    } catch {
                        lastRuntimeError = error.localizedDescription
                        return false
                    }
                }
                return false
            }
        }

        // Fall back to top non-hard-brake presence banners (`L2`: hard brakes strictly require manual click).
        if live.pendingAmbientReturnPrompt != nil, !live.requiresManualPresenceResume {
            switch intent {
            case .confirm:
                do {
                    try confirmReturnToContinuousAmbient()
                    return true
                } catch {
                    lastRuntimeError = error.localizedDescription
                    return false
                }
            case .dismiss, .acknowledge:
                dismissAmbientReturnPrompt()
                return true
            case .snooze:
                return false
            }
        }

        if let summary = live.pendingAwayReturnSummary,
           !summary.requiresManualResume,
           !live.requiresManualPresenceResume,
           (intent == .acknowledge || intent == .dismiss) {
            dismissAwayReturnSummary()
            return true
        }

        return false
    }

    /// Expires timed-out overlays and non-hard-brake informational banners (`information-architecture.md` rules 2–3).
    /// `L2` safety hard-brake banners never auto-expire or auto-execute.
    public func expireTimedOutOverlays(at now: Date = .now) {
        overlays.expireTimedOutCards(at: now)
        if informationalBannerTimeoutSeconds > 0 {
            if let prompt = live.pendingAmbientReturnPrompt,
               now.timeIntervalSince(prompt.createdAt) >= informationalBannerTimeoutSeconds {
                live.pendingAmbientReturnPrompt = nil
            }
            if let summary = live.pendingAwayReturnSummary,
               !summary.requiresManualResume,
               !live.requiresManualPresenceResume,
               now.timeIntervalSince(summary.returnedAt) >= informationalBannerTimeoutSeconds {
                live.pendingAwayReturnSummary = nil
            }
        }
    }

    // MARK: - Hybrid Two-Tier Reminder Facade (I5 / I8 / I9)

    @discardableResult
    public func scheduleReminder(
        title: String,
        contextSnippet: String? = nil,
        tier: ReminderTier,
        fireAt: Date,
        recurrence: ReminderRecurrence = .once,
        conversationID: UUID? = nil,
        now: Date = .now
    ) async throws -> ReminderItem {
        let targetConversationID = conversationID ?? conversation.activeConversationID
        return try await reminders.scheduleReminder(
            title: title,
            contextSnippet: contextSnippet,
            tier: tier,
            fireAt: fireAt,
            recurrence: recurrence,
            conversationID: targetConversationID,
            conversationIsAmbientStream: targetConversationID == conversation.ambientStreamID,
            isTemporaryConversation: conversation.isTemporary,
            now: now
        )
    }

    // MARK: - I13 User-Side Fact Attribution & Card-First Delivery (`state-and-invariants.md` I13, `memory-agent-routing.md` §0.3)

    /// Records a reminder extracted from a spoken turn strictly under `I13`:
    /// - `.userMicrophone`: writes authoritatively to `ReminderStore` (blocked in `I5` temp chat).
    /// - `.uncertain`: NEVER writes directly; raises a `.reminderProposal` confirmation card.
    /// - `.modelOutput` / `.systemAudio`: strictly rejected with zero side effects.
    @discardableResult
    public func recordFactReminderFromUtterance(
        title: String,
        contextSnippet: String? = nil,
        tier: ReminderTier,
        fireAt: Date,
        recurrence: ReminderRecurrence = .once,
        attribution: UtteranceAttribution,
        conversationID: UUID? = nil,
        now: Date = .now
    ) async throws -> UserFactWriteOutcome<ReminderItem> {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .rejected(.emptyContent) }
        guard !conversation.isTemporary else { return .rejected(.temporaryConversation) }
        switch attribution {
        case .modelOutput, .systemAudio:
            return .rejected(.nonUserAttribution)
        case .uncertain:
            let card = presentOverlay(
                .reminderProposal(title: trimmed, fireAt: fireAt, tier: tier, contextSnippet: contextSnippet),
                in: conversationID ?? conversation.activeConversationID,
                at: now
            )
            return .needsConfirmation(card)
        case .userMicrophone:
            let item = try await scheduleReminder(
                title: trimmed,
                contextSnippet: contextSnippet,
                tier: tier,
                fireAt: fireAt,
                recurrence: recurrence,
                conversationID: conversationID,
                now: now
            )
            return .committed(item)
        }
    }

    /// Records a global user preference candidate strictly under `I13` and `I5`:
    /// - `.userMicrophone`: invokes `onPreferenceConfirmed` and returns `.committed`.
    /// - `.uncertain`: raises a `.preferenceProposal` confirmation card without writing.
    /// - `.modelOutput` / `.systemAudio`: strictly rejected.
    @discardableResult
    public func recordFactPreferenceFromUtterance(
        _ preference: String,
        attribution: UtteranceAttribution,
        now: Date = .now
    ) -> UserFactWriteOutcome<String> {
        let trimmed = preference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .rejected(.emptyContent) }
        guard !conversation.isTemporary else { return .rejected(.temporaryConversation) }
        switch attribution {
        case .modelOutput, .systemAudio:
            return .rejected(.nonUserAttribution)
        case .uncertain:
            let card = presentOverlay(.preferenceProposal(text: trimmed), at: now)
            return .needsConfirmation(card)
        case .userMicrophone:
            onPreferenceConfirmed?(trimmed)
            return .committed(trimmed)
        }
    }

    /// Records an ambient 24h recall text entry while enforcing `I13` speaker attribution:
    /// only `.userMicrophone` may be stored as `.user`; `.systemAudio` and `.uncertain` never enter user recall.
    @discardableResult
    public func recordAmbientRecallFromUtterance(
        _ text: String,
        attribution: UtteranceAttribution,
        now: Date = .now
    ) -> AmbientRecallEntry? {
        switch attribution {
        case .userMicrophone:
            return recordAmbientRecallText(text, speaker: .user, now: now)
        case .modelOutput:
            return recordAmbientRecallText(text, speaker: .assistant, now: now)
        case .systemAudio, .uncertain:
            return nil
        }
    }

    /// Evaluates due reminders and deterministically routes each triggered item (`memory-agent-routing.md` §0.3):
    /// - User at desk & unlocked → `.overlayCard` (raises `.dueReminder` card first; Omni voice is an enhancement).
    /// - User away from desk, screen-locked, or app-locked → `.systemNotification` (never opens HUD or speaks).
    @discardableResult
    public func evaluateDueRemindersWithDelivery(
        now: Date = .now,
        politeDeferralSeconds: TimeInterval = 15
    ) -> [DueReminderDelivery] {
        let isAwayOrLocked = live.deskPresence.isAway || live.isScreenLocked || reminders.isAppLocked
        let shouldDefer = !isAwayOrLocked && (
            live.isYieldedForAudioContention ||
            (live.lifecycle == .active && (live.turnState == .userSpeaking || live.turnState == .overlap))
        )
        let triggered = reminders.evaluateDueReminders(
            now: now,
            deferPolitely: shouldDefer,
            politeDeferralSeconds: politeDeferralSeconds
        )
        let route: DueReminderDeliveryRoute = isAwayOrLocked ? .systemNotification : .overlayCard
        return triggered.map { item in
            if route == .overlayCard {
                let targetConversation = item.conversationID ?? conversation.ambientStreamID
                presentOverlay(
                    .dueReminder(reminderID: item.id, title: item.title),
                    in: targetConversation,
                    at: now
                )
            }
            return DueReminderDelivery(reminder: item, route: route)
        }
    }

    @discardableResult
    public func evaluateDueReminders(now: Date = .now, politeDeferralSeconds: TimeInterval = 15) -> [ReminderItem] {
        evaluateDueRemindersWithDelivery(now: now, politeDeferralSeconds: politeDeferralSeconds).map(\.reminder)
    }

    public func handleReminderNotificationTap(reminderID: UUID) -> ReminderNotificationNavigationDecision {
        reminders.handleSystemNotificationTap(reminderID: reminderID)
    }

    @discardableResult
    public func consumePendingReminderNotificationAfterUnlock() throws -> PendingReminderNavigation? {
        guard let pending = reminders.consumePendingNotificationAfterUnlock() else { return nil }
        if let targetID = pending.conversationID {
            try selectConversation(targetID)
        }
        return pending
    }

    private func stopLiveHardwareAndBuffers() {
        mediaHost.stopAudioCapture()
        clearLiveMediaBuffers()
    }

    private func pauseLiveHardwareAndBuffers() {
        mediaHost.pauseAudioCapture()
        clearLiveMediaBuffers()
    }

    private func clearLiveMediaBuffers() {
        mediaHost.flushPlaybackImmediately()
        live.pendingDirectUnit = nil
        live.pendingAudioUnit = nil
        live.pendingImageJPEG = nil
        live.currentVisionFrame = nil
        live.userSpeechHoldTicks = 0
    }

    private func beginSystemPause(_ reason: LivePauseReason) -> Bool {
        guard live.lifecycle == .active, !live.liveClosing else { return false }
        live.isSuspending = true
        live.pauseReason = reason
        live.pauseStartedElapsed = live.elapsedSeconds
        live.forceListen = false
        live.lifecycle = .paused
        live.idleSilentSeconds = 0
        live.idleCountdownSeconds = nil
        pauseLiveHardwareAndBuffers()
        live.clearConversationClock()
        live.setTurnState(.paused)
        return true
    }

    private func suspendAfterPausing() async {
        defer { live.isSuspending = false }
        let session = live.liveSessionID
        _ = await live.inputTask?.result
        guard live.lifecycle == .paused, live.liveSessionID == session, !live.liveClosing else { return }
        do { try await runtime.suspend() } catch { lastRuntimeError = error.localizedDescription }
    }

    public func userResumeFromPause() async throws {
        guard live.lifecycle == .paused else { throw StoreActionRejection.invalidState }
        guard !live.isSuspending, !live.isResuming, !live.liveClosing, live.currentPressure != .critical else {
            throw StoreActionRejection.manualResumeRequired
        }
        live.isResuming = true
        defer { live.isResuming = false }
        let session = live.liveSessionID
        let reason = live.pauseReason ?? .userPaused
        let gapDuration = max(1, live.elapsedSeconds - (live.pauseStartedElapsed ?? live.elapsedSeconds))
        try await runtime.resume()
        guard live.lifecycle == .paused, live.liveSessionID == session, !live.liveClosing else { throw StoreActionRejection.invalidState }
        guard live.currentPressure != .critical else {
            try await runtime.suspend()
            throw StoreActionRejection.manualResumeRequired
        }
        do {
            let writesDisk = live.effectiveAudioWritesToDisk(isTemporary: conversation.liveSessionIsTemporary)
            if liveCaptureStarted && writesDisk { try mediaHost.resumeAudioCapture() }
            else { try startLiveAudioCapture() }
        } catch {
            mediaHost.pauseAudioCapture()
            do { try await runtime.suspend() } catch { lastRuntimeError = error.localizedDescription }
            throw error
        }
        mediaHost.setMicMuted(!live.micOn)
        live.pauseReason = nil
        live.pauseStartedElapsed = nil
        if live.stepDownReason?.isSafetyHardBrake == true {
            live.stepDownReason = nil
        }
        live.requiresManualPresenceResume = false
        live.keepLiveSessionAlive()
        live.lifecycle = .active
        live.setTurnState(.listening)
        syncElapsedTimer()
        appendLiveEntry(.gap(reason: reason, durationSeconds: gapDuration))
    }

    public func endLiveSession() async {
        guard live.isLiveNonEnded, !live.liveClosing else { return }
        live.liveClosing = true
        defer { live.liveClosing = false }
        stopLiveHardwareAndBuffers()
        _ = await live.inputTask?.result
        if live.isLiveNonEnded {
            do { try await runtime.finish() } catch { lastRuntimeError = error.localizedDescription }
        }
        // A successful adapter emits `.closed` first. Finalize without a summary only
        // when the terminal event was not delivered.
        if live.isLiveNonEnded { closeLivePipeline() }
    }

    // MARK: - Profile Selection & Turn-Based Conversation

    public func switchModel(to profile: ModelProfile) async throws {
        try checkModelOperation()
        guard !conversation.isCancellingTurn else { throw StoreActionRejection.invalidState }
        try modelSlot.requireMemoryFit(for: profile)
        if profile == modelSlot.selectedModel, modelSlot.residentModelIDs.contains(profile.id) {
            modelSlot.capabilityGapPrompt = nil
            return
        }
        modelSlot.modelOperationInProgress = true
        modelSlot.loadingProfileID = profile.id
        let previousModel = modelSlot.selectedModel
        let conversationID = conversation.activeConversationID
        let hasResidentOmni = modelSlot.availableModels.contains {
            $0.family == .omniDuplex && modelSlot.residentModelIDs.contains($0.id)
        }
        let preserveCoResident = runtime.supportsCoResidentSpecialists &&
            modelSlot.isModelLoaded &&
            (hasResidentOmni || previousModel.family == .omniDuplex || profile.family == .omniDuplex)
        lastRuntimeError = nil
        defer {
            modelSlot.loadingProfileID = nil
            modelSlot.modelOperationInProgress = false
        }
        await cancelTurnGeneration()
        if !preserveCoResident {
            if modelSlot.isModelLoaded {
                try await runtime.unloadBundle()
            }
            modelSlot.residentModelIDs.removeAll()
            modelSlot.bundleState = .unloaded
            live.visionState = nil
            modelSlot.voiceState = nil
            telemetry.footprint.helperBytes = nil
        }
        do {
            try await runtime.selectModelProfile(profile)
        } catch {
            if case .quarantined = modelSlot.bundleState { throw error }
            if !preserveCoResident {
                modelSlot.residentModelIDs.removeAll()
                modelSlot.bundleState = .failed(reason: error.localizedDescription)
            }
            throw error
        }
        switch modelSlot.bundleState {
        case .failed, .quarantined: throw StoreActionRejection.invalidState
        default: break
        }
        modelSlot.selectedModel = profile
        if preserveCoResident {
            if previousModel.family != .omniDuplex && previousModel.id != profile.id {
                modelSlot.residentModelIDs.remove(previousModel.id)
            }
            modelSlot.residentModelIDs.insert(profile.id)
        }
        if previousModel.id != profile.id {
            conversation.recordModelSwitch(.init(fromModelID: previousModel.id, fromModelName: previousModel.displayName,
                                                 toModelID: profile.id, toModelName: profile.displayName),
                                           conversationID: conversationID)
        }
        modelSlot.capabilities.model = profile.capabilities
        modelSlot.capabilities.engine = runtime.capabilities
        if !profile.capabilities.contains(.liveVoice) && !preserveCoResident {
            telemetry.clearForNonLiveSwitch()
        }
        modelSlot.capabilityGapPrompt = nil
    }

    /// Non-destructively dispatches a turn-based subtask to a specialist model (`I12`).
    /// On 32 GiB+ co-resident runtimes (`runtime.supportsCoResidentSpecialists == true`), keeps a loaded
    /// Omni bundle resident without calling `unloadBundle()`, and attaches a default-visible `SpecialistDispatchStep`
    /// to the assistant reply (decoupled from `isDeveloperMode`).
    @discardableResult
    public func dispatchSpecialistTurn(
        specialist: ModelProfile,
        taskDescription: String,
        prompt: String? = nil,
        attachments: [TurnAttachment]? = nil,
        deepThinking: Bool? = nil,
        iconName: String? = nil
    ) async throws -> SpecialistDispatchStep {
        guard !reminders.isAppLocked, !live.isScreenLocked else {
            throw StoreActionRejection.appLocked
        }
        if !runtime.supportsCoResidentSpecialists {
            try checkModelOperation()
        } else {
            guard !live.liveClosing, !modelSlot.modelOperationInProgress else { throw StoreActionRejection.invalidState }
            switch modelSlot.bundleState {
            case .quarantined(_, true): throw StoreActionRejection.waitingForHelperReap
            case .loading, .unloading: throw StoreActionRejection.invalidState
            default: break
            }
        }
        guard !conversation.isGeneratingTurn, !conversation.isViewingOtherConversationDuringLive else {
            throw StoreActionRejection.invalidState
        }
        guard specialist.capabilities.contains(.turnBasedText),
              modelSlot.capabilities.engine.contains(.turnBasedText),
              modelSlot.capabilities.platformVerified.contains(.turnBasedText) else {
            throw StoreActionRejection.capabilityUnavailable(.turnBasedText)
        }

        let usedDraft = prompt == nil && attachments == nil
        let originalDraftText = conversation.draftText
        let resolvedPrompt = (prompt ?? conversation.draftText).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAttachments = attachments ?? conversation.draftAttachments
        guard !resolvedPrompt.isEmpty || !resolvedAttachments.isEmpty else {
            throw StoreActionRejection.invalidState
        }
        if !resolvedAttachments.isEmpty {
            guard specialist.capabilities.contains(.turnBasedVisionDocs),
                  modelSlot.capabilities.engine.contains(.turnBasedVisionDocs),
                  modelSlot.capabilities.platformVerified.contains(.turnBasedVisionDocs) else {
                throw StoreActionRejection.capabilityUnavailable(.turnBasedVisionDocs)
            }
        }
        try modelSlot.requireMemoryFit(for: specialist)

        var step = SpecialistDispatchStep.forProfile(specialist, taskDescription: taskDescription, readiness: .running)
        if let iconName { step.iconName = iconName }

        let assistant = TurnMessage(
            role: .assistant,
            modelID: specialist.id,
            modelShortName: specialist.shortName,
            text: "",
            isStreaming: true,
            dispatchSteps: [step]
        )
        let request = TurnMessageRequest(
            messageID: assistant.id,
            modelID: specialist.id,
            prompt: resolvedPrompt,
            attachments: resolvedAttachments,
            nCtx: modelSlot.params.nCtx,
            history: conversation.messages,
            deepThinking: deepThinking
        )
        conversation.appendTurnMessage(TurnMessage(
            role: .user,
            modelID: modelSlot.selectedModel.id,
            modelShortName: modelSlot.selectedModel.shortName,
            text: resolvedPrompt,
            attachments: resolvedAttachments
        ))
        conversation.appendTurnMessage(assistant)
        conversation.activeTurnID = assistant.id
        activeDispatchTasks[step.id] = (step.modelDisplayName, taskDescription)
        overlays.collapseForTopicShift(in: conversation.activeConversationID)
        scheduleDispatchTimeoutWatchdog(for: assistant.id)
        telemetry.lastTelemetrySource = .turn
        lastRuntimeError = nil
        if usedDraft {
            conversation.draftText = ""
            conversation.draftAttachments.removeAll()
        }
        modelSlot.capabilityGapPrompt = nil
        do {
            try await runtime.dispatchSpecialistTurn(request, specialist: specialist)
        } catch {
            cancelDispatchTimeoutWatchdog()
            activeDispatchTasks.removeValue(forKey: step.id)
            if conversation.activeTurnID == assistant.id, let index = conversation.activeTurnIndex(for: assistant.id) {
                conversation.activeTurnID = nil
                if case .turnMessage(let msg) = conversation.timeline[index],
                   msg.text.isEmpty, msg.thinkingText == nil,
                   usedDraft, conversation.draftText.isEmpty, conversation.draftAttachments.isEmpty {
                    conversation.removeTurnPair(endingAt: index)
                    conversation.draftText = originalDraftText
                    conversation.draftAttachments = resolvedAttachments
                } else {
                    conversation.mutateTurnMessage(at: index) { msg in
                        msg.isStreaming = false
                        self.settlePendingDispatchSteps(&msg, as: .fallback, detail: error.localizedDescription)
                    }
                }
            }
            throw error
        }
        return step
    }

    /// Updates or appends a specialist dispatch step on a message (`I12`, always visible independent of `isDeveloperMode`).
    public func recordSpecialistDispatch(_ step: SpecialistDispatchStep, forMessageID messageID: UUID) {
        conversation.upsertSpecialistDispatch(step, forMessageID: messageID)
    }

    /// Appends a companion action trace item on a message (`I11` / `I12`).
    public func recordActionTraceItem(_ item: ActionTraceItem, forMessageID messageID: UUID) {
        conversation.appendActionTraceItem(item, forMessageID: messageID)
    }

    /// Returns the default-visible lightweight dispatch trace for a message, intentionally decoupled from `isDeveloperMode`.
    public func visibleDispatchTrace(for message: TurnMessage) -> TurnActionTrace? {
        message.effectiveActionTrace
    }

    public func requestStartLiveOrPrompt() async throws {
        if !modelSlot.capabilities.model.contains(.liveVoice) {
            guard let prompt = modelSlot.makeCapabilityGap(.liveVoice, wantsLiveStart: true) else {
                throw StoreActionRejection.capabilityUnavailable(.liveVoice)
            }
            modelSlot.capabilityGapPrompt = prompt
            return
        }
        try await startLiveSession()
    }

    public func attachDraftItemOrPrompt(_ attachment: TurnAttachment) {
        if !conversation.draftAttachments.contains(where: { $0.id == attachment.id }) {
            conversation.draftAttachments.append(attachment)
        }
        if !modelSlot.capabilities.model.contains(.turnBasedVisionDocs) {
            modelSlot.capabilityGapPrompt = modelSlot.makeCapabilityGap(.turnBasedVisionDocs, attachment: attachment)
        }
    }

    public func confirmCapabilityGapSwitch() async throws {
        guard let prompt = modelSlot.capabilityGapPrompt else { return }
        try await switchModel(to: prompt.suggestedModel)
        if prompt.wantsLiveStart { try await startLiveSession() }
    }

    public func dismissCapabilityGapPrompt() { modelSlot.capabilityGapPrompt = nil }

    public func sendDraftMessage(deepThinking: Bool? = nil) async throws {
        guard !reminders.isAppLocked, !live.isScreenLocked else {
            throw StoreActionRejection.appLocked
        }
        try checkModelOperation()
        guard !conversation.isGeneratingTurn, !conversation.isViewingOtherConversationDuringLive else {
            throw StoreActionRejection.invalidState
        }
        guard modelSlot.capabilities.allows(.turnBasedText) else {
            throw StoreActionRejection.capabilityUnavailable(.turnBasedText)
        }
        let originalText = conversation.draftText
        let text = conversation.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = conversation.draftAttachments
        guard !text.isEmpty || !attachments.isEmpty else { return }
        if !attachments.isEmpty, !modelSlot.capabilities.allows(.turnBasedVisionDocs) {
            modelSlot.capabilityGapPrompt = modelSlot.makeCapabilityGap(.turnBasedVisionDocs, attachment: attachments.last)
            throw StoreActionRejection.capabilityUnavailable(.turnBasedVisionDocs)
        }
        try modelSlot.requireMemoryFit(for: modelSlot.selectedModel)

        let assistant = TurnMessage(role: .assistant, modelID: modelSlot.selectedModel.id,
                                    modelShortName: modelSlot.selectedModel.shortName, text: "", isStreaming: true)
        let request = TurnMessageRequest(messageID: assistant.id, modelID: modelSlot.selectedModel.id, prompt: text,
                                         attachments: attachments, nCtx: modelSlot.params.nCtx, history: conversation.messages,
                                         deepThinking: deepThinking)
        conversation.appendTurnMessage(TurnMessage(role: .user, modelID: modelSlot.selectedModel.id,
                                                   modelShortName: modelSlot.selectedModel.shortName,
                                                   text: text, attachments: attachments))
        conversation.appendTurnMessage(assistant)
        conversation.activeTurnID = assistant.id
        overlays.collapseForTopicShift(in: conversation.activeConversationID)
        telemetry.lastTelemetrySource = .turn
        lastRuntimeError = nil
        conversation.draftText = ""
        conversation.draftAttachments.removeAll()
        modelSlot.capabilityGapPrompt = nil
        do {
            try await runtime.sendTurnMessage(request)
        } catch {
            if conversation.activeTurnID == assistant.id, let index = conversation.activeTurnIndex(for: assistant.id) {
                conversation.activeTurnID = nil
                if case .turnMessage(let msg) = conversation.timeline[index],
                   msg.text.isEmpty, msg.thinkingText == nil, conversation.draftText.isEmpty, conversation.draftAttachments.isEmpty {
                    conversation.removeTurnPair(endingAt: index)
                    conversation.draftText = originalText
                    conversation.draftAttachments = attachments
                } else {
                    conversation.mutateTurnMessage(at: index) { msg in
                        msg.isStreaming = false
                        self.settlePendingDispatchSteps(&msg, as: .fallback, detail: error.localizedDescription)
                    }
                }
            }
            throw error
        }
    }

    /// Settles every still-pending dispatch step of `msg` (fault, failed send, cancel, timeout), so no row waits forever.
    private func settlePendingDispatchSteps(_ msg: inout TurnMessage, as terminal: SpecialistReadinessState, detail: String? = nil) {
        for index in msg.dispatchSteps.indices where msg.dispatchSteps[index].isPending {
            let meta = activeDispatchTasks.removeValue(forKey: msg.dispatchSteps[index].id)
            msg.dispatchSteps[index].settle(as: terminal, taskDescription: meta?.taskDescription ?? "", detail: detail)
        }
    }

    private func scheduleDispatchTimeoutWatchdog(for messageID: UUID) {
        cancelDispatchTimeoutWatchdog()
        guard specialistDispatchTimeoutSeconds > 0 else { return }
        let timeout = specialistDispatchTimeoutSeconds
        dispatchTimeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            guard let self, self.conversation.activeTurnID == messageID else { return }
            self.expireTimedOutDispatches(at: .now)
        }
    }

    private func cancelDispatchTimeoutWatchdog() {
        dispatchTimeoutTask?.cancel()
        dispatchTimeoutTask = nil
    }

    /// Transitions any still-pending specialist dispatch on the active turn into `.failed` once past timeout,
    /// guaranteeing no "正在准备 / 正在请…" placeholder waits indefinitely (`information-architecture.md` rule 3).
    @discardableResult
    public func expireTimedOutDispatches(at now: Date = .now) -> Bool {
        guard specialistDispatchTimeoutSeconds > 0,
              let id = conversation.activeTurnID,
              let index = conversation.activeTurnIndex(for: id),
              case .turnMessage(let existing) = conversation.timeline[index] else {
            return false
        }
        let hasExpiredStep = existing.dispatchSteps.contains { step in
            step.isPending && now.timeIntervalSince(step.startedAt) >= specialistDispatchTimeoutSeconds
        }
        guard hasExpiredStep else { return false }

        cancelDispatchTimeoutWatchdog()
        conversation.activeTurnID = nil
        let reason = CoreL10n.string("等待超时，已停止等待。可以重试，或换用其他模型。")
        conversation.mutateTurnMessage(at: index) { msg in
            msg.isStreaming = false
            self.settlePendingDispatchSteps(&msg, as: .failed, detail: reason)
        }
        lastRuntimeError = reason
        Task { await self.runtime.cancelTurnGeneration() }
        return true
    }

    public func cancelTurnGeneration() async {
        guard let id = conversation.activeTurnID, let index = conversation.activeTurnIndex(for: id) else { return }
        cancelDispatchTimeoutWatchdog()
        conversation.isCancellingTurn = true
        conversation.activeTurnID = nil
        conversation.mutateTurnMessage(at: index) { msg in
            msg.isStreaming = false
            msg.wasCancelled = true
            self.settlePendingDispatchSteps(&msg, as: .cancelled)
        }
        await runtime.cancelTurnGeneration()
        conversation.isCancellingTurn = false
    }

    public func dismissRuntimeError() {
        lastRuntimeError = nil
    }

    public func refreshAppFootprint() {
        telemetry.refreshAppFootprint()
    }

    public func updateListenProbScale(_ value: Double) async {
        modelSlot.params.listenProbScale = value
        if live.lifecycle == .active {
            try? await runtime.updateLiveParams(listenProbScale: value)
        }
    }

    public func applyPreset(_ next: RunPreset) { modelSlot.applyPreset(next) }
    public func updateContextLength(_ nCtx: Int) { modelSlot.updateContextLength(nCtx) }

    public func updateTuningParams(_ update: (inout DuplexTuningParams) -> Void) {
        var next = modelSlot.params
        update(&next)
        guard next != modelSlot.params else { return }
        let needsReload = next.nCtx != modelSlot.params.nCtx || next.nGpuLayers != modelSlot.params.nGpuLayers
        let listenChanged = abs(next.listenProbScale - modelSlot.params.listenProbScale) > 0.001
        modelSlot.params = next
        if needsReload, modelSlot.isModelLoaded {
            modelSlot.pendingReloadRequired = true
        }
        if listenChanged, live.lifecycle == .active {
            Task { try? await runtime.updateLiveParams(listenProbScale: next.listenProbScale) }
        }
    }

    public func resetTuningToPreset() {
        modelSlot.applyPreset(modelSlot.preset)
    }

    public func advanceElapsedSecond() {
        expireTimedOutOverlays(at: .now)
        if live.lifecycle == .active || live.lifecycle == .paused {
            live.elapsedSeconds += 1
        }
        guard live.lifecycle == .active, !live.liveClosing else {
            live.idleCountdownSeconds = nil
            live.clearConversationClock()
            return
        }
        live.advanceConversationClock()
        // Continuous ambient mode never triggers the 10-minute silence auto-pause.
        guard !live.shouldSuppressIdleSilencePause else {
            live.idleSilentSeconds = 0
            live.idleCountdownSeconds = nil
            return
        }
        live.idleSilentSeconds += 1
        guard let limit = live.idleTimeoutSeconds, limit > 0 else {
            live.idleCountdownSeconds = nil
            return
        }
        if live.idleSilentSeconds >= limit {
            live.idleCountdownSeconds = nil
            Task { await self.pauseForSystemReason(.idleTimeout) }
        } else {
            let remaining = limit - live.idleSilentSeconds
            live.idleCountdownSeconds = remaining <= 30 ? remaining : nil
        }
    }

    public func keepLiveSessionAlive() {
        live.keepLiveSessionAlive()
    }

    // MARK: - Live Input, Vision & Playback

    public func injectDuplexText(_ text: String) async throws {
        guard live.lifecycle == .active, !live.liveClosing else { throw StoreActionRejection.invalidState }
        guard modelSlot.capabilities.allows(.duplexTextInject) else {
            throw StoreActionRejection.capabilityUnavailable(.duplexTextInject)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreActionRejection.invalidState }
        try validateDirectText(trimmed)
        try await enqueueDirectUnit(.init(imageJPEG: nil, maxSliceNums: 1, userText: trimmed),
                                    label: CoreL10n.string("文字补充"), transcriptText: trimmed)
    }

    public func sendHDVisionFrame(_ jpeg: Data, maxSliceNums: Int = 4, note: String? = nil,
                                  snapshotAsset: MediaAssetRef? = nil) async throws {
        guard live.lifecycle == .active, !live.liveClosing else { throw StoreActionRejection.invalidState }
        guard modelSlot.capabilities.allows(.visionStillFrame) else {
            throw StoreActionRejection.capabilityUnavailable(.visionStillFrame)
        }
        guard !jpeg.isEmpty, jpeg.count <= 4 * 1024 * 1024, (1...9).contains(maxSliceNums) else {
            throw StoreActionRejection.invalidState
        }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = trimmed.flatMap { $0.isEmpty ? nil : $0 }
        if let cleanNote { try validateDirectText(cleanNote) }

        let needsVision = live.visionState?.visionLoaded != true || live.visionState?.effectiveTier == .audioOnly
        try await enqueueDirectUnit(.init(imageJPEG: jpeg, maxSliceNums: maxSliceNums, userText: cleanNote,
                                          requestingVisionTier: needsVision), label: CoreL10n.string("高清看图"),
                                    transcriptText: cleanNote ?? CoreL10n.string("已发送高清画面"), snapshotAsset: snapshotAsset)
    }

    private func validateDirectText(_ text: String) throws {
        guard text.utf8.count <= 8192, !text.utf8.contains(0) else { throw StoreActionRejection.invalidState }
    }

    private func enqueueDirectUnit(_ unit: LiveDuplexController.DirectUnit, label: String, transcriptText: String,
                                   snapshotAsset: MediaAssetRef? = nil) async throws {
        guard live.lifecycle == .active, !live.liveClosing, live.pendingDirectUnit == nil else {
            throw StoreActionRejection.invalidState
        }
        live.pendingDirectUnit = unit
        if unit.requestingVisionTier {
            do { try await setVisionTier(.full, stride: nil) } catch {
                if live.pendingDirectUnit?.id == unit.id {
                    live.pendingDirectUnit = nil
                    scheduleInputPush()
                }
                throw error
            }
            guard live.pendingDirectUnit?.id == unit.id else { throw StoreActionRejection.invalidState }
            live.pendingDirectUnit?.requestingVisionTier = false
        }
        appendLiveEntry(.userNote(label: label, text: transcriptText, hasSnapshot: unit.imageJPEG != nil,
                                  snapshotAsset: snapshotAsset))
        live.keepLiveSessionAlive()
        if let task = scheduleInputPush() { try await task.value }
    }

    public func setVisionChannel(_ channel: LiveVisionChannel) throws {
        if channel.isSendingFrames {
            let capability: RuntimeCapability = channel == .screen1fps ? .screenSharing : .visionStillFrame
            guard modelSlot.capabilities.allows(capability) else { throw StoreActionRejection.capabilityUnavailable(capability) }
        }
        if channel != live.visionChannel { live.pendingImageJPEG = nil }
        live.visionChannel = channel
    }

    public func updateVisionFrame(_ jpeg: Data, from channel: LiveVisionChannel) {
        guard live.lifecycle == .active, !live.liveClosing, channel == live.visionChannel, isSendingVisionFrames else { return }
        live.pendingImageJPEG = jpeg
    }

    private var isSendingVisionFrames: Bool {
        switch live.visionChannel {
        case .screen1fps: live.hardwareCapture.screenSending && modelSlot.capabilities.allows(.screenSharing)
        case .camera1fps: live.hardwareCapture.cameraSending && modelSlot.capabilities.allows(.visionStillFrame)
        case .off, .previewOnly: false
        }
    }

    public func setVisionEnabled(_ enabled: Bool) async throws {
        if enabled { try requireVisionCapability() }
        try await runtime.setVisionEnabled(enabled)
    }

    public func setVisionTier(_ tier: VisionTier, stride: Int? = nil) async throws {
        if tier != .audioOnly { try requireVisionCapability() }
        guard stride.map({ $0 > 0 }) ?? true else { throw StoreActionRejection.invalidState }
        try await runtime.setVisionTier(tier, stride: stride)
        if tier == .audioOnly, live.pendingDirectUnit?.imageJPEG != nil {
            live.pendingDirectUnit = nil
            scheduleInputPush()
        }
    }

    public func setVisionPolicy(_ policy: VisionPolicyConfig) async throws {
        try requireVisionCapability()
        guard policy.throttledStride > 0 else { throw StoreActionRejection.invalidState }
        try await runtime.setVisionPolicy(policy)
    }

    private func requireVisionCapability() throws {
        guard modelSlot.capabilities.allows(.visionStillFrame) || modelSlot.capabilities.allows(.screenSharing) else {
            throw StoreActionRejection.capabilityUnavailable(.visionStillFrame)
        }
    }

    private func syncElapsedTimer() {
        guard live.lifecycle == .active || live.lifecycle == .paused else {
            live.elapsedTimerTask?.cancel()
            live.elapsedTimerTask = nil
            return
        }
        guard live.elapsedTimerTask == nil else { return }
        live.elapsedTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                guard self.live.lifecycle == .active || self.live.lifecycle == .paused else { return }
                self.advanceElapsedSecond()
            }
        }
    }

    private func startLiveAudioCapture() throws {
        let temporary = conversation.liveSessionIsTemporary
        let ramOnly = live.liveSessionKind == .ambientListening
        let retention = ramOnly ? AudioRetentionPolicy.none : live.audioRetention
        try mediaHost.startAudioCapture(
            isTemporary: temporary,
            conversationID: (temporary || ramOnly) ? nil : conversation.liveConversationID,
            sessionID: (temporary || ramOnly) ? nil : activeLiveSessionUUID,
            ramOnly: ramOnly,
            audioRetention: retention
        )
        liveCaptureStarted = true
    }

    private func appendLiveEntry(_ kind: LiveTranscriptEntry.Kind) {
        guard let sessionID = activeLiveSessionUUID else { return }
        conversation.appendLiveEntry(.init(elapsedSeconds: live.elapsedSeconds, kind: kind,
                                           sessionID: sessionID, startSeconds: Double(live.elapsedSeconds)))
    }

    private func closeLivePipeline(summary: LiveSessionSummary? = nil) {
        live.lifecycle = .ended
        syncElapsedTimer()
        stopLiveHardwareAndBuffers()
        if let sessionID = activeLiveSessionUUID {
            let shouldFinalize = liveCaptureStarted && live.effectiveAudioWritesToDisk(isTemporary: conversation.liveSessionIsTemporary)
            let recording = shouldFinalize ? mediaHost.finalizeRecording() : nil
            conversation.recordLiveCompletion(sessionID: sessionID, recording: recording, summary: summary)
        }
        activeLiveSessionUUID = nil
        liveCaptureStarted = false
        live.liveSessionKind = .focusedCall
        live.forceListen = false
        live.pauseReason = nil
        live.liveSessionID = nil
        conversation.liveConversationID = nil
        conversation.liveSessionIsTemporary = false
        live.resetPipeline(epoch: live.currentEpoch)
    }

    private var readyDirectUnit: LiveDuplexController.DirectUnit? {
        guard let unit = live.pendingDirectUnit, !unit.requestingVisionTier else { return nil }
        if unit.imageJPEG != nil {
            guard let visionState = live.visionState, !visionState.pending else { return nil }
            let wakesOnImage = visionState.reason == .idleUnload
                && visionState.requestedTier.map { $0 != .audioOnly } == true
            guard visionState.visionLoaded && visionState.effectiveTier != .audioOnly || wakesOnImage else { return nil }
        }
        return unit
    }

    private var readyCapturedAudio: Data? {
        guard live.micOn, live.hardwareCapture.micCapturing else { return nil }
        guard live.pendingDirectUnit == nil || live.currentPressure == .serious || live.visionState?.pressure == .serious else {
            return nil
        }
        return live.pendingAudioUnit
    }

    @discardableResult
    private func scheduleInputPush() -> Task<Void, any Error>? {
        guard live.inputTask == nil, live.lifecycle == .active, !live.liveClosing, !live.playbackControlInProgress,
              live.hasInputCredit, readyDirectUnit != nil || readyCapturedAudio != nil else { return nil }
        let task = Task { [weak self] in
            guard let self else { return }
            try await self.pushNextInput()
        }
        live.inputTask = task
        return task
    }

    private func pushNextInput() async throws {
        defer { live.inputTask = nil }
        while live.lifecycle == .active, !live.liveClosing, !live.playbackControlInProgress, let seq = live.nextCreditSeq {
            let direct = readyDirectUnit
            let pcm = direct == nil ? readyCapturedAudio : nil
            guard direct != nil || pcm != nil else { return }
            live.nextCreditSeq = nil
            live.lastConsumedCredit = seq
            do {
                if let direct {
                    live.pendingDirectUnit = nil
                    try await runtime.pushMediaUnit(pcm16k: nil, imageJPEG: direct.imageJPEG, maxSliceNums: direct.maxSliceNums,
                                                    userText: direct.userText, forceListen: live.forceListen)
                } else if let pcm {
                    let image = isSendingVisionFrames ? live.pendingImageJPEG : nil
                    live.pendingAudioUnit = nil
                    live.pendingImageJPEG = nil
                    try await runtime.pushAudioUnit(pcm, imageJPEG: image, forceListen: live.forceListen)
                }
            } catch {
                lastRuntimeError = error.localizedDescription
                throw error
            }
        }
    }

    private func observePlayedFrames(_ position: LiveDuplexController.PlaybackPosition) {
        guard live.lifecycle == .active, position.epoch == live.currentEpoch, position.playedFrames > 0 else { return }
        if let latest = live.latestPlayedPosition, !live.isLater(position, than: latest) { return }
        live.latestPlayedPosition = position
        if let last = live.pendingPlaybackAcks.last, last.unitSeq == position.unitSeq {
            live.pendingPlaybackAcks[live.pendingPlaybackAcks.count - 1] = position
        } else {
            live.pendingPlaybackAcks.append(position)
        }
        schedulePlaybackAcks()
    }

    private func schedulePlaybackAcks() {
        guard live.playbackAckTask == nil, !live.playbackControlInProgress, !live.liveClosing,
              !live.pendingPlaybackAcks.isEmpty else { return }
        live.playbackAckTask = Task { [weak self] in
            guard let self else { return }
            defer { self.live.playbackAckTask = nil }
            do { try await self.drainPlaybackAcks() } catch { self.lastRuntimeError = error.localizedDescription }
        }
    }

    private func drainPlaybackAcks() async throws {
        let session = live.liveSessionID
        while let position = live.pendingPlaybackAcks.first, session == live.liveSessionID {
            live.pendingPlaybackAcks.removeFirst()
            do {
                try await runtime.ackPlayback(unitSeq: position.unitSeq, epoch: position.epoch, playedFrames: position.playedFrames)
                if session == live.liveSessionID { live.recordPlaybackAck(position) }
            } catch {
                if session == live.liveSessionID, position.epoch == live.currentEpoch,
                   live.pendingPlaybackAcks.first?.unitSeq != position.unitSeq {
                    live.pendingPlaybackAcks.insert(position, at: 0)
                }
                throw error
            }
        }
    }

    private func stopPlaybackAndFlushAcks() async throws {
        mediaHost.flushPlaybackImmediately()
        await live.playbackAckTask?.value
        try await drainPlaybackAcks()
    }

    private func finishPlaybackControl() {
        live.playbackControlInProgress = false
        scheduleInputPush()
        schedulePlaybackAcks()
    }

    private func acceptMetricsUnit(_ seq: UInt64?) -> Bool {
        let prev = telemetry.currentMetricsUnit
        guard telemetry.acceptMetricsUnit(seq) else { return false }
        if let seq, seq != prev { live.currentVisionFrame = nil }
        return true
    }

    // MARK: - Callback Wiring

    private func wireCallbacks() {
        conversation.onDidDeleteConversationInternal = { [weak self] deletedID in
            // I9: deleting a linked topic chat cancels pending reminders and discards overlays for that topic.
            self?.reminders.cancelPendingRemindersSchedulingSystemCleanup(forConversationID: deletedID)
            self?.overlays.clearConversation(deletedID)
        }

        mediaHost.onCaptureTruthChanged = { [weak self] truth in
            guard let self else { return }
            if self.live.hardwareCapture != truth { self.live.hardwareCapture = truth }
            if !truth.micCapturing { self.live.pendingAudioUnit = nil }
            if !self.isSendingVisionFrames { self.live.pendingImageJPEG = nil }
        }

        mediaHost.onDeskPresenceObservation = { [weak self] observation in
            self?.applyDeskPresenceObservation(observation)
        }

        mediaHost.onRouteTransition = { [weak self] transition in
            guard let self else { return }
            let dest: AudioOutputRoute = switch transition {
            case .privateToPublic(_, let d), .publicToPrivate(_, let d), .unchanged(let d): d
            }
            if self.live.outputRoute != dest { self.live.outputRoute = dest }
            if case .privateToPublic = transition {
                if self.live.presenceMode == .continuousAmbient {
                    self.live.stepDownReason = .headphoneUnplugged
                    self.live.requiresManualPresenceResume = true
                    self.live.pendingAmbientReturnPrompt = nil
                    if !self.live.isLiveNonEnded { self.mediaHost.stopAudioCapture() }
                }
                if self.beginSystemPause(.headphoneUnplugged) {
                    Task { await self.suspendAfterPausing() }
                }
            }
        }

        mediaHost.onWaveSample = { [weak self] sample in
            guard let self else { return }
            self.telemetry.appendWaveSample(sample)
            self.live.updateTurnStateFromWaveSample(sample)
        }

        runtime.onEvent = { [weak self] event in
            self?.handleRuntimeEvent(event)
        }

        mediaHost.onCapturedAudioUnit = { [weak self] data in
            guard let self, self.live.lifecycle == .active, !self.live.liveClosing, self.live.micOn,
                  self.live.hardwareCapture.micCapturing, data.count == 32_000 else { return }
            self.live.pendingAudioUnit = data
            self.scheduleInputPush()
        }

        mediaHost.onPlayedFramesAdvanced = { [weak self] seq, epoch, frames in
            self?.observePlayedFrames((seq, epoch, frames))
        }
    }

    private func handleRuntimeEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading, .bundleReady, .bundleUnloaded, .visionState, .voiceState, .commandRejected, .processReaped, .faulted:
            handleBundleOrDeviceEvent(event)
        case .sessionReady, .suspended, .resumed, .closed, .interrupted:
            handleSessionLifecycleEvent(event)
        case .inputCredit, .decision, .unitMetrics, .audioPCM24k, .playbackAcked:
            handleLiveUnitEvent(event)
        case .turnTextDelta, .turnCompleted, .specialistDispatchUpdated, .actionTraceAppended:
            handleTurnEvent(event)
        }
    }

    private func handleBundleOrDeviceEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading(let stage, let progress):
            modelSlot.bundleState = .loading(stage: stage, progress: progress)

        case .bundleReady(let name, let bytes):
            modelSlot.bundleState = .loaded(modelName: name, helperFootprintBytes: bytes)
            let loadedID = modelSlot.loadingProfileID ?? modelSlot.selectedModel.id
            if runtime.supportsCoResidentSpecialists {
                modelSlot.residentModelIDs.insert(loadedID)
            } else {
                modelSlot.residentModelIDs = [loadedID]
            }
            modelSlot.capabilities.engine = runtime.capabilities
            telemetry.latestKv = nil
            telemetry.updateFootprint(bytes, isLiveNonEnded: live.isLiveNonEnded)

        case .bundleUnloaded(let bytes):
            modelSlot.bundleState = .unloaded
            telemetry.latestKv = nil
            modelSlot.residentModelIDs.removeAll()
            live.visionState = nil
            modelSlot.voiceState = nil
            modelSlot.capabilities.engine = runtime.capabilities
            telemetry.updateFootprint(bytes, isLiveNonEnded: live.isLiveNonEnded)

        case .visionState(let state, let bytes):
            if !state.visionLoaded || state.effectiveTier == .audioOnly { live.currentVisionFrame = nil }
            if live.visionState != state { live.visionState = state }
            if let unit = live.pendingDirectUnit, unit.imageJPEG != nil, !unit.requestingVisionTier, !state.pending {
                let wakesOnImage = state.reason == .idleUnload && state.requestedTier.map { $0 != .audioOnly } == true
                if (!state.visionLoaded || state.effectiveTier == .audioOnly) && !wakesOnImage {
                    live.pendingDirectUnit = nil
                    lastRuntimeError = CoreL10n.string("视觉模块未能就绪，当前仅保留语音对话。")
                }
            }
            telemetry.updateFootprint(bytes, isLiveNonEnded: live.isLiveNonEnded)
            scheduleInputPush()

        case .voiceState(let state, let bytes):
            guard case .loaded = modelSlot.bundleState else { return }
            if modelSlot.voiceState != state { modelSlot.voiceState = state }
            telemetry.updateFootprint(bytes, isLiveNonEnded: live.isLiveNonEnded)

        case .commandRejected(let op, let reason):
            lastRuntimeError = RuntimeCopy.faultReason(reason, technical: isDeveloperMode)
            switch op {
            case "load_bundle":
                if case .loading = modelSlot.bundleState { modelSlot.bundleState = .failed(reason: reason) }
            case "unload_bundle":
                if case .unloading = modelSlot.bundleState {
                    modelSlot.bundleState = modelSlot.previousLoadedBundleState ?? .unloaded
                }
            case "create_session":
                if live.lifecycle == .connecting { closeLivePipeline() }
            case "set_vision_tier", "set_vision":
                if live.pendingDirectUnit?.imageJPEG != nil {
                    live.pendingDirectUnit = nil
                    scheduleInputPush()
                }
            default:
                break
            }

        case .faulted(let quarantined, let reason):
            lastRuntimeError = reason
            cancelDispatchTimeoutWatchdog()
            if live.isLiveNonEnded { closeLivePipeline() }
            if let id = conversation.activeTurnID, let index = conversation.activeTurnIndex(for: id) {
                conversation.mutateTurnMessage(at: index) { msg in
                    msg.isStreaming = false
                    self.settlePendingDispatchSteps(&msg, as: .fallback, detail: RuntimeCopy.faultReason(reason, technical: false))
                }
            }
            conversation.activeTurnID = nil
            modelSlot.residentModelIDs.removeAll()
            live.visionState = nil
            modelSlot.voiceState = nil
            modelSlot.capabilities.engine = runtime.capabilities
            telemetry.updateFootprint(nil, isLiveNonEnded: false)
            if quarantined {
                modelSlot.bundleState = .quarantined(reason: reason, waitingForReap: true)
                live.setTurnState(.restarting)
            } else {
                modelSlot.bundleState = .failed(reason: reason)
            }

        case .processReaped:
            modelSlot.voiceState = nil
            modelSlot.capabilities.engine = runtime.capabilities
            if case .quarantined(let reason, _) = modelSlot.bundleState {
                modelSlot.bundleState = .failed(reason: reason)
            }

        default:
            break
        }
    }

    private func handleSessionLifecycleEvent(_ event: RuntimeEvent) {
        switch event {
        case .sessionReady(let id, let kv, let bytes, let epoch):
            guard live.lifecycle == .connecting, live.liveSessionID == id, !live.liveClosing else { return }
            if epoch != live.currentEpoch { live.resetPipeline(epoch: epoch) }
            telemetry.latestKv = kv
            live.lifecycle = .active
            telemetry.updateFootprint(bytes, isLiveNonEnded: true)
            live.setTurnState(.listening)
            syncElapsedTimer()
            if live.currentPressure == .critical {
                if beginSystemPause(.thermalCritical) { Task { await self.suspendAfterPausing() } }
                return
            }
            do {
                try startLiveAudioCapture()
                mediaHost.setMicMuted(!live.micOn)
            } catch {
                lastRuntimeError = error.localizedDescription
                if beginSystemPause(.appInterrupted) { Task { await self.suspendAfterPausing() } }
            }

        case .interrupted(let epoch):
            guard live.isLiveNonEnded, !live.liveClosing, epoch > live.currentEpoch else { return }
            mediaHost.flushPlaybackImmediately()
            // Interrupting mid-conversation keeps the ambient conversation-active window open.
            live.resetPipeline(epoch: epoch, clearConversationWindow: false)
            if live.lifecycle == .active { live.setTurnState(live.forceListen ? .forceListen : .listening) }

        case .suspended(let kv, let epoch):
            guard live.lifecycle == .active || live.lifecycle == .paused, !live.liveClosing,
                  (epoch ?? live.currentEpoch) >= live.currentEpoch else { return }
            if let epoch, epoch > live.currentEpoch { live.resetPipeline(epoch: epoch) }
            if let kv { telemetry.latestKv = kv }
            if live.lifecycle == .active {
                if beginSystemPause(.appInterrupted) { live.isSuspending = false }
            }

        case .resumed(let kv, let bytes, let epoch):
            guard live.lifecycle == .paused, live.isResuming, !live.liveClosing,
                  (epoch ?? live.currentEpoch) >= live.currentEpoch else { return }
            if let epoch, epoch > live.currentEpoch { live.resetPipeline(epoch: epoch) }
            if let kv { telemetry.latestKv = kv }
            telemetry.updateFootprint(bytes, isLiveNonEnded: true)

        case .closed(let id, let summary, let bytes):
            guard live.isLiveNonEnded, live.liveSessionID == id else { return }
            telemetry.recordLiveClosed(summary: summary, selectedModel: modelSlot.selectedModel, helperBytes: bytes)
            closeLivePipeline(summary: summary)

        default:
            break
        }
    }

    private func handleLiveUnitEvent(_ event: RuntimeEvent) {
        switch event {
        case .inputCredit(let seq, _, let epoch):
            guard live.isLiveNonEnded, !live.liveClosing, (epoch ?? live.currentEpoch) == live.currentEpoch,
                  live.lastConsumedCredit.map({ seq > $0 }) ?? true,
                  live.nextCreditSeq.map({ seq > $0 }) ?? true else { return }
            live.nextCreditSeq = seq
            scheduleInputPush()

        case .decision(let kind, let text, let kv, let metrics, let seq, let epoch):
            guard live.lifecycle == .active, !live.liveClosing, (epoch ?? live.currentEpoch) == live.currentEpoch else { return }
            if let kv { telemetry.latestKv = kv }
            if acceptMetricsUnit(seq), let metrics {
                telemetry.latestMetrics = metrics
                live.currentVisionFrame = metrics.visionFrame
                if kind == .listen {
                    telemetry.updateFootprint(telemetry.footprint.helperBytes, isLiveNonEnded: true)
                }
            }
            switch kind {
            case .listen:
                if live.forceListen {
                    live.setTurnState(.forceListen)
                } else if live.deskPresence.isAway {
                    live.setTurnState(.away)
                } else if live.turnState != .thinking {
                    // The engine reports listen every unit; 正在想… holds until it speaks or the timeout lapses.
                    live.setTurnState(.listening)
                }
            case .speak, .listenWithTail:
                live.setTurnState(.responding)
                live.refreshConversationWindow()
                telemetry.lastTelemetrySource = .live
                live.keepLiveSessionAlive()
                if !text.isEmpty { appendLiveEntry(.model(text: text, interrupted: false)) }
            }

        case .unitMetrics(let metrics, let bytes, let seq, let epoch):
            guard live.lifecycle == .active, !live.liveClosing, (epoch ?? live.currentEpoch) == live.currentEpoch,
                  acceptMetricsUnit(seq) else { return }
            telemetry.latestMetrics = metrics
            telemetry.lastTelemetrySource = .live
            live.currentVisionFrame = metrics.visionFrame
            if let rtf = metrics.rtf { telemetry.liveLastRTF = rtf }
            telemetry.updateFootprint(bytes, isLiveNonEnded: true)
            telemetry.recordTelemetry(rtf: metrics.rtf, msUnitWall: metrics.msUnitWall, memoryBytes: bytes, pressure: live.currentPressure)

        case .audioPCM24k(let seq, let epoch, let data, _):
            if live.lifecycle == .active, !live.liveClosing, !live.playbackControlInProgress,
               epoch == live.currentEpoch, !data.isEmpty {
                mediaHost.enqueueModelPlayback(data, unitSeq: seq, epoch: epoch)
            }

        case .playbackAcked(let seq, let epoch, let frames):
            live.recordPlaybackAck((seq, epoch, frames))

        default:
            break
        }
    }

    private func handleTurnEvent(_ event: RuntimeEvent) {
        switch event {
        case .turnTextDelta(let id, let delta, let isThinking):
            guard let index = conversation.activeTurnIndex(for: id) else { return }
            conversation.mutateTurnMessage(at: index) { msg in
                if isThinking { msg.thinkingText = (msg.thinkingText ?? "") + delta }
                else { msg.text += delta }
            }

        case .turnCompleted(let id, let metrics, let bytes):
            guard let index = conversation.activeTurnIndex(for: id) else { return }
            var completedSteps: [SpecialistDispatchStep] = []
            conversation.mutateTurnMessage(at: index) { msg in
                msg.metrics = metrics
                msg.isStreaming = false
                let measuredDuration: Double? = {
                    let parts = [metrics.prefillMs, metrics.visionEncodeMs, metrics.decodeMs].compactMap { $0 }
                    return parts.isEmpty ? nil : parts.reduce(0, +)
                }()
                for stepIdx in msg.dispatchSteps.indices
                    where msg.dispatchSteps[stepIdx].readiness == .preparing || msg.dispatchSteps[stepIdx].readiness == .running {
                    let stepID = msg.dispatchSteps[stepIdx].id
                    let meta = activeDispatchTasks.removeValue(forKey: stepID)
                    msg.dispatchSteps[stepIdx].readiness = .completed
                    if let meta {
                        msg.dispatchSteps[stepIdx].actionSummary = SpecialistDispatchStep.makeSummary(
                            modelDisplayName: meta.modelDisplayName,
                            taskDescription: meta.taskDescription,
                            readiness: .completed
                        )
                    }
                    if msg.dispatchSteps[stepIdx].durationMs == nil {
                        msg.dispatchSteps[stepIdx].durationMs = measuredDuration
                    }
                    msg.dispatchSteps[stepIdx].completedAt = .now
                    completedSteps.append(msg.dispatchSteps[stepIdx])
                }
            }
            let servedProfile: ModelProfile = {
                if case .turnMessage(let msg) = conversation.timeline[index],
                   let matched = modelSlot.availableModels.first(where: { $0.id == msg.modelID }) {
                    return matched
                }
                return modelSlot.selectedModel
            }()
            conversation.activeTurnID = nil
            cancelDispatchTimeoutWatchdog()
            telemetry.recordTurnCompletion(metrics: metrics, selectedModel: servedProfile,
                                           helperBytes: bytes, pressure: live.currentPressure)
            for step in completedSteps {
                conversation.upsertSpecialistDispatch(step, forMessageID: id)
            }
            conversation.recordTurnCompletion(id: id)

        case .specialistDispatchUpdated(let id, let step):
            if !step.isPending {
                activeDispatchTasks.removeValue(forKey: step.id)
            } else if conversation.activeTurnID == id, dispatchTimeoutTask == nil {
                scheduleDispatchTimeoutWatchdog(for: id)
            }
            conversation.upsertSpecialistDispatch(step, forMessageID: id)

        case .actionTraceAppended(let id, let item):
            conversation.appendActionTraceItem(item, forMessageID: id)

        default:
            break
        }
    }
}
