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
/// Authoritatively enforces L1-L5, I1, I2, I4, I5, I9, and Quarantined -> reaped isolation.
@MainActor
@Observable
public final class DuplexSessionStore {
    @ObservationIgnored public let runtime: any AssistantRuntime
    @ObservationIgnored public let mediaHost: any MediaHost

    // MARK: - Core State
    public private(set) var place: RunPlace = .local
    public var remoteURL: String = ""
    public var offlineMode: Bool = false
    public var backupOn: Bool = false

    public var scene: SceneID = .work
    public var isTemporary: Bool = false
    public var showsTechInfo: Bool = true
    public var preset: RunPreset = .balanced
    public var params: DuplexTuningParams = .forPreset(.balanced)
    public private(set) var pendingReloadRequired: Bool = false

    public private(set) var bundleState: ModelBundleState = .unloaded
    public private(set) var capabilities: CapabilityIntersection
    public let availableModels = ModelCatalog.all
    public private(set) var selectedModel: ModelProfile
    public private(set) var residentModelIDs: Set<String> = []
    public var simulatedMemoryCapGiB: Int? {
        didSet { (runtime as? SimulationRuntime)?.simulatedMemoryCapGiB = simulatedMemoryCapGiB }
    }
    public var draftText = ""
    public var draftAttachments: [TurnAttachment] = []
    public private(set) var messages: [TurnMessage] = []
    public private(set) var latestTurnMetrics: TurnMetrics?
    public private(set) var capabilityGapPrompt: CapabilityGapPrompt?
    public var isGeneratingTurn: Bool { activeTurnID != nil || isCancellingTurn }

    // Four-axis live session state
    public private(set) var lifecycle: LiveLifecycle = .idle
    public private(set) var turnState: LiveTurnState = .preparing
    public private(set) var micOn: Bool = true
    public private(set) var visionChannel: LiveVisionChannel = .off
    public private(set) var forceListen: Bool = false
    public private(set) var pauseReason: LivePauseReason?
    public private(set) var currentPressure: PressureLevel = .nominal
    public private(set) var visionState: VisionRuntimeState?
    public private(set) var voiceState: VoiceRuntimeState?
    private var currentVisionFrame: VisionFrameStatus?

    // Hardware capture truth (Invariant L1)
    public private(set) var hardwareCapture = HardwareCaptureTruth()
    public private(set) var outputRoute: AudioOutputRoute = .privateHeadphones

    // Telemetry & Transcript
    public private(set) var elapsedSeconds: Int = 0
    public private(set) var latestMetrics: LiveUnitMetrics?
    public private(set) var latestKv: LiveKvTelemetry?
    public private(set) var lastSummary: LiveSessionSummary?
    public private(set) var footprint = RuntimeFootprint()
    public private(set) var transcript: [LiveTranscriptEntry] = []
    public private(set) var waveSamples: [WaveLevelSample] = []
    public private(set) var lastRecording: DualTrackRecordingRef?
    public private(set) var telemetryHistory: [TelemetryPoint] = []
    public private(set) var benchmarks: [String: ModelBenchmarkRecord] = [:]
    public private(set) var lastRuntimeError: String?

    @ObservationIgnored public private(set) var nextCreditSeq: UInt64?
    public var hasInputCredit: Bool { nextCreditSeq != nil }
    @ObservationIgnored public private(set) var currentEpoch: UInt64 = 0
    @ObservationIgnored public private(set) var lastPlaybackAck: (unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)?

    private typealias PlaybackPosition = (unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)
    private struct DirectUnit {
        let id = UUID()
        let imageJPEG: Data?
        let maxSliceNums: Int
        let userText: String?
        var requestingVisionTier = false
    }
    @ObservationIgnored private var pendingDirectUnit: DirectUnit?
    @ObservationIgnored private var pendingAudioUnit: Data?
    @ObservationIgnored private var pendingImageJPEG: Data?
    @ObservationIgnored private var lastConsumedCredit: UInt64?
    @ObservationIgnored private var currentMetricsUnit: UInt64?
    @ObservationIgnored private var inputTask: Task<Void, any Error>?
    @ObservationIgnored private var playbackAckTask: Task<Void, Never>?
    @ObservationIgnored private var elapsedTimerTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPlaybackAcks: [PlaybackPosition] = []
    @ObservationIgnored private var latestPlayedPosition: PlaybackPosition?
    @ObservationIgnored private var liveSessionID: String?
    @ObservationIgnored private var playbackControlInProgress = false
    @ObservationIgnored private var liveClosing = false
    @ObservationIgnored private var isSuspending = false
    @ObservationIgnored private var isResuming = false
    @ObservationIgnored private var modelOperationInProgress = false
    @ObservationIgnored private var loadingProfileID: String?
    private var activeTurnID: UUID?
    private var isCancellingTurn = false
    @ObservationIgnored private var telemetryStart = Date.now
    @ObservationIgnored private var livePeakMemoryBytes: UInt64?
    @ObservationIgnored private var liveLastRTF: Double?

    // Pending undo deletion (Invariant I9)
    public private(set) var pendingDeletionRecording: DualTrackRecordingRef?
    @ObservationIgnored private var pauseStartedElapsed: Int?

    public init(
        runtime: any AssistantRuntime,
        mediaHost: any MediaHost,
        modelCapabilities: Set<RuntimeCapability>? = nil,
        platformVerified: Set<RuntimeCapability>? = nil,
        selectedModel: ModelProfile? = nil,
        simulatedMemoryCapGiB: Int? = nil
    ) {
        self.runtime = runtime
        self.mediaHost = mediaHost
        let simulation = runtime as? SimulationRuntime
        let profile = selectedModel ?? simulation?.selectedModel ?? ModelCatalog.omni45
        self.selectedModel = profile
        self.simulatedMemoryCapGiB = simulatedMemoryCapGiB ?? simulation?.simulatedMemoryCapGiB
        if let simulatedMemoryCapGiB { simulation?.simulatedMemoryCapGiB = simulatedMemoryCapGiB }
        self.capabilities = CapabilityIntersection(
            model: modelCapabilities ?? profile.capabilities,
            engine: runtime.capabilities,
            platformVerified: platformVerified ?? simulation?.capabilities ?? [.liveVoice, .localDirectoryImport]
        )
        self.hardwareCapture = mediaHost.captureTruth
        self.outputRoute = mediaHost.currentOutputRoute
        self.footprint.appBytes = ProcessFootprintSampler.currentProcessBytes()
        wireCallbacks()
    }

