import Foundation
import Observation

public enum StoreActionRejection: LocalizedError, Sendable, Equatable {
    case liveSessionBlocksGlobalSwitch // L4
    case waitingForHelperReap          // Quarantined recovery gate
    case manualResumeRequired          // L2
    case capabilityUnavailable(RuntimeCapability)
    case insufficientMemory(MemoryFitLevel)
    case invalidState

    public var errorDescription: String? {
        switch self {
        case .liveSessionBlocksGlobalSwitch:
            "正在实时通话中，请先结束后再切换设置或模型。"
        case .waitingForHelperReap:
            "后台服务正在重置，请稍候再试。"
        case .manualResumeRequired:
            "实时通话已暂停，请由你手动点击继续。"
        case .capabilityUnavailable(let capability):
            switch capability {
            case .liveVoice: "当前模型不支持实时语音通话。"
            case .visionStillFrame, .screenSharing, .turnBasedVisionDocs: "当前模型不支持看图或屏幕识别。"
            case .voiceCloning: "当前模型不支持更换音色。"
            case .duplexTextInject: "当前会话暂不支持插入文字。"
            case .turnBasedText: "当前模型不支持文字对话。"
            default: "当前模型暂不支持这项功能。"
            }
        case .insufficientMemory(let level):
            level == .contextTooLong ? "对话记忆范围过长，请调小后再试。" : "当前设备可用内存不足，无法加载该模型。"
        case .invalidState:
            "当前状态暂时无法执行这项操作，请稍后重试。"
        }
    }
}

/// Core macOS full-duplex session & invariant store (UI-free, engine-agnostic).
/// Coordinates `ModelSlotController`, `LiveDuplexController`, `ConversationTimelineStore`, and `TelemetryStore`.
@MainActor
@Observable
public final class DuplexSessionStore {
    @ObservationIgnored public let runtime: any AssistantRuntime
    @ObservationIgnored public let mediaHost: any MediaHost

    public let modelSlot: ModelSlotController
    public let live: LiveDuplexController
    public let conversation: ConversationTimelineStore
    public let telemetry: TelemetryStore

    public var showsTechInfo: Bool = true
    public var hardwareProfile = DeviceHardwareProfile()
    public private(set) var lastRuntimeError: String?
    public private(set) var activeLiveSessionUUID: UUID?
    @ObservationIgnored public var onWillStartLiveSession: (@MainActor () -> Void)?
    @ObservationIgnored private var liveCaptureStarted = false
    @ObservationIgnored private(set) var deletionTask: Task<Void, Never>?

    public init(
        runtime: any AssistantRuntime,
        mediaHost: any MediaHost,
        modelCapabilities: Set<RuntimeCapability>? = nil,
        platformVerified: Set<RuntimeCapability>? = nil,
        selectedModel: ModelProfile? = nil,
        simulatedMemoryCapGiB: Int? = nil,
        conversationsDirectory: URL? = nil
    ) {
        self.runtime = runtime
        self.mediaHost = mediaHost
        let simulation = runtime as? SimulationRuntime
        let profile = selectedModel ?? simulation?.selectedModel ?? ModelCatalog.omni45
        let effectiveSimCap = simulatedMemoryCapGiB ?? simulation?.simulatedMemoryCapGiB
        if let simulatedMemoryCapGiB { simulation?.simulatedMemoryCapGiB = simulatedMemoryCapGiB }
        let capIntersection = CapabilityIntersection(
            model: modelCapabilities ?? profile.capabilities,
            engine: runtime.capabilities,
            platformVerified: platformVerified ?? simulation?.capabilities ?? [.liveVoice, .localDirectoryImport]
        )
        self.modelSlot = ModelSlotController(
            selectedModel: profile,
            capabilities: capIntersection,
            simulatedMemoryCapGiB: effectiveSimCap
        ) { [weak runtime] cap in
            (runtime as? SimulationRuntime)?.simulatedMemoryCapGiB = cap
        }
        self.live = LiveDuplexController(
            hardwareCapture: mediaHost.captureTruth,
            outputRoute: mediaHost.currentOutputRoute
        )
        self.conversation = ConversationTimelineStore(persistenceDirectory: conversationsDirectory)
        self.telemetry = TelemetryStore()
        wireCallbacks()
    }

    // MARK: - Facade State Projections

    public var place: RunPlace { modelSlot.place }
    public var remoteURL: String { get { modelSlot.remoteURL } set { modelSlot.remoteURL = newValue } }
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
    public var simulatedMemoryCapGiB: Int? { get { modelSlot.simulatedMemoryCapGiB } set { modelSlot.simulatedMemoryCapGiB = newValue } }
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

    public var conversations: [ConversationSummary] { conversation.conversations }
    public var activeConversationID: UUID { conversation.activeConversationID }
    public var liveConversationID: UUID? { conversation.liveConversationID }
    public var liveSessionIsTemporary: Bool { conversation.liveSessionIsTemporary }
    public var searchQuery: String {
        get { conversation.searchQuery }
        set { conversation.searchQuery = newValue }
    }
    public var filteredConversations: [ConversationSummary] { conversation.filteredConversations }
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
    public var pauseReason: LivePauseReason? { live.pauseReason }
    public var currentPressure: PressureLevel { live.currentPressure }
    public var visionState: VisionRuntimeState? { live.visionState }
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

