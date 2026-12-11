import Foundation
import MiniCPMDuplexCore
import OSLog

/// App-layer runtime contract for validating and importing local Omni model directories without
/// coupling `MacDesktopActions` to a concrete `OmniDuplexAdapter` type.
@MainActor
public protocol ModelImportRuntime: AssistantRuntime {
    func validateOmniModelDirectory(_ url: URL) throws -> OmniModelDirectoryValidation
}

public extension ModelImportRuntime {
    func validateOmniModelDirectory(_ url: URL) throws -> OmniModelDirectoryValidation {
        try OmniDuplexAdapter.validateOmniDirectory(url)
    }
}

extension OmniDuplexAdapter: ModelImportRuntime {}

/// Co-resident dual-engine runtime router for 32 GiB+ Apple Silicon Macs:
/// - Keeps `OmniDuplexAdapter` (`omni-duplex-helper`) alive for live full-duplex voice/vision.
/// - Dispatches LES specialist turns (`MiniCPM5`, `MiniCPM-V 4.7`, `MiniCPM-OCR 1.0`) to
///   `TurnBasedSpecialistAdapter` (`sidelamp-turnbased-helper`) without unloading co-resident Omni.
/// - Enforces `I4` drain fences on destructive swaps/unloads and aggregates real Mach `phys_footprint`s.
@MainActor
public final class DualEngineRuntimeRouter: ModelImportRuntime {
    public let supportsCoResidentSpecialists: Bool = true
    public let omni: OmniDuplexAdapter
    public let turnBased: TurnBasedSpecialistAdapter

    public var onEvent: (@MainActor (RuntimeEvent) -> Void)?
    public var onSystemPressureChanged: (@MainActor (PressureLevel) -> Void)? {
        get { omni.onSystemPressureChanged }
        set { omni.onSystemPressureChanged = newValue }
    }

    public private(set) var omniFootprintBytes: UInt64?
    public private(set) var turnBasedFootprintBytes: UInt64?
    public private(set) var isOmniLoaded: Bool = false

    /// Real combined physical footprint across active helper processes; `nil` when neither reports a measurement.
    public var aggregatedFootprintBytes: UInt64? {
        switch (omniFootprintBytes, turnBasedFootprintBytes) {
        case (nil, nil):
            return nil
        case (let a?, nil):
            return a
        case (nil, let b?):
            return b
        case (let a?, let b?):
            let (sum, overflow) = a.addingReportingOverflow(b)
            return overflow ? .max : sum
        }
    }

    public var capabilities: Set<RuntimeCapability> {
        omni.capabilities.union(turnBased.capabilities)
    }

    private let log = Logger(subsystem: "MiniCPM", category: "DualEngineRuntimeRouter")
    private var omniModelName: String?
    private var activeProfile: ModelProfile = ModelCatalog.omni45
    private var suppressingIntermediateTurnBasedUnload = false
    private var isDispatchingCoResidentSpecialist = false

    public init(
        omni: OmniDuplexAdapter = OmniDuplexAdapter(),
        turnBased: TurnBasedSpecialistAdapter = TurnBasedSpecialistAdapter()
    ) {
        self.omni = omni
        self.turnBased = turnBased
        wireChildCallbacks()
    }

    // MARK: - AssistantRuntime Routing

    public func loadBundle(_ request: BundleLoadRequest) async throws {
        let isOmniRequest = request.modelFilename.hasPrefix("MiniCPM-o-")
            || (try? OmniDuplexAdapter.validateOmniDirectory(request.directoryURL)) != nil
        if isOmniRequest {
            try await omni.loadBundle(request)
            activeProfile = ModelCatalog.omni45
        } else {
            // I4: drain any active specialist turn before swapping turn-based weights.
            await turnBased.cancelTurnGeneration()
            try await turnBased.loadBundle(request)
            if let profile = turnBased.loadedProfile {
                activeProfile = profile
            }
        }
    }

    public func unloadBundle() async throws {
        // I4: always drain any in-flight specialist generation before destructive unload.
        await turnBased.cancelTurnGeneration()

        let hadOmni = isOmniLoaded
        let hadTurnBased = turnBased.isModelLoaded

        if hadOmni && hadTurnBased {
            suppressingIntermediateTurnBasedUnload = true
            defer { suppressingIntermediateTurnBasedUnload = false }
            do {
                try await turnBased.unloadBundle()
            } catch {
                log.error("TurnBased unload failed during dual-engine unload: \(error.localizedDescription, privacy: .public)")
            }
            try await omni.unloadBundle()
        } else if hadOmni {
            try await omni.unloadBundle()
        } else if hadTurnBased {
            try await turnBased.unloadBundle()
        } else {
            onEvent?(.bundleUnloaded(helperFootprintBytes: aggregatedFootprintBytes))
        }
    }