    // MARK: - Derived Projections

    /// Invariant L1: Cinnabar capture indicators are driven EXCLUSIVELY by real MediaHost capture truth
    /// while the live session is actively running. Engine state alone can never light L1.
    public var isActivelyCapturing: Bool {
        lifecycle == .active && turnState.allowsCapture && hardwareCapture.isAnyCapturing
    }

    /// Invariant I1: Privacy copy reflects real run location, offline state, and enabled capabilities.
    public var privacyStatement: PrivacyStatement {
        switch place {
        case .remote:
            if remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .remoteNotSet
            }
            if offlineMode {
                return .offlineBlocksRemote
            }
            return .sendingTo(host: remoteURL)
        case .local:
            let active = capabilities.effective
            return backupOn ? .onDeviceBackedUp(capabilities: active) : .onDevice(capabilities: active)
        }
    }

    public var isLiveNonEnded: Bool {
        switch lifecycle {
        case .connecting, .active, .paused: true
        case .idle, .ended: false
        }
    }

    public var isModelLoaded: Bool {
        if case .loaded = bundleState { true } else { false }
    }

    public var canModifyLoadedModel: Bool {
        isModelLoaded && !isLiveNonEnded && !modelOperationInProgress && !isGeneratingTurn
    }

    public var qualityTier: LiveQualityTier {
        if lifecycle == .paused, pauseReason == .thermalCritical { return .suspended }
        guard let visionState else { return .normal }
        return switch visionState.effectiveTier {
        case .audioOnly: .audioOnly
        case .throttled: .throttled
        case .full: .normal
        }
    }

    public var canReloadOrStartModel: Bool {
        if case .quarantined(_, let waiting) = bundleState, waiting {
            return false
        }
        return !isLiveNonEnded && !modelOperationInProgress
    }

    public var l1VisionStatus: L1VisionStatus? {
        let preview = visionChannel != .off
        guard visionState != nil || preview else { return nil }
        return L1VisionStatus(isPreviewActive: preview, isSessionActive: lifecycle == .active,
                              vision: visionState ?? VisionRuntimeState(visionLoaded: false, effectiveTier: .audioOnly, effectiveStride: 1),
                              frameStatus: currentVisionFrame)
    }

    public func memoryFit(for profile: ModelProfile) -> MemoryFitAssessment {
        UnifiedMemoryEstimator.assess(profile: profile, nCtx: params.nCtx, simulatedMemoryCapGiB: simulatedMemoryCapGiB)
    }

    public var memoryBreakdown: UnifiedMemoryBreakdown {
        UnifiedMemoryEstimator.breakdown(profile: selectedModel, nCtx: params.nCtx, simulatedMemoryCapGiB: simulatedMemoryCapGiB)
    }

    // MARK: - User Actions

    /// Invariant L4: Switching processing location is strictly blocked during any active/paused live session.
    public func setPlace(_ next: RunPlace) throws {
        guard !isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !isGeneratingTurn, !modelOperationInProgress else { throw StoreActionRejection.invalidState }
        place = next
    }

    private func checkModelOperation() throws {
        guard !isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !liveClosing, !modelOperationInProgress else { throw StoreActionRejection.invalidState }
        switch bundleState {
        case .quarantined(_, true): throw StoreActionRejection.waitingForHelperReap
        case .loading, .unloading: throw StoreActionRejection.invalidState
        default: break
        }
    }

    public func loadModel(_ request: BundleLoadRequest) async throws {
        try checkModelOperation()
        guard !isGeneratingTurn else { throw StoreActionRejection.invalidState }
        modelOperationInProgress = true
        defer { modelOperationInProgress = false }
        lastRuntimeError = nil
        bundleState = .loading(stage: "validating", progress: nil)
        do {
            try await runtime.loadBundle(request)
            pendingReloadRequired = false
        } catch {
            // I2: failure never switches place.
            if case .loading = bundleState { bundleState = .failed(reason: error.localizedDescription) }
            throw error
        }
    }

    public func unloadModel() async throws {
        try checkModelOperation()
        guard !isGeneratingTurn else { throw StoreActionRejection.invalidState }
        modelOperationInProgress = true
        defer { modelOperationInProgress = false }
        let previousBundle = bundleState
        bundleState = .unloading
        do { try await runtime.unloadBundle() } catch {
            if case .unloading = bundleState { bundleState = previousBundle }
            throw error
        }
    }

    public func setVoiceProfile(_ profile: VoiceProfileRequest) async throws {
        guard !isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard !isGeneratingTurn, !modelOperationInProgress, case .loaded = bundleState else {
            throw StoreActionRejection.invalidState
        }
        guard capabilities.allows(.voiceCloning) else { throw StoreActionRejection.capabilityUnavailable(.voiceCloning) }
        modelOperationInProgress = true
        defer { modelOperationInProgress = false }
        try await runtime.setVoice(profile)
    }

    public func startLiveSession(systemPrompt: String = "") async throws {
        guard capabilities.allows(.liveVoice) else { throw StoreActionRejection.capabilityUnavailable(.liveVoice) }
        guard case .loaded = bundleState, !isLiveNonEnded, !liveClosing, !isSuspending, !isResuming,
              !playbackControlInProgress, !modelOperationInProgress, !isGeneratingTurn,
              currentPressure != .critical else { throw StoreActionRejection.invalidState }

        lastRuntimeError = nil
        lifecycle = .connecting
        setTurnState(.preparing)
        pauseReason = nil
        forceListen = false
        lastRecording = nil
        elapsedSeconds = 0
        latestMetrics = nil
        latestKv = nil
        lastSummary = nil
        lastPlaybackAck = nil
        livePeakMemoryBytes = nil
        liveLastRTF = nil
        visionState = nil
        resetLivePipeline(epoch: 0)

        let request = SessionStartRequest(sessionID: UUID().uuidString, scene: scene, systemPrompt: systemPrompt, params: params)
        liveSessionID = request.sessionID
        do {
            try await runtime.startLiveSession(request)
        } catch {
            if liveSessionID == request.sessionID { closeLivePipeline() }
            throw error
        }
    }

    public func interruptResponse() async throws {
        guard lifecycle == .active, !liveClosing, !playbackControlInProgress else { return }
        playbackControlInProgress = true
        pendingDirectUnit = nil
        defer { finishPlaybackControl() }
        try await stopPlaybackAndFlushAcks()
        guard lifecycle == .active, !liveClosing else { return }
        try await runtime.interrupt()
        if lifecycle == .active, turnState == .responding || turnState == .overlap { turnState = .listening }
    }

    public func setForceListen(_ enabled: Bool) async throws {
        guard lifecycle == .active, !liveClosing, !playbackControlInProgress else { return }
        playbackControlInProgress = true
        defer { finishPlaybackControl() }
        if enabled {
            try await stopPlaybackAndFlushAcks()
            guard lifecycle == .active, !liveClosing else { return }
        }
        try await runtime.setForceListen(enabled)
        guard lifecycle == .active, !liveClosing else { return }
        forceListen = enabled
        turnState = enabled ? .forceListen : .listening
    }

    public func setMicMuted(_ muted: Bool) {
        micOn = !muted
        if lifecycle == .active, !liveClosing { mediaHost.setMicMuted(muted) }
        if muted { pendingAudioUnit = nil }
        if muted && (turnState == .userSpeaking || turnState == .overlap) { turnState = .listening }
    }

    public func pauseForSystemReason(_ reason: LivePauseReason) async {
        guard beginSystemPause(reason) else { return }
        await suspendAfterPausing()
    }

    public func applySystemPressure(_ level: PressureLevel) async {
        currentPressure = level
        let mustSuspend = level == .critical && beginSystemPause(.thermalCritical)
        do { try await runtime.setPressure(level) } catch { lastRuntimeError = error.localizedDescription }
        if mustSuspend { await suspendAfterPausing() }
    }

    private func stopLiveHardwareAndBuffers() {
        mediaHost.stopAudioCapture()
        mediaHost.flushPlaybackImmediately()
        pendingDirectUnit = nil
        pendingAudioUnit = nil
        pendingImageJPEG = nil
        currentVisionFrame = nil
    }

    private func beginSystemPause(_ reason: LivePauseReason) -> Bool {
        guard lifecycle == .active, !liveClosing else { return false }
        isSuspending = true
        pauseReason = reason
        pauseStartedElapsed = elapsedSeconds
        forceListen = false
        lifecycle = .paused
        stopLiveHardwareAndBuffers()
        setTurnState(.paused)
        return true
    }

    private func suspendAfterPausing() async {
        defer { isSuspending = false }
        let session = liveSessionID
        _ = await inputTask?.result
        guard lifecycle == .paused, liveSessionID == session, !liveClosing else { return }
        do { try await runtime.suspend() } catch { lastRuntimeError = error.localizedDescription }
    }

    /// L2: Resume from pause is ONLY allowed through explicit user action.
    public func userResumeFromPause() async throws {
        guard lifecycle == .paused else { throw StoreActionRejection.invalidState }
        guard !isSuspending, !isResuming, !liveClosing, currentPressure != .critical else {
            throw StoreActionRejection.manualResumeRequired
        }
        isResuming = true
        defer { isResuming = false }
        let session = liveSessionID
        let reason = pauseReason ?? .userPaused
        let gapDuration = max(1, elapsedSeconds - (pauseStartedElapsed ?? elapsedSeconds))
        try await runtime.resume()
        guard lifecycle == .paused, liveSessionID == session, !liveClosing else { throw StoreActionRejection.invalidState }
        guard currentPressure != .critical else {
            try await runtime.suspend()
            throw StoreActionRejection.manualResumeRequired
        }
        do { try mediaHost.startAudioCapture(isTemporary: isTemporary) } catch {
            mediaHost.stopAudioCapture()
            do { try await runtime.suspend() } catch { lastRuntimeError = error.localizedDescription }
            throw error
        }
        mediaHost.setMicMuted(!micOn)
        pauseReason = nil
        pauseStartedElapsed = nil
        lifecycle = .active
        setTurnState(.listening)
        syncElapsedTimer()
        if !isTemporary {
            transcript.append(LiveTranscriptEntry(elapsedSeconds: elapsedSeconds, kind: .gap(reason: reason, durationSeconds: gapDuration)))
        }
    }

    public func endLiveSession() async {
        guard isLiveNonEnded, !liveClosing else { return }
        liveClosing = true
        defer { liveClosing = false }
        stopLiveHardwareAndBuffers()
        lastRecording = isTemporary ? nil : mediaHost.finalizeRecording()
        if isTemporary { transcript.removeAll() }
        _ = await inputTask?.result
        if isLiveNonEnded {
            do { try await runtime.finish() } catch { lastRuntimeError = error.localizedDescription }
        }
        closeLivePipeline()
    }

    // MARK: - Profile Selection & Turn-Based Conversation

    public func switchModel(to profile: ModelProfile) async throws {
        try checkModelOperation()
        guard !isCancellingTurn else { throw StoreActionRejection.invalidState }
        try requireMemoryFit(for: profile)
        if profile == selectedModel, residentModelIDs.contains(profile.id) {
            capabilityGapPrompt = nil
            return
        }
        modelOperationInProgress = true
        loadingProfileID = profile.id
        lastRuntimeError = nil
        defer {
            loadingProfileID = nil
            modelOperationInProgress = false
        }
        await cancelTurnGeneration()
        // This stage uses one resident slot; a 32 GiB cap permits larger profiles, not concurrent compute.
        residentModelIDs.removeAll()
        bundleState = .unloaded
        visionState = nil
        voiceState = nil
        footprint.helperBytes = nil
        do {
            try await runtime.selectModelProfile(profile)
        } catch {
            if case .quarantined = bundleState { throw error }
            residentModelIDs.removeAll()
            bundleState = .failed(reason: error.localizedDescription)
            throw error
        }
        switch bundleState {
        case .failed, .quarantined: throw StoreActionRejection.invalidState
        default: break
        }
        selectedModel = profile
        capabilities.model = profile.capabilities
        capabilities.engine = runtime.capabilities
        capabilityGapPrompt = nil
    }

    public func requestStartLiveOrPrompt() async throws {
        if !capabilities.model.contains(.liveVoice) {
            guard let prompt = makeCapabilityGap(.liveVoice, wantsLiveStart: true) else {
                throw StoreActionRejection.capabilityUnavailable(.liveVoice)
            }
            capabilityGapPrompt = prompt
            return
        }
        try await startLiveSession()
    }

    public func attachDraftItemOrPrompt(_ attachment: TurnAttachment) {
        if !draftAttachments.contains(where: { $0.id == attachment.id }) { draftAttachments.append(attachment) }
        if !capabilities.model.contains(.turnBasedVisionDocs) {
            capabilityGapPrompt = makeCapabilityGap(.turnBasedVisionDocs, attachment: attachment)
        }
    }

    public func confirmCapabilityGapSwitch() async throws {
        guard let prompt = capabilityGapPrompt else { return }
        try await switchModel(to: prompt.suggestedModel)
        if prompt.wantsLiveStart { try await startLiveSession() }
    }

    public func dismissCapabilityGapPrompt() { capabilityGapPrompt = nil }

    private func makeCapabilityGap(
        _ missing: RuntimeCapability, attachment: TurnAttachment? = nil, wantsLiveStart: Bool = false
    ) -> CapabilityGapPrompt? {
        guard capabilities.engine.contains(missing), capabilities.platformVerified.contains(missing) else { return nil }
        let candidates = availableModels.filter { $0.capabilities.contains(missing) }
        let suggested = candidates.last { profile in
            switch memoryFit(for: profile).level {
            case .fits, .tight: true
            case .modelTooLarge, .contextTooLong: false
            }
        } ?? candidates.first
        guard let suggested else { return nil }
        return CapabilityGapPrompt(
            missingCapability: missing, currentModelName: selectedModel.displayName, suggestedModel: suggested,
            headline: wantsLiveStart ? "当前模型不支持实时语音。" : "当前模型不支持图片或文档。",
            actionLabel: wantsLiveStart ? "切换并开始实时会话" : "切换模型并保留附件",
            pendingAttachment: attachment, wantsLiveStart: wantsLiveStart
        )
    }

    private func requireMemoryFit(for profile: ModelProfile) throws {
        let level = memoryFit(for: profile).level
        if level == .modelTooLarge || level == .contextTooLong { throw StoreActionRejection.insufficientMemory(level) }
    }

    public func sendDraftMessage() async throws {
        try checkModelOperation()
        guard !isGeneratingTurn else { throw StoreActionRejection.invalidState }
        guard capabilities.allows(.turnBasedText) else { throw StoreActionRejection.capabilityUnavailable(.turnBasedText) }
        let originalText = draftText
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = draftAttachments
        guard !text.isEmpty || !attachments.isEmpty else { return }
        if !attachments.isEmpty, !capabilities.allows(.turnBasedVisionDocs) {
            capabilityGapPrompt = makeCapabilityGap(.turnBasedVisionDocs, attachment: attachments.last)
            throw StoreActionRejection.capabilityUnavailable(.turnBasedVisionDocs)
        }
        try requireMemoryFit(for: selectedModel)

        let assistant = TurnMessage(role: .assistant, modelID: selectedModel.id, modelShortName: selectedModel.shortName,
                                    text: "", isStreaming: true)
        let request = TurnMessageRequest(messageID: assistant.id, modelID: selectedModel.id, prompt: text,
                                         attachments: attachments, nCtx: params.nCtx, history: messages)
        messages.append(TurnMessage(role: .user, modelID: selectedModel.id, modelShortName: selectedModel.shortName,
                                    text: text, attachments: attachments))
        messages.append(assistant)
        activeTurnID = assistant.id
        lastRuntimeError = nil
        draftText = ""
        draftAttachments.removeAll()
        capabilityGapPrompt = nil
        do {
            try await runtime.sendTurnMessage(request)
        } catch {
            if activeTurnID == assistant.id, let index = activeTurnIndex(for: assistant.id) {
                activeTurnID = nil
                if messages[index].text.isEmpty, messages[index].thinkingText == nil, draftText.isEmpty, draftAttachments.isEmpty {
                    messages.removeLast(2)
                    draftText = originalText
                    draftAttachments = attachments
                } else {
                    messages[index].isStreaming = false
                }
            }
            throw error
        }
    }

    public func cancelTurnGeneration() async {
        guard let id = activeTurnID, let index = activeTurnIndex(for: id) else { return }
        isCancellingTurn = true
        activeTurnID = nil // Ignore late deltas while draining.
        messages[index].isStreaming = false
        messages[index].wasCancelled = true
        await runtime.cancelTurnGeneration()
        isCancellingTurn = false
    }

    private func activeTurnIndex(for id: UUID) -> Int? {
        guard id == activeTurnID, let index = messages.indices.last, messages[index].id == id else { return nil }
        return index
    }

    /// Updates a parameter and flags its true effect boundary.
    public func updateListenProbScale(_ value: Double) async {
        params.listenProbScale = value
        if lifecycle == .active {
            try? await runtime.updateLiveParams(listenProbScale: value)
        }
    }

    public func applyPreset(_ next: RunPreset) {
        let updated = DuplexTuningParams.forPreset(next)
        let needsReload = updated.nCtx != params.nCtx || updated.nGpuLayers != params.nGpuLayers
        preset = next
        params = updated
        if needsReload, isModelLoaded {
            pendingReloadRequired = true
        }
    }

    public func updateContextLength(_ nCtx: Int) {
        guard params.nCtx != nCtx else { return }
        params.nCtx = nCtx
        if isModelLoaded {
            pendingReloadRequired = true
        }
    }

    /// Invariant I9: ordinary deletion holds a 7-second undo window before reclaiming audio files;
    /// temporary chats clear immediately without undo.
    public func deleteCurrentRecording() {
        if isTemporary {
            transcript.removeAll()
            lastRecording = nil
            pendingDeletionRecording = nil
            return
        }
        pendingDeletionRecording = lastRecording
        lastRecording = nil
    }

    public func undoRecordingDeletion() {
        guard let pending = pendingDeletionRecording else { return }
        lastRecording = pending
        pendingDeletionRecording = nil
    }

    public func commitRecordingDeletion() {
        guard let pending = pendingDeletionRecording else { return }
        mediaHost.reclaimRecording(pending)
        pendingDeletionRecording = nil
    }

    public func advanceElapsedSecond() {
        if lifecycle == .active || lifecycle == .paused {
            elapsedSeconds += 1
        }
    }

    // MARK: - Live Input, Vision & Playback

    public func injectDuplexText(_ text: String) async throws {
        guard lifecycle == .active, !liveClosing else { throw StoreActionRejection.invalidState }
        guard capabilities.allows(.duplexTextInject) else { throw StoreActionRejection.capabilityUnavailable(.duplexTextInject) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreActionRejection.invalidState }
        try validateDirectText(trimmed)
        try await enqueueDirectUnit(.init(imageJPEG: nil, maxSliceNums: 1, userText: trimmed),
                                    label: "文字补充", transcriptText: trimmed)
    }

    public func sendHDVisionFrame(_ jpeg: Data, maxSliceNums: Int = 4, note: String? = nil) async throws {
        guard lifecycle == .active, !liveClosing else { throw StoreActionRejection.invalidState }
        guard capabilities.allows(.visionStillFrame) else { throw StoreActionRejection.capabilityUnavailable(.visionStillFrame) }
        guard !jpeg.isEmpty, jpeg.count <= 4 * 1024 * 1024, (1...9).contains(maxSliceNums) else {
            throw StoreActionRejection.invalidState
        }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = trimmed.flatMap { $0.isEmpty ? nil : $0 }
        if let cleanNote { try validateDirectText(cleanNote) }

        let needsVision = visionState?.visionLoaded != true || visionState?.effectiveTier == .audioOnly
        try await enqueueDirectUnit(.init(imageJPEG: jpeg, maxSliceNums: maxSliceNums, userText: cleanNote,
                                          requestingVisionTier: needsVision), label: "高清看图",
                                    transcriptText: cleanNote ?? "已发送高清画面")
    }

    private func validateDirectText(_ text: String) throws {
        guard text.utf8.count <= 8192, !text.utf8.contains(0) else { throw StoreActionRejection.invalidState }
    }

    private func enqueueDirectUnit(_ unit: DirectUnit, label: String, transcriptText: String) async throws {
        // Keep the one queued explicit submission rather than silently replacing it with a later action.
        guard lifecycle == .active, !liveClosing, pendingDirectUnit == nil else { throw StoreActionRejection.invalidState }
        pendingDirectUnit = unit
        if unit.requestingVisionTier {
            // Reserve the slot across suspension so a concurrently arriving credit doesn't go to audio.
            do { try await setVisionTier(.full, stride: nil) } catch {
                if pendingDirectUnit?.id == unit.id {
                    pendingDirectUnit = nil
                    scheduleInputPush()
                }
                throw error
            }
            guard pendingDirectUnit?.id == unit.id else { throw StoreActionRejection.invalidState }
            pendingDirectUnit?.requestingVisionTier = false
        }
        if !isTemporary {
            transcript.append(.init(elapsedSeconds: elapsedSeconds,
                                    kind: .userNote(label: label, text: transcriptText, hasSnapshot: unit.imageJPEG != nil)))
        }
        if let task = scheduleInputPush() { try await task.value }
    }

    /// Selects the local preview/source. MediaHost remains authoritative about hardware capture.
    public func setVisionChannel(_ channel: LiveVisionChannel) throws {
        if channel.isSendingFrames {
            let capability: RuntimeCapability = channel == .screen1fps ? .screenSharing : .visionStillFrame
            guard capabilities.allows(capability) else { throw StoreActionRejection.capabilityUnavailable(capability) }
        }
        if channel != visionChannel { pendingImageJPEG = nil }
        visionChannel = channel
    }

    /// Accepts the most recent frame from the caller's selected, actively sending source.
    public func updateVisionFrame(_ jpeg: Data, from channel: LiveVisionChannel) {
        guard lifecycle == .active, !liveClosing, channel == visionChannel, isSendingVisionFrames else { return }
        pendingImageJPEG = jpeg
    }

    private var isSendingVisionFrames: Bool {
        switch visionChannel {
        case .screen1fps: hardwareCapture.screenSending && capabilities.allows(.screenSharing)
        case .camera1fps: hardwareCapture.cameraSending && capabilities.allows(.visionStillFrame)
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
        if tier == .audioOnly, pendingDirectUnit?.imageJPEG != nil {
            pendingDirectUnit = nil
            scheduleInputPush()
        }
    }

    public func setVisionPolicy(_ policy: VisionPolicyConfig) async throws {
        try requireVisionCapability()
        guard policy.throttledStride > 0 else { throw StoreActionRejection.invalidState }
        try await runtime.setVisionPolicy(policy)
    }

    private func requireVisionCapability() throws {
        guard capabilities.allows(.visionStillFrame) || capabilities.allows(.screenSharing) else {
            throw StoreActionRejection.capabilityUnavailable(.visionStillFrame)
        }
    }

    private func setTurnState(_ next: LiveTurnState) {
        guard turnState != next else { return }
        turnState = next
    }

    private func syncElapsedTimer() {
        guard lifecycle == .active || lifecycle == .paused else {
            elapsedTimerTask?.cancel()
            elapsedTimerTask = nil
            return
        }
        guard elapsedTimerTask == nil else { return }
        elapsedTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                guard self.lifecycle == .active || self.lifecycle == .paused else { return }
                self.advanceElapsedSecond()
            }
        }
    }

    isolated deinit {
        elapsedTimerTask?.cancel()
    }

    private func resetLivePipeline(epoch: UInt64) {
        currentEpoch = epoch
        nextCreditSeq = nil
        lastConsumedCredit = nil
        pendingDirectUnit = nil
        pendingAudioUnit = nil
        pendingImageJPEG = nil
        currentVisionFrame = nil
        currentMetricsUnit = nil
        pendingPlaybackAcks.removeAll()
        latestPlayedPosition = nil
    }

    private func closeLivePipeline() {
        lifecycle = .ended
        syncElapsedTimer()
        stopLiveHardwareAndBuffers()
        forceListen = false
        pauseReason = nil
        liveSessionID = nil
        resetLivePipeline(epoch: currentEpoch)
    }

    private var readyDirectUnit: DirectUnit? {
        guard let unit = pendingDirectUnit, !unit.requestingVisionTier else { return nil }
        if unit.imageJPEG != nil {
            guard let visionState, !visionState.pending else { return nil }
            // A tier command only accepts the request; wait for the applied state. An idle-unloaded
            // encoder is the exception: the engine reloads it on admission of the next image.
            let wakesOnImage = visionState.reason == .idleUnload
                && visionState.requestedTier.map { $0 != .audioOnly } == true
            guard visionState.visionLoaded && visionState.effectiveTier != .audioOnly || wakesOnImage else { return nil }
        }
        return unit
    }

    private var readyCapturedAudio: Data? {
        guard micOn, hardwareCapture.micCapturing else { return nil }
        // Reserve the next credit for a pending HD upgrade, but keep voice moving if pressure blocks VPM.
        guard pendingDirectUnit == nil || currentPressure == .serious || visionState?.pressure == .serious else { return nil }
        return pendingAudioUnit
    }

    @discardableResult
    private func scheduleInputPush() -> Task<Void, any Error>? {
        guard inputTask == nil, lifecycle == .active, !liveClosing, !playbackControlInProgress, hasInputCredit,
              readyDirectUnit != nil || readyCapturedAudio != nil else { return nil }
        let task = Task { [weak self] in
            guard let self else { return }
            try await self.pushNextInput()
        }
        inputTask = task
        return task
    }

    private func pushNextInput() async throws {
        defer { inputTask = nil }
        while lifecycle == .active, !liveClosing, !playbackControlInProgress, let seq = nextCreditSeq {
            let direct = readyDirectUnit
            let pcm = direct == nil ? readyCapturedAudio : nil
            guard direct != nil || pcm != nil else { return }
            nextCreditSeq = nil
            lastConsumedCredit = seq
            do {
                if let direct {
                    pendingDirectUnit = nil
                    try await runtime.pushMediaUnit(pcm16k: nil, imageJPEG: direct.imageJPEG, maxSliceNums: direct.maxSliceNums,
                                                    userText: direct.userText, forceListen: forceListen)
                } else if let pcm {
                    let image = isSendingVisionFrames ? pendingImageJPEG : nil
                    pendingAudioUnit = nil
                    pendingImageJPEG = nil
                    try await runtime.pushAudioUnit(pcm, imageJPEG: image, forceListen: forceListen)
                }
            } catch {
                // The engine may already have admitted this unit. Never replay it under the same credit.
                lastRuntimeError = error.localizedDescription
                throw error
            }
        }
    }

    private func observePlayedFrames(_ position: PlaybackPosition) {
        guard lifecycle == .active, position.epoch == currentEpoch, position.playedFrames > 0 else { return }
        if let latestPlayedPosition, !isLater(position, than: latestPlayedPosition) { return }
        latestPlayedPosition = position
        if let last = pendingPlaybackAcks.last, last.unitSeq == position.unitSeq {
            pendingPlaybackAcks[pendingPlaybackAcks.count - 1] = position
        } else {
            pendingPlaybackAcks.append(position)
        }
        schedulePlaybackAcks()
    }

    private func isLater(_ position: PlaybackPosition, than previous: PlaybackPosition) -> Bool {
        position.epoch > previous.epoch || (position.epoch == previous.epoch &&
            (position.unitSeq > previous.unitSeq || (position.unitSeq == previous.unitSeq && position.playedFrames > previous.playedFrames)))
    }

    private func recordPlaybackAck(_ position: PlaybackPosition) {
        guard isLiveNonEnded, position.epoch == currentEpoch else { return }
        if let lastPlaybackAck, !isLater(position, than: lastPlaybackAck) { return }
        lastPlaybackAck = position
    }

    private func schedulePlaybackAcks() {
        guard playbackAckTask == nil, !playbackControlInProgress, !liveClosing, !pendingPlaybackAcks.isEmpty else { return }
        playbackAckTask = Task { [weak self] in
            guard let self else { return }
            defer { self.playbackAckTask = nil }
            do { try await self.drainPlaybackAcks() } catch { self.lastRuntimeError = error.localizedDescription }
        }
    }

    private func drainPlaybackAcks() async throws {
        let session = liveSessionID
        while let position = pendingPlaybackAcks.first, session == liveSessionID {
            pendingPlaybackAcks.removeFirst()
            do {
                try await runtime.ackPlayback(unitSeq: position.unitSeq, epoch: position.epoch, playedFrames: position.playedFrames)
                if session == liveSessionID { recordPlaybackAck(position) }
            } catch {
                if session == liveSessionID, position.epoch == currentEpoch,
                   pendingPlaybackAcks.first?.unitSeq != position.unitSeq {
                    pendingPlaybackAcks.insert(position, at: 0)
                }
                throw error
            }
        }
    }

    private func stopPlaybackAndFlushAcks() async throws {
        mediaHost.flushPlaybackImmediately()
        await playbackAckTask?.value
        try await drainPlaybackAcks()
    }

    private func finishPlaybackControl() {
        playbackControlInProgress = false
        scheduleInputPush()
        schedulePlaybackAcks()
    }

    private func acceptMetricsUnit(_ seq: UInt64?) -> Bool {
        guard let seq else { return true }
        if let currentMetricsUnit, seq < currentMetricsUnit { return false }
        if seq != currentMetricsUnit { currentVisionFrame = nil }
        currentMetricsUnit = seq
        return true
    }

    // MARK: - Callback Wiring

    private func wireCallbacks() {
        mediaHost.onCaptureTruthChanged = { [weak self] truth in
            guard let self else { return }
            if self.hardwareCapture != truth { self.hardwareCapture = truth }
            if !truth.micCapturing { self.pendingAudioUnit = nil }
            if !self.isSendingVisionFrames { self.pendingImageJPEG = nil }
        }

        mediaHost.onRouteTransition = { [weak self] transition in
            guard let self else { return }
            let dest: AudioOutputRoute = switch transition {
            case .privateToPublic(_, let d), .publicToPrivate(_, let d), .unchanged(let d): d
            }
            if self.outputRoute != dest { self.outputRoute = dest }
            if case .privateToPublic = transition {
                // Invariant L3: private -> speaker MUST pause immediately and wait for L2 manual resume.
                if self.beginSystemPause(.headphoneUnplugged) {
                    Task { await self.suspendAfterPausing() }
                }
            }
        }

        mediaHost.onWaveSample = { [weak self] sample in
            guard let self else { return }
            self.waveSamples.append(sample)
            if self.waveSamples.count > 160 {
                self.waveSamples.removeFirst(self.waveSamples.count - 160)
            }
        }

        runtime.onEvent = { [weak self] event in
            self?.handleRuntimeEvent(event)
        }

        mediaHost.onCapturedAudioUnit = { [weak self] data in
            guard let self, self.lifecycle == .active, !self.liveClosing, self.micOn,
                  self.hardwareCapture.micCapturing, data.count == 32_000 else { return }
            self.pendingAudioUnit = data
            self.scheduleInputPush()
        }

        mediaHost.onPlayedFramesAdvanced = { [weak self] seq, epoch, frames in
            self?.observePlayedFrames((seq, epoch, frames))
        }
    }

    private func updateFootprint(_ helperBytes: UInt64?) {
        let next = RuntimeFootprint(appBytes: ProcessFootprintSampler.currentProcessBytes(), helperBytes: helperBytes)
        if footprint != next { footprint = next }
        if isLiveNonEnded, let helperBytes { livePeakMemoryBytes = max(livePeakMemoryBytes ?? helperBytes, helperBytes) }
    }

    private func recordTelemetry(rtf: Double? = nil, tokensPerSec: Double? = nil, msUnitWall: Double? = nil, memoryBytes: UInt64?) {
        let now = Date.now
        telemetryHistory.append(TelemetryPoint(timestamp: now, elapsedSeconds: max(0, Int(now.timeIntervalSince(telemetryStart))),
                                               rtf: rtf, tokensPerSec: tokensPerSec, msUnitWall: msUnitWall,
                                               memoryBytes: memoryBytes, pressure: currentPressure))
        if telemetryHistory.count > 120 { telemetryHistory.removeFirst(telemetryHistory.count - 120) }
    }

    func seedSimulationHistory(from simulation: SimulationRuntime, points: [TelemetryPoint], records: [ModelBenchmarkRecord]) {
        guard runtime === simulation, telemetryHistory.isEmpty, benchmarks.isEmpty else { return }
        telemetryHistory = Array(points.suffix(120))
        if let first = telemetryHistory.first { telemetryStart = first.timestamp.addingTimeInterval(-Double(first.elapsedSeconds)) }
        benchmarks = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
    }

    private func handleRuntimeEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading, .bundleReady, .bundleUnloaded, .visionState, .voiceState, .processReaped, .faulted:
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
            bundleState = .loading(stage: stage, progress: progress)

        case .bundleReady(let name, let bytes):
            bundleState = .loaded(modelName: name, helperFootprintBytes: bytes)
            residentModelIDs = [loadingProfileID ?? selectedModel.id]
            updateFootprint(bytes)

        case .bundleUnloaded(let bytes):
            bundleState = .unloaded
            residentModelIDs.removeAll()
            visionState = nil
            voiceState = nil
            updateFootprint(bytes)

        case .visionState(let state, let bytes):
            if !state.visionLoaded || state.effectiveTier == .audioOnly { currentVisionFrame = nil }
            if visionState != state { visionState = state }
            updateFootprint(bytes)
            scheduleInputPush()

        case .voiceState(let state, let bytes):
            guard case .loaded = bundleState else { return }
            if voiceState != state { voiceState = state }
            updateFootprint(bytes)

        case .faulted(let quarantined, let reason):
            // I2: hold the selected place. Quarantine blocks further operations until reaped.
            lastRuntimeError = reason
            if isLiveNonEnded { closeLivePipeline() }
            if let id = activeTurnID, let index = activeTurnIndex(for: id) { messages[index].isStreaming = false }
            activeTurnID = nil
            residentModelIDs.removeAll()
            visionState = nil
            voiceState = nil
            updateFootprint(nil)
            if quarantined {
                bundleState = .quarantined(reason: reason, waitingForReap: true)
                setTurnState(.restarting)
            } else {
                bundleState = .failed(reason: reason)
            }

        case .processReaped:
            voiceState = nil
            if case .quarantined(let reason, _) = bundleState { bundleState = .failed(reason: reason) }

        default:
            break
        }
    }

    private func handleSessionLifecycleEvent(_ event: RuntimeEvent) {
        switch event {
        case .sessionReady(let id, let kv, let bytes, let epoch):
            guard lifecycle == .connecting, liveSessionID == id, !liveClosing else { return }
            if epoch != currentEpoch { resetLivePipeline(epoch: epoch) }
            latestKv = kv
            updateFootprint(bytes)
            lifecycle = .active
            setTurnState(.listening)
            syncElapsedTimer()
            if currentPressure == .critical {
                if beginSystemPause(.thermalCritical) { Task { await self.suspendAfterPausing() } }
                return
            }
            do {
                try mediaHost.startAudioCapture(isTemporary: isTemporary)
                mediaHost.setMicMuted(!micOn)
            } catch {
                lastRuntimeError = error.localizedDescription
                if beginSystemPause(.appInterrupted) { Task { await self.suspendAfterPausing() } }
            }

        case .interrupted(let epoch):
            guard isLiveNonEnded, !liveClosing, epoch > currentEpoch else { return }
            mediaHost.flushPlaybackImmediately()
            resetLivePipeline(epoch: epoch)
            if lifecycle == .active { setTurnState(forceListen ? .forceListen : .listening) }

        case .suspended(let kv, let epoch):
            guard lifecycle == .active || lifecycle == .paused, !liveClosing, (epoch ?? currentEpoch) >= currentEpoch else { return }
            if let epoch, epoch > currentEpoch { resetLivePipeline(epoch: epoch) }
            if let kv { latestKv = kv }
            if lifecycle == .active {
                // An unsolicited suspend is already applied by the runtime; stop hardware without resending it.
                if beginSystemPause(.appInterrupted) { isSuspending = false }
            }

        case .resumed(let kv, let bytes, let epoch):
            guard lifecycle == .paused, isResuming, !liveClosing, (epoch ?? currentEpoch) >= currentEpoch else { return }
            if let epoch, epoch > currentEpoch { resetLivePipeline(epoch: epoch) }
            if let kv { latestKv = kv }
            updateFootprint(bytes)

        case .closed(let summary, let bytes):
            guard isLiveNonEnded else { return }
            lastSummary = summary
            updateFootprint(bytes)
            if let summary {
                let previous = benchmarks[selectedModel.id]
                benchmarks[selectedModel.id] = ModelBenchmarkRecord(
                    modelID: selectedModel.id, modelName: selectedModel.displayName, family: selectedModel.family,
                    ttftMs: previous?.ttftMs, tokensPerSec: previous?.tokensPerSec,
                    firstAudioMs: summary.firstAudioMs, rtf: liveLastRTF, peakMemoryBytes: livePeakMemoryBytes
                )
            }
            closeLivePipeline()

        default:
            break
        }
    }

    private func handleLiveUnitEvent(_ event: RuntimeEvent) {
        switch event {
        case .inputCredit(let seq, _, let epoch):
            guard isLiveNonEnded, !liveClosing, (epoch ?? currentEpoch) == currentEpoch,
                  lastConsumedCredit.map({ seq > $0 }) ?? true,
                  nextCreditSeq.map({ seq > $0 }) ?? true else { return }
            nextCreditSeq = seq
            scheduleInputPush()

        case .decision(let kind, let text, let kv, let metrics, let seq, let epoch):
            guard lifecycle == .active, !liveClosing, (epoch ?? currentEpoch) == currentEpoch else { return }
            if let kv { latestKv = kv }
            if acceptMetricsUnit(seq), let metrics {
                latestMetrics = metrics
                currentVisionFrame = metrics.visionFrame
                if kind == .listen {
                    updateFootprint(footprint.helperBytes)
                }
            }
            switch kind {
            case .listen:
                setTurnState(forceListen ? .forceListen : .listening)
            case .speak, .listenWithTail:
                setTurnState(.responding)
                if !isTemporary, !text.isEmpty {
                    transcript.append(LiveTranscriptEntry(elapsedSeconds: elapsedSeconds, kind: .model(text: text, interrupted: false)))
                }
            }

        case .unitMetrics(let metrics, let bytes, let seq, let epoch):
            guard lifecycle == .active, !liveClosing, (epoch ?? currentEpoch) == currentEpoch, acceptMetricsUnit(seq) else { return }
            latestMetrics = metrics
            currentVisionFrame = metrics.visionFrame
            if let rtf = metrics.rtf { liveLastRTF = rtf }
            updateFootprint(bytes)
            recordTelemetry(rtf: metrics.rtf, msUnitWall: metrics.msUnitWall, memoryBytes: bytes)

        case .audioPCM24k(let seq, let epoch, let data, _):
            if lifecycle == .active, !liveClosing, !playbackControlInProgress, epoch == currentEpoch, !data.isEmpty {
                mediaHost.enqueueModelPlayback(data, unitSeq: seq, epoch: epoch)
            }

        case .playbackAcked(let seq, let epoch, let frames):
            recordPlaybackAck((seq, epoch, frames))

        default:
            break
        }
    }

    private func handleTurnEvent(_ event: RuntimeEvent) {
        switch event {
        case .turnTextDelta(let id, let delta, let isThinking):
            guard let index = activeTurnIndex(for: id) else { return }
            if isThinking { messages[index].thinkingText = (messages[index].thinkingText ?? "") + delta }
            else { messages[index].text += delta }

        case .turnCompleted(let id, let metrics, let bytes):
            guard let index = activeTurnIndex(for: id) else { return }
            messages[index].metrics = metrics
            messages[index].isStreaming = false
            activeTurnID = nil
            latestTurnMetrics = metrics
            updateFootprint(bytes)
            recordTelemetry(tokensPerSec: metrics.tokensPerSec, memoryBytes: bytes)
            let previous = benchmarks[selectedModel.id]
            benchmarks[selectedModel.id] = ModelBenchmarkRecord(
                modelID: selectedModel.id, modelName: selectedModel.displayName, family: selectedModel.family,
                ttftMs: metrics.ttftMs, tokensPerSec: metrics.tokensPerSec,
                firstAudioMs: previous?.firstAudioMs, rtf: previous?.rtf, peakMemoryBytes: metrics.peakMemoryBytes
            )

        default:
            break
        }
    }
}
