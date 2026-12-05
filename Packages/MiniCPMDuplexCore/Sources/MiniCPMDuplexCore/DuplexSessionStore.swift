import Foundation
import Observation

public enum StoreActionRejection: Error, Sendable, Equatable {
    case liveSessionBlocksGlobalSwitch // L4
    case waitingForHelperReap          // Quarantined recovery gate
    case manualResumeRequired          // L2
    case capabilityUnavailable(RuntimeCapability)
    case invalidState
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

    // Four-axis live session state
    public private(set) var lifecycle: LiveLifecycle = .idle
    public private(set) var turnState: LiveTurnState = .preparing
    public private(set) var micOn: Bool = true
    public private(set) var visionChannel: LiveVisionChannel = .off
    public private(set) var forceListen: Bool = false
    public private(set) var qualityTier: LiveQualityTier = .normal
    public private(set) var pauseReason: LivePauseReason?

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

    // Pending undo deletion (Invariant I9)
    public private(set) var pendingDeletionRecording: DualTrackRecordingRef?
    @ObservationIgnored private var pauseStartedElapsed: Int?

    public init(
        runtime: any AssistantRuntime,
        mediaHost: any MediaHost,
        modelCapabilities: Set<RuntimeCapability> = [.liveVoice, .localDirectoryImport],
        platformVerified: Set<RuntimeCapability> = [.liveVoice, .localDirectoryImport]
    ) {
        self.runtime = runtime
        self.mediaHost = mediaHost
        self.capabilities = CapabilityIntersection(
            model: modelCapabilities,
            engine: runtime.capabilities,
            platformVerified: platformVerified
        )
        self.hardwareCapture = mediaHost.captureTruth
        self.outputRoute = mediaHost.currentOutputRoute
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
        case .connecting, .active, .paused, .reconnecting: true
        case .idle, .ended: false
        }
    }

    public var canReloadOrStartModel: Bool {
        if case .quarantined(_, let waiting) = bundleState, waiting {
            return false
        }
        return !isLiveNonEnded
    }

    // MARK: - User Actions

    /// Invariant L4: Switching processing location is strictly blocked during any active/paused live session.
    public func setPlace(_ next: RunPlace) throws {
        guard !isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        place = next
    }

    public func loadModel(_ request: BundleLoadRequest) async throws {
        guard !isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        if case .quarantined(_, let waiting) = bundleState, waiting {
            throw StoreActionRejection.waitingForHelperReap
        }
        bundleState = .loading(stage: "validating", progress: nil)
        do {
            try await runtime.loadBundle(request)
            pendingReloadRequired = false
        } catch {
            // Invariant I2: failure never switches `place`.
            bundleState = .failed(reason: error.localizedDescription)
            throw error
        }
    }

    public func unloadModel() async throws {
        guard !isLiveNonEnded else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        bundleState = .unloading
        try await runtime.unloadBundle()
    }

    public func startLiveSession(systemPrompt: String = "") async throws {
        guard capabilities.allows(.liveVoice) else {
            throw StoreActionRejection.capabilityUnavailable(.liveVoice)
        }
        guard case .loaded = bundleState else {
            throw StoreActionRejection.invalidState
        }
        guard !isLiveNonEnded else { throw StoreActionRejection.invalidState }

        lifecycle = .connecting
        turnState = .preparing
        pauseReason = nil
        forceListen = false
        qualityTier = .normal
        lastRecording = nil

        let request = SessionStartRequest(
            sessionID: UUID().uuidString,
            scene: scene,
            systemPrompt: systemPrompt,
            params: params
        )
        do {
            try await runtime.startLiveSession(request)
        } catch {
            // Invariant I2: never silently change run location on failure.
            lifecycle = .ended
            mediaHost.stopAudioCapture()
            throw error
        }
    }

    public func interruptResponse() async throws {
        guard lifecycle == .active else { return }
        mediaHost.flushPlaybackImmediately()
        try await runtime.interrupt()
        if turnState == .responding || turnState == .overlap {
            turnState = .listening
        }
    }

    public func setForceListen(_ enabled: Bool) async throws {
        guard lifecycle == .active else { return }
        if enabled {
            mediaHost.flushPlaybackImmediately()
        }
        forceListen = enabled
        try await runtime.setForceListen(enabled)
        turnState = enabled ? .forceListen : .listening
    }

    public func setMicMuted(_ muted: Bool) {
        micOn = !muted
        mediaHost.setMicMuted(muted)
        if muted && (turnState == .userSpeaking || turnState == .overlap) {
            turnState = .listening
        }
    }

    public func pauseForSystemReason(_ reason: LivePauseReason) async {
        guard lifecycle == .active else { return }
        mediaHost.flushPlaybackImmediately()
        mediaHost.stopAudioCapture()
        forceListen = false
        pauseReason = reason
        pauseStartedElapsed = elapsedSeconds
        lifecycle = .paused
        turnState = .paused
        if reason == .thermalCritical {
            qualityTier = .suspended
        }
        try? await runtime.suspend()
    }

    /// Invariant L2: Resume from pause is ONLY allowed through explicit user action.
    public func userResumeFromPause() async throws {
        guard lifecycle == .paused else { throw StoreActionRejection.invalidState }
        let reason = pauseReason ?? .userPaused
        let gapDuration = max(1, elapsedSeconds - (pauseStartedElapsed ?? elapsedSeconds))
        try await runtime.resume()
        try mediaHost.startAudioCapture(isTemporary: isTemporary)
        mediaHost.setMicMuted(!micOn)
        pauseReason = nil
        pauseStartedElapsed = nil
        lifecycle = .active
        turnState = .listening
        qualityTier = .normal
        // Invariant L5: preserve transcript and record system pause gap.
        transcript.append(
            LiveTranscriptEntry(
                elapsedSeconds: elapsedSeconds,
                kind: .gap(reason: reason, durationSeconds: gapDuration)
            )
        )
    }

    public func endLiveSession() async {
        guard isLiveNonEnded else { return }
        mediaHost.stopAudioCapture()
        mediaHost.flushPlaybackImmediately()
        let savedRef = isTemporary ? nil : mediaHost.finalizeRecording()
        if isTemporary {
            // Invariant I5: temporary sessions leave zero retained transcript or audio.
            transcript.removeAll()
            lastRecording = nil
        } else {
            lastRecording = savedRef
        }
        try? await runtime.finish()
        lifecycle = .ended
        forceListen = false
        pauseReason = nil
    }

    /// Updates a parameter and flags its true effect boundary.
    public func updateListenProbScale(_ value: Double) async {
        params.listenProbScale = value
        if lifecycle == .active {
            try? await runtime.updateLiveParams(listenProbScale: value)
        }
    }

    public func updateContextLength(_ nCtx: Int) {
        guard params.nCtx != nCtx else { return }
        params.nCtx = nCtx
        if case .loaded = bundleState {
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

    // MARK: - Callback Wiring

    private func wireCallbacks() {
        mediaHost.onCaptureTruthChanged = { [weak self] truth in
            self?.hardwareCapture = truth
        }

        mediaHost.onRouteTransition = { [weak self] transition in
            guard let self else { return }
            switch transition {
            case .privateToPublic(_, let dest):
                self.outputRoute = dest
                // Invariant L3: private -> speaker MUST pause immediately and wait for L2 manual resume.
                if self.lifecycle == .active {
                    Task { @MainActor in
                        await self.pauseForSystemReason(.headphoneUnplugged)
                    }
                }
            case .publicToPrivate(_, let dest):
                self.outputRoute = dest
                // Invariant L3 converse: speaker -> headphones does NOT pause.
            case .unchanged(let route):
                self.outputRoute = route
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
    }

    private func handleRuntimeEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading(let stage, let progress):
            bundleState = .loading(stage: stage, progress: progress)

        case .bundleReady(let name, let bytes):
            bundleState = .loaded(modelName: name, helperFootprintBytes: bytes)
            if let bytes { footprint.helperBytes = bytes }

        case .bundleUnloaded(let bytes):
            bundleState = .unloaded
            if let bytes { footprint.helperBytes = bytes }

        case .sessionReady(_, let kv, let bytes):
            latestKv = kv
            if let bytes { footprint.helperBytes = bytes }
            lifecycle = .active
            turnState = .listening
            try? mediaHost.startAudioCapture(isTemporary: isTemporary)
            mediaHost.setMicMuted(!micOn)

        case .inputCredit:
            break

        case .decision(let kind, let text, let kv, let metrics):
            if let kv { latestKv = kv }
            if let metrics { latestMetrics = metrics }
            switch kind {
            case .listen:
                turnState = forceListen ? .forceListen : .listening
            case .speak, .listenWithTail:
                turnState = .responding
                if !text.isEmpty {
                    transcript.append(
                        LiveTranscriptEntry(elapsedSeconds: elapsedSeconds, kind: .model(text: text, interrupted: false))
                    )
                }
            }

        case .unitMetrics(let metrics, let bytes):
            latestMetrics = metrics
            if let bytes { footprint.helperBytes = bytes }

        case .audioPCM24k(let data, _):
            if lifecycle == .active {
                mediaHost.enqueueModelPlayback(data)
            }

        case .interrupted:
            mediaHost.flushPlaybackImmediately()
            turnState = forceListen ? .forceListen : .listening

        case .suspended(let kv):
            if let kv { latestKv = kv }
            lifecycle = .paused
            turnState = .paused

        case .resumed(let kv, let bytes):
            if let kv { latestKv = kv }
            if let bytes { footprint.helperBytes = bytes }

        case .closed(let summary, let bytes):
            if let summary { lastSummary = summary }
            if let bytes { footprint.helperBytes = bytes }
            lifecycle = .ended

        case .faulted(let quarantined, let reason):
            // Invariant I2: faults never switch `place`.
            mediaHost.stopAudioCapture()
            mediaHost.flushPlaybackImmediately()
            if isLiveNonEnded {
                lifecycle = .ended
            }
            if quarantined {
                bundleState = .quarantined(reason: reason, waitingForReap: true)
                turnState = .restarting
            } else {
                bundleState = .failed(reason: reason)
            }

        case .processReaped:
            if case .quarantined(let reason, _) = bundleState {
                bundleState = .failed(reason: reason)
            }
        }
    }
}