    public func startLiveSession(_ request: SessionStartRequest) async throws {
        try await omni.startLiveSession(request)
    }

    public func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        try await omni.pushAudioUnit(pcm16k, imageJPEG: imageJPEG, forceListen: forceListen)
    }

    public func pushMediaUnit(
        pcm16k: Data?,
        imageJPEG: Data?,
        maxSliceNums: Int,
        userText: String?,
        forceListen: Bool
    ) async throws {
        try await omni.pushMediaUnit(
            pcm16k: pcm16k,
            imageJPEG: imageJPEG,
            maxSliceNums: maxSliceNums,
            userText: userText,
            forceListen: forceListen
        )
    }

    public func setVoice(_ profile: VoiceProfileRequest) async throws {
        try await omni.setVoice(profile)
    }

    public func interrupt() async throws {
        try await omni.interrupt()
    }

    public func setForceListen(_ enabled: Bool) async throws {
        try await omni.setForceListen(enabled)
    }

    public func updateLiveParams(listenProbScale: Double) async throws {
        try await omni.updateLiveParams(listenProbScale: listenProbScale)
    }

    public func suspend() async throws {
        try await omni.suspend()
    }

    public func resume() async throws {
        try await omni.resume()
    }

    public func finish() async throws {
        try await omni.finish()
    }

    public func abortAndTerminate() async {
        await turnBased.abortAndTerminate()
        await omni.abortAndTerminate()
        isOmniLoaded = false
        omniModelName = nil
        omniFootprintBytes = nil
        turnBasedFootprintBytes = nil
    }

    public func ackPlayback(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) async throws {
        try await omni.ackPlayback(unitSeq: unitSeq, epoch: epoch, playedFrames: playedFrames)
    }

    public func setVisionEnabled(_ enabled: Bool) async throws {
        try await omni.setVisionEnabled(enabled)
    }

    public func setVisionTier(_ tier: VisionTier, stride: Int?) async throws {
        try await omni.setVisionTier(tier, stride: stride)
    }

    public func setVisionPolicy(_ policy: VisionPolicyConfig) async throws {
        try await omni.setVisionPolicy(policy)
    }

    public func setPressure(_ level: PressureLevel) async throws {
        try await omni.setPressure(level)
        try await turnBased.setPressure(level)
    }

    public func selectModelProfile(_ profile: ModelProfile) async throws {
        // I4 drain fence before switching active profile.
        await turnBased.cancelTurnGeneration()
        activeProfile = profile

        if profile.family == .omniDuplex {
            // Keep co-resident Omni untouched; surface readiness immediately if already loaded.
            if isOmniLoaded {
                onEvent?(.bundleReady(
                    modelName: omniModelName ?? profile.displayName,
                    helperFootprintBytes: aggregatedFootprintBytes
                ))
            }
            return
        }

        // Load specialist in the independent TurnBased helper without unloading co-resident Omni.
        try await turnBased.selectModelProfile(profile)
    }

    public func sendTurnMessage(_ request: TurnMessageRequest) async throws {
        if let profile = ModelCatalog.all.first(where: { $0.id == request.modelID }), profile.family != .omniDuplex {
            try await dispatchSpecialistTurn(request, specialist: profile)
            return
        }
        if activeProfile.family != .omniDuplex {
            try await dispatchSpecialistTurn(request, specialist: activeProfile)
            return
        }
        throw StoreActionRejection.capabilityUnavailable(.turnBasedText)
    }

    public func dispatchSpecialistTurn(_ request: TurnMessageRequest, specialist: ModelProfile) async throws {
        guard specialist.family != .omniDuplex else {
            throw StoreActionRejection.capabilityUnavailable(.turnBasedText)
        }
        // Co-resident dispatch: never unloads Omni; drains any prior turn on TurnBased (I4).
        if turnBased.isGenerating {
            await turnBased.cancelTurnGeneration()
        }
        let preserveOmniDisplay = isOmniLoaded && activeProfile.family == .omniDuplex
        isDispatchingCoResidentSpecialist = preserveOmniDisplay
        defer { isDispatchingCoResidentSpecialist = false }
        try await turnBased.dispatchSpecialistTurn(request, specialist: specialist)
    }

    public func cancelTurnGeneration() async {
        await turnBased.cancelTurnGeneration()
    }

    // MARK: - Child Event Aggregation & Fault Isolation (I6)

    private func wireChildCallbacks() {
        omni.onEvent = { [weak self] event in
            self?.handleOmniEvent(event)
        }
        turnBased.onEvent = { [weak self] event in
            self?.handleTurnBasedEvent(event)
        }
    }

    private func handleOmniEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleReady(let name, let bytes):
            isOmniLoaded = true
            omniModelName = name
            omniFootprintBytes = bytes
            onEvent?(.bundleReady(modelName: name, helperFootprintBytes: aggregatedFootprintBytes))

        case .bundleUnloaded(let bytes):
            isOmniLoaded = false
            omniModelName = nil
            omniFootprintBytes = bytes
            onEvent?(.bundleUnloaded(helperFootprintBytes: aggregatedFootprintBytes))

        case .sessionReady(let id, let kv, let bytes, let epoch):
            if let bytes { omniFootprintBytes = bytes }
            onEvent?(.sessionReady(sessionID: id, kv: kv, helperFootprintBytes: aggregatedFootprintBytes, epoch: epoch))

        case .unitMetrics(let metrics, let bytes, let seq, let epoch):
            if let bytes { omniFootprintBytes = bytes }
            onEvent?(.unitMetrics(metrics, helperFootprintBytes: aggregatedFootprintBytes, unitSeq: seq, epoch: epoch))

        case .visionState(let state, let bytes):
            if let bytes { omniFootprintBytes = bytes }
            onEvent?(.visionState(state, footprintBytes: aggregatedFootprintBytes))

        case .voiceState(let state, let bytes):
            if let bytes { omniFootprintBytes = bytes }
            onEvent?(.voiceState(state, footprintBytes: aggregatedFootprintBytes))

        case .resumed(let kv, let bytes, let epoch):
            if let bytes { omniFootprintBytes = bytes }
            onEvent?(.resumed(kv: kv, helperFootprintBytes: aggregatedFootprintBytes, epoch: epoch))

        case .closed(let id, let summary, let bytes):
            if let bytes { omniFootprintBytes = bytes }
            onEvent?(.closed(sessionID: id, summary: summary, helperFootprintBytes: aggregatedFootprintBytes))

        case .faulted(let quarantined, let reason):
            isOmniLoaded = false
            omniModelName = nil
            omniFootprintBytes = nil
            onEvent?(.faulted(quarantined: quarantined, reason: reason))

        case .processReaped:
            isOmniLoaded = false
            omniModelName = nil
            omniFootprintBytes = nil
            onEvent?(.processReaped)

        default:
            onEvent?(event)
        }
    }

    private func handleTurnBasedEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading(let stage, let progress):
            // Avoid overwriting Omni's loaded bundle banner when loading a specialist co-residually.
            if !isOmniLoaded {
                onEvent?(.bundleLoading(stage: stage, progress: progress))
            }

        case .bundleReady(let name, let bytes):
            turnBasedFootprintBytes = bytes
            // Suppress forwarding during co-resident specialist dispatch so live Omni's
            // bundleState and telemetry.latestKv are never wiped mid-call.
            if !(isDispatchingCoResidentSpecialist && isOmniLoaded) {
                onEvent?(.bundleReady(modelName: name, helperFootprintBytes: aggregatedFootprintBytes))
            }

        case .bundleUnloaded(let bytes):
            turnBasedFootprintBytes = bytes
            if !suppressingIntermediateTurnBasedUnload && !isOmniLoaded {
                onEvent?(.bundleUnloaded(helperFootprintBytes: aggregatedFootprintBytes))
            }

        case .turnCompleted(let messageID, let metrics, let bytes):
            turnBasedFootprintBytes = bytes
            onEvent?(.turnCompleted(messageID: messageID, metrics: metrics, footprintBytes: aggregatedFootprintBytes))

        case .faulted(let quarantined, let reason):
            turnBasedFootprintBytes = nil
            if isOmniLoaded {
                // I6 process isolation: specialist helper crash must not tear down co-resident Omni.
                onEvent?(.commandRejected(op: "turnbased_helper", reason: reason))
            } else {
                onEvent?(.faulted(quarantined: quarantined, reason: reason))
            }

        case .processReaped:
            turnBasedFootprintBytes = nil
            if !isOmniLoaded {
                onEvent?(.processReaped)
            }

        case .turnTextDelta, .specialistDispatchUpdated, .actionTraceAppended, .commandRejected:
            onEvent?(event)

        default:
            break
        }
    }
}
