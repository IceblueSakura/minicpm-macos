import Foundation
import MiniCPMDuplexCore
import OSLog

public enum LocalModelImportValidation: Sendable, Equatable {
    case omni(directoryURL: URL, validation: OmniModelDirectoryValidation)
    case specialist(TurnBasedSpecialistAdapter.TurnBasedModelValidation)
}

/// App-layer runtime contract for validating and importing local Omni and turn-based specialist
/// model directories/files without coupling `MacDesktopActions` to concrete adapter types.
@MainActor
public protocol ModelImportRuntime: AssistantRuntime {
    func validateOmniModelDirectory(_ url: URL) throws -> OmniModelDirectoryValidation
    func validateLocalModelImport(_ url: URL) throws -> LocalModelImportValidation
    func stageOmniBundleOverride(_ request: BundleLoadRequest?)
    func registeredSpecialistWeights(forProfileID profileID: String) -> TurnBasedSpecialistAdapter.SpecialistWeightLocation?
    func registerSpecialistWeights(_ validation: TurnBasedSpecialistAdapter.TurnBasedModelValidation)
    func restoreSpecialistWeights(_ location: TurnBasedSpecialistAdapter.SpecialistWeightLocation?, forProfileID profileID: String)
    func unregisterSpecialistWeights(forProfileID profileID: String)
    func resolveSpecialistWeights(for profile: ModelProfile) -> TurnBasedSpecialistAdapter.SpecialistWeightLocation?
    func hasResolvableSpecialistWeights(for profile: ModelProfile) -> Bool
}

public extension ModelImportRuntime {
    func validateOmniModelDirectory(_ url: URL) throws -> OmniModelDirectoryValidation {
        try OmniDuplexAdapter.validateOmniDirectory(url)
    }

    func validateLocalModelImport(_ url: URL) throws -> LocalModelImportValidation {
        .omni(directoryURL: url.standardizedFileURL, validation: try validateOmniModelDirectory(url))
    }

    func stageOmniBundleOverride(_ request: BundleLoadRequest?) {
        request?.directoryURL.stopAccessingSecurityScopedResource()
    }
    func registeredSpecialistWeights(forProfileID profileID: String) -> TurnBasedSpecialistAdapter.SpecialistWeightLocation? { nil }
    func registerSpecialistWeights(_ validation: TurnBasedSpecialistAdapter.TurnBasedModelValidation) {}
    func restoreSpecialistWeights(_ location: TurnBasedSpecialistAdapter.SpecialistWeightLocation?, forProfileID profileID: String) {}
    func unregisterSpecialistWeights(forProfileID profileID: String) {}
    func resolveSpecialistWeights(for profile: ModelProfile) -> TurnBasedSpecialistAdapter.SpecialistWeightLocation? { nil }
    func hasResolvableSpecialistWeights(for profile: ModelProfile) -> Bool { false }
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
    public var omniBundleRequestProvider: (@MainActor () -> BundleLoadRequest?)?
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
    private var omniDirectoryURL: URL?
    private var pendingOmniDirectoryURL: URL?
    private var pendingOmniImportOverride: BundleLoadRequest?
    private var activeProfile: ModelProfile = ModelCatalog.omni45
    private var suppressingIntermediateTurnBasedUnload = false
    private var suppressingIntermediateOmniUnload = false
    private var isDispatchingCoResidentSpecialist = false
    private var isAwaitingOmniLoad = false
    private var earlyOmniLoadError: (any Error)?
    private var pendingOmniReadyContinuation: CheckedContinuation<Void, any Error>?

    public init(
        omni: OmniDuplexAdapter = OmniDuplexAdapter(),
        turnBased: TurnBasedSpecialistAdapter = TurnBasedSpecialistAdapter()
    ) {
        self.omni = omni
        self.turnBased = turnBased
        wireChildCallbacks()
    }

    // MARK: - ModelImportRuntime