    public func createNewConversation(isTemporary: Bool = false) throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        if isTemporary && live.isLiveNonEnded { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        conversation.createNewConversation(isTemporary: isTemporary)
        modelSlot.capabilityGapPrompt = nil
    }

    /// Toggles temporary conversation mode: enters a fresh temporary chat, or cancels/exits it back to ordinary mode.
    public func toggleTemporaryConversation() throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        guard !live.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        if conversation.isTemporary {
            conversation.exitTemporaryConversation()
        } else {
            conversation.createNewConversation(isTemporary: true)
        }
        modelSlot.capabilityGapPrompt = nil
    }

    public func clearAllConversations(makeTemporary: Bool = false) throws {
        guard !live.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        try conversation.clearAllConversations(makeTemporary: makeTemporary) { [mediaHost] rec in
            mediaHost.reclaimRecording(rec)
        }
        deletionTask?.cancel()
        deletionTask = nil
        modelSlot.capabilityGapPrompt = nil
    }

    public func restoreSavedTuning(preset: RunPreset, params: DuplexTuningParams) {
        modelSlot.restoreSavedTuning(preset: preset, params: params)
    }

    public func selectConversation(_ id: UUID) throws {
        guard !conversation.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        conversation.selectConversation(id)
        modelSlot.capabilityGapPrompt = nil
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
        let deadline = ContinuousClock.now + .seconds(7)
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

    public func setPlace(_ next: RunPlace) throws {
        guard !live.isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !conversation.isGeneratingTurn, !modelSlot.modelOperationInProgress else { throw StoreActionRejection.invalidState }
        modelSlot.place = next
    }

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

    public func startLiveSession(systemPrompt: String = "") async throws {
        guard modelSlot.capabilities.allows(.liveVoice) else { throw StoreActionRejection.capabilityUnavailable(.liveVoice) }
        guard case .loaded = modelSlot.bundleState, !live.isLiveNonEnded, !live.liveClosing, !live.isSuspending,
              !live.isResuming, !live.playbackControlInProgress, !modelSlot.modelOperationInProgress,
              !conversation.isGeneratingTurn, live.currentPressure != .critical else {
            throw StoreActionRejection.invalidState
        }

        onWillStartLiveSession?()
        lastRuntimeError = nil
        live.lifecycle = .connecting
        live.setTurnState(.preparing)
        live.pauseReason = nil
        live.forceListen = false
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
        if muted && (live.turnState == .userSpeaking || live.turnState == .overlap) { live.setTurnState(.listening) }
    }

    public func pauseForSystemReason(_ reason: LivePauseReason) async {
        guard beginSystemPause(reason) else { return }
        await suspendAfterPausing()
    }

    public func applySystemPressure(_ level: PressureLevel) async {
        live.currentPressure = level
        let mustSuspend = level == .critical && beginSystemPause(.thermalCritical)
        do { try await runtime.setPressure(level) } catch { lastRuntimeError = error.localizedDescription }
        if mustSuspend { await suspendAfterPausing() }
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
            if liveCaptureStarted && !conversation.liveSessionIsTemporary { try mediaHost.resumeAudioCapture() }
            else { try startLiveAudioCapture() }
        } catch {
            mediaHost.pauseAudioCapture()
            do { try await runtime.suspend() } catch { lastRuntimeError = error.localizedDescription }
            throw error
        }
        mediaHost.setMicMuted(!live.micOn)
        live.pauseReason = nil
        live.pauseStartedElapsed = nil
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
        lastRuntimeError = nil
        defer {
            modelSlot.loadingProfileID = nil
            modelSlot.modelOperationInProgress = false
        }
        await cancelTurnGeneration()
        if modelSlot.isModelLoaded {
            try await runtime.unloadBundle()
        }
        modelSlot.residentModelIDs.removeAll()
        modelSlot.bundleState = .unloaded
        live.visionState = nil
        modelSlot.voiceState = nil
        telemetry.footprint.helperBytes = nil
        do {
            try await runtime.selectModelProfile(profile)
        } catch {
            if case .quarantined = modelSlot.bundleState { throw error }
            modelSlot.residentModelIDs.removeAll()
            modelSlot.bundleState = .failed(reason: error.localizedDescription)
            throw error
        }
        switch modelSlot.bundleState {
        case .failed, .quarantined: throw StoreActionRejection.invalidState
        default: break
        }
        modelSlot.selectedModel = profile
        if previousModel.id != profile.id {
            conversation.recordModelSwitch(.init(fromModelID: previousModel.id, fromModelName: previousModel.displayName,
                                                 toModelID: profile.id, toModelName: profile.displayName),
                                           conversationID: conversationID)
        }
        modelSlot.capabilities.model = profile.capabilities
        modelSlot.capabilities.engine = runtime.capabilities
        if !profile.capabilities.contains(.liveVoice) {
            telemetry.clearForNonLiveSwitch()
        }
        modelSlot.capabilityGapPrompt = nil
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
                    conversation.mutateTurnMessage(at: index) { $0.isStreaming = false }
                }
            }
            throw error
        }
    }

    public func cancelTurnGeneration() async {
        guard let id = conversation.activeTurnID, let index = conversation.activeTurnIndex(for: id) else { return }
        conversation.isCancellingTurn = true
        conversation.activeTurnID = nil
        conversation.mutateTurnMessage(at: index) {
            $0.isStreaming = false
            $0.wasCancelled = true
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
        if live.lifecycle == .active || live.lifecycle == .paused {
            live.elapsedSeconds += 1
        }
        guard live.lifecycle == .active, !live.liveClosing else {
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
                                    label: "文字补充", transcriptText: trimmed)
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
                                          requestingVisionTier: needsVision), label: "高清看图",
                                    transcriptText: cleanNote ?? "已发送高清画面", snapshotAsset: snapshotAsset)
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
        try mediaHost.startAudioCapture(isTemporary: temporary, conversationID: temporary ? nil : conversation.liveConversationID,
                                        sessionID: activeLiveSessionUUID)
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
            let recording = liveCaptureStarted && !conversation.liveSessionIsTemporary ? mediaHost.finalizeRecording() : nil
            conversation.recordLiveCompletion(sessionID: sessionID, recording: recording, summary: summary)
        }
        activeLiveSessionUUID = nil
        liveCaptureStarted = false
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
        mediaHost.onCaptureTruthChanged = { [weak self] truth in
            guard let self else { return }
            if self.live.hardwareCapture != truth { self.live.hardwareCapture = truth }
            if !truth.micCapturing { self.live.pendingAudioUnit = nil }
            if !self.isSendingVisionFrames { self.live.pendingImageJPEG = nil }
        }

        mediaHost.onRouteTransition = { [weak self] transition in
            guard let self else { return }
            let dest: AudioOutputRoute = switch transition {
            case .privateToPublic(_, let d), .publicToPrivate(_, let d), .unchanged(let d): d
            }
            if self.live.outputRoute != dest { self.live.outputRoute = dest }
            if case .privateToPublic = transition {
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

    func seedSimulationHistory(from simulation: SimulationRuntime, points: [TelemetryPoint], records: [ModelBenchmarkRecord]) {
        guard runtime === simulation else { return }
        telemetry.seedSimulationHistory(points: points, records: records)
    }

    private func handleRuntimeEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading, .bundleReady, .bundleUnloaded, .visionState, .voiceState, .commandRejected, .processReaped, .faulted:
            handleBundleOrDeviceEvent(event)
        case .sessionReady, .suspended, .resumed, .closed, .interrupted:
            handleSessionLifecycleEvent(event)
        case .inputCredit, .decision, .unitMetrics, .audioPCM24k, .playbackAcked:
            handleLiveUnitEvent(event)
        case .turnTextDelta, .turnCompleted:
            handleTurnEvent(event)
        }
    }

    private func handleBundleOrDeviceEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading(let stage, let progress):
            modelSlot.bundleState = .loading(stage: stage, progress: progress)

        case .bundleReady(let name, let bytes):
            modelSlot.bundleState = .loaded(modelName: name, helperFootprintBytes: bytes)
            modelSlot.residentModelIDs = [modelSlot.loadingProfileID ?? modelSlot.selectedModel.id]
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
                    lastRuntimeError = "视觉模块未能就绪，当前仅保留语音对话。"
                }
            }
            telemetry.updateFootprint(bytes, isLiveNonEnded: live.isLiveNonEnded)
            scheduleInputPush()

        case .voiceState(let state, let bytes):
            guard case .loaded = modelSlot.bundleState else { return }
            if modelSlot.voiceState != state { modelSlot.voiceState = state }
            telemetry.updateFootprint(bytes, isLiveNonEnded: live.isLiveNonEnded)

        case .commandRejected(let op, let reason):
            lastRuntimeError = RuntimeCopy.faultReason(reason, technical: showsTechInfo)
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
            if live.isLiveNonEnded { closeLivePipeline() }
            if let id = conversation.activeTurnID, let index = conversation.activeTurnIndex(for: id) {
                conversation.mutateTurnMessage(at: index) { $0.isStreaming = false }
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
            live.resetPipeline(epoch: epoch)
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
                live.setTurnState(live.forceListen ? .forceListen : .listening)
            case .speak, .listenWithTail:
                live.setTurnState(.responding)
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
            conversation.mutateTurnMessage(at: index) { msg in
                msg.metrics = metrics
                msg.isStreaming = false
            }
            conversation.activeTurnID = nil
            telemetry.recordTurnCompletion(metrics: metrics, selectedModel: modelSlot.selectedModel,
                                           helperBytes: bytes, pressure: live.currentPressure)
            conversation.recordTurnCompletion(id: id)

        default:
            break
        }
    }
}