    public func validateLocalModelImport(_ url: URL) throws -> LocalModelImportValidation {
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])

        if values?.isRegularFile == true {
            let filename = url.lastPathComponent
            if filename.hasPrefix("MiniCPM-o-4_5-") && url.pathExtension.lowercased() == "gguf" {
                let parentDir = url.deletingLastPathComponent().standardizedFileURL
                let omniValidation = try OmniDuplexAdapter.validateOmniDirectory(parentDir)
                return .omni(directoryURL: parentDir, validation: omniValidation)
            }
            return .specialist(try TurnBasedSpecialistAdapter.validateImportURL(url))
        }

        if let omniValidation = try? OmniDuplexAdapter.validateOmniDirectory(url) {
            return .omni(directoryURL: url.standardizedFileURL, validation: omniValidation)
        }

        // Preserve detailed missing-component Omni diagnostics if this directory contains an Omni main GGUF.
        if let entries = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles),
           entries.contains(where: { $0.lastPathComponent.hasPrefix("MiniCPM-o-4_5-") && $0.pathExtension.lowercased() == "gguf" }) {
            let omniValidation = try OmniDuplexAdapter.validateOmniDirectory(url)
            return .omni(directoryURL: url.standardizedFileURL, validation: omniValidation)
        }

        return .specialist(try TurnBasedSpecialistAdapter.validateImportURL(url))
    }

    public func stageOmniBundleOverride(_ request: BundleLoadRequest?) {
        if let previous = pendingOmniImportOverride {
            previous.directoryURL.stopAccessingSecurityScopedResource()
        }
        pendingOmniImportOverride = request
    }

    public func registeredSpecialistWeights(forProfileID profileID: String) -> TurnBasedSpecialistAdapter.SpecialistWeightLocation? {
        turnBased.registeredWeightLocation(forProfileID: profileID)
    }

    public func registerSpecialistWeights(_ validation: TurnBasedSpecialistAdapter.TurnBasedModelValidation) {
        turnBased.registerWeights(validation.location, forProfileID: validation.profile.id)
    }

    public func restoreSpecialistWeights(
        _ location: TurnBasedSpecialistAdapter.SpecialistWeightLocation?,
        forProfileID profileID: String
    ) {
        if let location {
            turnBased.registerWeights(location, forProfileID: profileID)
        } else {
            turnBased.unregisterWeights(forProfileID: profileID)
        }
    }

    public func unregisterSpecialistWeights(forProfileID profileID: String) {
        turnBased.unregisterWeights(forProfileID: profileID)
    }

    public func resolveSpecialistWeights(for profile: ModelProfile) -> TurnBasedSpecialistAdapter.SpecialistWeightLocation? {
        guard profile.family != .omniDuplex else { return nil }
        return turnBased.resolveWeights(for: profile)
    }

    public func hasResolvableSpecialistWeights(for profile: ModelProfile) -> Bool {
        resolveSpecialistWeights(for: profile) != nil
    }

    // MARK: - AssistantRuntime Routing

    public func loadBundle(_ request: BundleLoadRequest) async throws {
        let isOmniRequest = request.modelFilename.hasPrefix("MiniCPM-o-")
            || (try? OmniDuplexAdapter.validateOmniDirectory(request.directoryURL)) != nil
        if isOmniRequest {
            if isOmniLoaded {
                suppressingIntermediateOmniUnload = true
                defer { suppressingIntermediateOmniUnload = false }
                do {
                    try await omni.unloadBundle()
                } catch {
                    request.directoryURL.stopAccessingSecurityScopedResource()
                    throw error
                }
            }
            pendingOmniDirectoryURL = request.directoryURL.standardizedFileURL
            do {
                try await omni.loadBundle(request)
                activeProfile = ModelCatalog.omni45
            } catch {
                pendingOmniDirectoryURL = nil
                throw error
            }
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
        failPendingOmniLoad(OmniDuplexAdapter.AdapterError.commandRejected("unload_cancelled_load"))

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
        stageOmniBundleOverride(nil)
        failPendingOmniLoad(OmniDuplexAdapter.AdapterError.commandRejected("terminated"))
        await turnBased.abortAndTerminate()
        await omni.abortAndTerminate()
        isOmniLoaded = false
        omniModelName = nil
        omniDirectoryURL = nil
        pendingOmniDirectoryURL = nil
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

        if profile.family == .omniDuplex {
            let stagedOverride = pendingOmniImportOverride
            pendingOmniImportOverride = nil

            let needsReloadForOverride: Bool = {
                guard let override = stagedOverride else { return false }
                return !isOmniLoaded
                    || override.directoryURL.standardizedFileURL != omniDirectoryURL
                    || override.modelFilename != omniModelName
            }()

            // Keep co-resident Omni untouched when switching back without a new import override.
            if isOmniLoaded && !needsReloadForOverride {
                stagedOverride?.directoryURL.stopAccessingSecurityScopedResource()
                activeProfile = profile
                onEvent?(.bundleReady(
                    modelName: omniModelName ?? profile.displayName,
                    helperFootprintBytes: aggregatedFootprintBytes
                ))
                return
            }

            guard !isAwaitingOmniLoad, pendingOmniReadyContinuation == nil else {
                stagedOverride?.directoryURL.stopAccessingSecurityScopedResource()
                throw StoreActionRejection.invalidState
            }

            let request: BundleLoadRequest
            if let stagedOverride {
                request = stagedOverride
            } else if let resolved = omniBundleRequestProvider?() {
                request = resolved
            } else {
                throw OmniDuplexAdapter.AdapterError.invalidModelDirectory(
                    AppLS("尚未安装 MiniCPM-o 4.5。可在「设置 › 模型与运行」中下载。")
                )
            }

            if isOmniLoaded {
                suppressingIntermediateOmniUnload = true
                defer { suppressingIntermediateOmniUnload = false }
                do {
                    try await omni.unloadBundle()
                } catch {
                    request.directoryURL.stopAccessingSecurityScopedResource()
                    throw error
                }
            }

            isAwaitingOmniLoad = true
            earlyOmniLoadError = nil
            pendingOmniDirectoryURL = request.directoryURL.standardizedFileURL
            defer {
                isAwaitingOmniLoad = false
                earlyOmniLoadError = nil
                pendingOmniDirectoryURL = nil
            }
            try await omni.loadBundle(request)
            if let earlyError = earlyOmniLoadError {
                throw earlyError
            }
            if !isOmniLoaded {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    pendingOmniReadyContinuation = continuation
                }
            }
            activeProfile = profile
            return
        }

        // Load specialist in the independent TurnBased helper without unloading co-resident Omni.
        try await turnBased.selectModelProfile(profile)
        activeProfile = profile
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
        // Co-resident dispatch when MiniCPM-o 4.5 is active: route text/vision/OCR turns to the best
        // available TurnBased specialist without unloading co-resident Omni.
        let specialist = selectCoResidentSpecialist(for: request)
        try await dispatchSpecialistTurn(request, specialist: specialist)
    }

    private func selectCoResidentSpecialist(for request: TurnMessageRequest) -> ModelProfile {
        if !request.attachments.isEmpty {
            if let loaded = turnBased.loadedProfile, loaded.capabilities.contains(.turnBasedVisionDocs) {
                return loaded
            }
            let lower = request.prompt.lowercased()
            let wantsOCR = lower.contains("ocr")
                || request.prompt.contains("表格")
                || request.prompt.contains("票据")
                || request.prompt.contains("发票")
                || request.prompt.contains("扫描")
                || request.prompt.contains("公式")
                || request.prompt.contains("提取文字")
                || request.attachments.contains(where: { $0.kind == .document })
            let candidates = wantsOCR
                ? [ModelCatalog.ocr10, ModelCatalog.vision35B, ModelCatalog.vision1B]
                : [ModelCatalog.vision35B, ModelCatalog.vision1B, ModelCatalog.ocr10]
            return candidates.first(where: { turnBased.resolveWeights(for: $0) != nil }) ?? candidates[0]
        }

        if let loaded = turnBased.loadedProfile, loaded.capabilities.contains(.turnBasedText) {
            return loaded
        }
        let candidates = [ModelCatalog.text15B, ModelCatalog.vision35B, ModelCatalog.vision1B, ModelCatalog.ocr10]
        return candidates.first(where: { turnBased.resolveWeights(for: $0) != nil }) ?? ModelCatalog.text15B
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

    private var preservesCoResidentSpecialistOnOmniEvent: Bool {
        turnBased.isModelLoaded && (isAwaitingOmniLoad || activeProfile.family != .omniDuplex)
    }

    private func handleOmniEvent(_ event: RuntimeEvent) {
        switch event {
        case .bundleLoading(let stage, let progress):
            // Mirror handleTurnBasedEvent: never overwrite a loaded co-resident specialist's bundleState
            // while Omni is loading alongside it; allow progress through when Omni itself is active `loadModel`.
            if !preservesCoResidentSpecialistOnOmniEvent {
                onEvent?(.bundleLoading(stage: stage, progress: progress))
            }

        case .bundleReady(let name, let bytes):
            isOmniLoaded = true
            omniModelName = name
            if let pendingDir = pendingOmniDirectoryURL {
                omniDirectoryURL = pendingDir
                pendingOmniDirectoryURL = nil
            }
            omniFootprintBytes = bytes
            onEvent?(.bundleReady(modelName: name, helperFootprintBytes: aggregatedFootprintBytes))
            resumePendingOmniLoad()

        case .bundleUnloaded(let bytes):
            isOmniLoaded = false
            omniModelName = nil
            omniDirectoryURL = nil
            omniFootprintBytes = bytes
            if !suppressingIntermediateOmniUnload && !turnBased.isModelLoaded {
                onEvent?(.bundleUnloaded(helperFootprintBytes: aggregatedFootprintBytes))
            }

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

        case .commandRejected(let op, let reason):
            if op == "load_bundle" {
                let preserveSpecialist = preservesCoResidentSpecialistOnOmniEvent
                pendingOmniDirectoryURL = nil
                failPendingOmniLoad(OmniDuplexAdapter.AdapterError.commandRejected(reason))
                if !isOmniLoaded && preserveSpecialist {
                    // I6 process isolation: keep co-resident specialist loaded instead of transitioning store to .failed.
                    onEvent?(.commandRejected(op: "omni_helper", reason: reason))
                    return
                }
            }
            onEvent?(event)

        case .faulted(let quarantined, let reason):
            let preserveSpecialist = preservesCoResidentSpecialistOnOmniEvent
            isOmniLoaded = false
            omniModelName = nil
            omniDirectoryURL = nil
            pendingOmniDirectoryURL = nil
            omniFootprintBytes = nil
            failPendingOmniLoad(OmniDuplexAdapter.AdapterError.commandRejected(reason))
            if preserveSpecialist {
                // I6 process isolation: Omni helper failure must not tear down a co-resident loaded specialist.
                onEvent?(.commandRejected(op: "omni_helper", reason: reason))
            } else {
                onEvent?(.faulted(quarantined: quarantined, reason: reason))
            }

        case .processReaped:
            let preserveSpecialist = preservesCoResidentSpecialistOnOmniEvent
            isOmniLoaded = false
            omniModelName = nil
            omniDirectoryURL = nil
            pendingOmniDirectoryURL = nil
            omniFootprintBytes = nil
            failPendingOmniLoad(OmniDuplexAdapter.AdapterError.commandRejected("helper_exited"))
            if !preserveSpecialist {
                onEvent?(.processReaped)
            }

        default:
            onEvent?(event)
        }
    }

    private func resumePendingOmniLoad() {
        guard let continuation = pendingOmniReadyContinuation else { return }
        pendingOmniReadyContinuation = nil
        continuation.resume(returning: ())
    }

    private func failPendingOmniLoad(_ error: any Error) {
        if let continuation = pendingOmniReadyContinuation {
            pendingOmniReadyContinuation = nil
            continuation.resume(throwing: error)
        } else if isAwaitingOmniLoad && earlyOmniLoadError == nil {
            earlyOmniLoadError = error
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
