import Foundation
import MiniCPMDuplexCore
import OSLog

/// Bridges OpenBMB turn-based & LES specialist profiles (`MiniCPM5`, `MiniCPM-V 4.7`, `MiniCPM-OCR 1.0`)
/// to `TurnBasedHelperHost`, emitting `RuntimeEvent` deltas, `SpecialistDispatchStep` updates,
/// OCR numeric confidence trace notices, and honest Mach `phys_footprint` telemetry.
@MainActor
public final class TurnBasedSpecialistAdapter: AssistantRuntime {
    public struct SpecialistWeightLocation: Sendable, Equatable {
        public let modelURL: URL
        public let mmprojURL: URL?

        public init(modelURL: URL, mmprojURL: URL? = nil) {
            self.modelURL = modelURL
            self.mmprojURL = mmprojURL
        }
    }

    public struct TurnBasedModelValidation: Sendable, Equatable {
        public let profile: ModelProfile
        public let directoryURL: URL
        public let modelURL: URL
        public let mmprojURL: URL?

        public var modelFilename: String { modelURL.lastPathComponent }
        public var mmprojFilename: String? { mmprojURL?.lastPathComponent }
        public var location: SpecialistWeightLocation {
            SpecialistWeightLocation(modelURL: modelURL, mmprojURL: mmprojURL)
        }
    }

    public enum AdapterError: LocalizedError {
        case missingHelperExecutable
        case unsupportedProfile(String)
        case missingSpecialistWeights(String)
        case invalidModelDirectory(String)
        case commandRejected(String)

        public var errorDescription: String? {
            switch self {
            case .missingHelperExecutable:
                AppLS("应用缺少专才模型服务组件（sidelamp-turnbased-helper），请重新构建或安装完整应用。")
            case .unsupportedProfile(let name):
                AppLS("单工专才引擎不支持加载 \(name)。")
            case .missingSpecialistWeights(let name):
                AppLS("未找到 \(name) 的模型文件。可在「设置 › 模型与运行」中下载。")
            case .invalidModelDirectory(let reason):
                AppLS("无法识别专才模型目录：\(reason)")
            case .commandRejected(let reason):
                RuntimeCopy.faultReason(reason)
            }
        }
    }

    private struct ActiveTurnContext {
        let requestID: String
        let messageID: UUID
        let specialist: ModelProfile
        let stepID: UUID
        let taskDescription: String
        let startedAt: Date
        let recordOCRConfidence: Bool
    }

    public typealias WeightResolver = @MainActor (ModelProfile) -> SpecialistWeightLocation?
    public typealias AttachmentDataProvider = @MainActor (TurnAttachment) -> Data?
    public typealias AttachmentURLProvider = @MainActor (TurnAttachment) -> URL?
    public typealias TuningParamsProvider = @MainActor () -> DuplexTuningParams

    public var onEvent: (@MainActor (RuntimeEvent) -> Void)?
    public var weightResolver: WeightResolver?
    public var attachmentDataProvider: AttachmentDataProvider?
    public var attachmentURLProvider: AttachmentURLProvider?
    public var tuningParamsProvider: TuningParamsProvider?
    public var executableURLProvider: (@MainActor () -> URL?) = { TurnBasedHelperHost.defaultExecutableURL() }

    public private(set) var loadedProfile: ModelProfile?
    public private(set) var loadedLocation: SpecialistWeightLocation?
    public private(set) var lastFootprintBytes: UInt64?
    public private(set) var lastFootprintBeforeParkBytes: UInt64?
    public private(set) var lastFootprintAfterParkBytes: UInt64?
    public private(set) var lastLESActive: Bool = false

    public var isModelLoaded: Bool { loadedProfile != nil && loadedLocation != nil }
    public var isGenerating: Bool { activeTurn != nil }

    /// Engine-level capabilities stay constant regardless of which specialist is currently loaded,
    /// because `TurnBasedSpecialistAdapter` can swap between text, vision, and OCR specialists on demand.
    public var capabilities: Set<RuntimeCapability> {
        [.turnBasedText, .turnBasedVisionDocs, .localDirectoryImport]
    }

    private let log = Logger(subsystem: "MiniCPM", category: "TurnBasedSpecialistAdapter")
    private lazy var host = TurnBasedHelperHost { [weak self] event in self?.handleHostEvent(event) }
    private var registeredWeights: [String: SpecialistWeightLocation] = [:]
    private var pendingStartupLoad: (request: TurnBasedHelperHost.LoadModelRequest, profile: ModelProfile, location: SpecialistWeightLocation)?
    private var pendingLoadContinuation: CheckedContinuation<Void, any Error>?
    private var pendingUnloadContinuation: CheckedContinuation<Void, any Error>?
    private var pendingCancelContinuations: [CheckedContinuation<Void, Never>] = []
    private var activeTurn: ActiveTurnContext?
    private var defaultNCtx: Int = 8192
    private var defaultNGpuLayers: Int = -1

    public init() {}

    public func registeredWeightLocation(forProfileID profileID: String) -> SpecialistWeightLocation? {
        registeredWeights[profileID]
    }

    public func registerWeights(_ location: SpecialistWeightLocation, forProfileID profileID: String) {
        registeredWeights[profileID] = location
    }

    public func unregisterWeights(forProfileID profileID: String) {
        registeredWeights.removeValue(forKey: profileID)
    }

    /// Validates a user-selected directory or standalone `.gguf` file for turn-based specialists
    /// (`MiniCPM5`, `MiniCPM-V 4.7`, `MiniCPM-OCR 1.0`).
    public static func validateImportURL(_ url: URL) throws -> TurnBasedModelValidation {
        let manager = FileManager.default
        func isReadableGGUF(_ candidate: URL) -> Bool {
            candidate.pathExtension.lowercased() == "gguf"
                && (try? candidate.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                && manager.isReadableFile(atPath: candidate.path)
        }

        guard url.isFileURL else {
            throw AdapterError.invalidModelDirectory(AppLS("请选择本机可读的模型文件夹或 .gguf 文件。"))
        }
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])

        if values?.isRegularFile == true {
            guard isReadableGGUF(url) else {
                throw AdapterError.invalidModelDirectory(AppLS("请选择可读的 .gguf 模型文件或包含模型的文件夹。"))
            }
            let lower = url.lastPathComponent.lowercased()
            if lower.hasPrefix("mmproj") || lower.hasPrefix("dspark-") {
                throw AdapterError.invalidModelDirectory(AppLS("请选择主模型 .gguf 文件或完整模型目录，而非 mmproj 辅助文件。"))
            }
            if lower.contains("sala") {
                throw AdapterError.unsupportedProfile(ModelCatalog.sala9B.displayName)
            }
            let parentDir = url.deletingLastPathComponent().standardizedFileURL
            let siblingEntries = (try? manager.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let mmprojCandidates = siblingEntries
                .filter { isReadableGGUF($0) && $0.lastPathComponent.lowercased().hasPrefix("mmproj") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let profile = inferProfile(fromFilename: url.lastPathComponent, hasVision: !mmprojCandidates.isEmpty)
            let selectedMMProj = pickMMProj(from: mmprojCandidates, for: profile)
            if (profile.family == .visionDocs || profile.family == .ocrDocs) && selectedMMProj == nil {
                throw AdapterError.invalidModelDirectory(AppLS("\(profile.displayName) 还需要同目录下的 mmproj*.gguf 视觉投影文件。"))
            }
            return TurnBasedModelValidation(
                profile: profile,
                directoryURL: parentDir,
                modelURL: url.standardizedFileURL,
                mmprojURL: selectedMMProj?.standardizedFileURL
            )
        }

        guard values?.isDirectory == true,
              let entries = try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            throw AdapterError.invalidModelDirectory(AppLS("请选择可读取的模型文件夹或 .gguf 文件。"))
        }
        let ggufs = entries.filter(isReadableGGUF).sorted { $0.lastPathComponent < $1.lastPathComponent }
        let mmprojCandidates = ggufs.filter { $0.lastPathComponent.lowercased().hasPrefix("mmproj") }
        let mainCandidates = ggufs.filter { candidate in
            let lower = candidate.lastPathComponent.lowercased()
            return !lower.hasPrefix("mmproj") && !lower.hasPrefix("dspark-") && !lower.hasPrefix("minicpm-o-4_5-")
        }
        guard !mainCandidates.isEmpty else {
            throw AdapterError.invalidModelDirectory(AppLS("目录中未找到可读的专才 .gguf 主模型文件。"))
        }
        let selectedMain: URL = {
            if let les = mainCandidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("-LES.") }) {
                return les
            }
            if let q3 = mainCandidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("q3") }) {
                return q3
            }
            if let q4 = mainCandidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("q4") }) {
                return q4
            }
            return mainCandidates[0]
        }()
        if selectedMain.lastPathComponent.lowercased().contains("sala") {
            throw AdapterError.unsupportedProfile(ModelCatalog.sala9B.displayName)
        }
        let profile = inferProfile(fromFilename: selectedMain.lastPathComponent, hasVision: !mmprojCandidates.isEmpty)
        let selectedMMProj = pickMMProj(from: mmprojCandidates, for: profile)
        if (profile.family == .visionDocs || profile.family == .ocrDocs) && selectedMMProj == nil {
            throw AdapterError.invalidModelDirectory(AppLS("\(profile.displayName) 目录缺少 mmproj*.gguf 视觉投影文件。"))
        }
        return TurnBasedModelValidation(
            profile: profile,
            directoryURL: url.standardizedFileURL,
            modelURL: selectedMain.standardizedFileURL,
            mmprojURL: selectedMMProj?.standardizedFileURL
        )
    }

    private static func pickMMProj(from candidates: [URL], for profile: ModelProfile) -> URL? {
        guard profile.family == .visionDocs || profile.family == .ocrDocs else { return nil }
        if profile.id == ModelCatalog.ocr10.id {
            return candidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("4x") })
                ?? candidates.first
        }
        return candidates.first(where: { !$0.lastPathComponent.localizedCaseInsensitiveContains("4x") })
            ?? candidates.first
    }

    public static func defaultTaskDescription(for profile: ModelProfile) -> String {
        switch profile.id {
        case ModelCatalog.vision35B.id, ModelCatalog.vision1B.id:
            AppLS("细看局部画面")
        case ModelCatalog.ocr10.id:
            AppLS("提取表格")
        case ModelCatalog.text15B.id:
            AppLS("深度思考")
        default:
            switch profile.family {
            case .visionDocs: AppLS("细看局部画面")
            case .ocrDocs: AppLS("提取表格")
            case .textCode: AppLS("深度思考")
            case .omniDuplex: AppLS("协助处理")
            }
        }
    }

    public static func discoverWeights(in directory: URL, for profile: ModelProfile) -> SpecialistWeightLocation? {
        let manager = FileManager.default
        func isReadableGGUF(_ url: URL) -> Bool {
            url.pathExtension.lowercased() == "gguf"
                && (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                && manager.isReadableFile(atPath: url.path)
        }

        guard let entries = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return nil
        }
        let ggufs = entries.filter(isReadableGGUF).sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !ggufs.isEmpty else { return nil }

        let mmprojCandidates = ggufs.filter { $0.lastPathComponent.lowercased().hasPrefix("mmproj") }
        let mainCandidates = ggufs.filter { url in
            let lower = url.lastPathComponent.lowercased()
            return !lower.hasPrefix("mmproj") && !lower.hasPrefix("dspark-")
        }
        guard !mainCandidates.isEmpty else { return nil }

        let selectedMain: URL = {
            if let les = mainCandidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("-LES.") }) {
                return les
            }
            if let q3 = mainCandidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("q3") }) {
                return q3
            }
            if let q4 = mainCandidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("q4") }) {
                return q4
            }
            return mainCandidates[0]
        }()

        let selectedMMProj: URL? = {
            guard profile.family == .visionDocs || profile.family == .ocrDocs else { return nil }
            if profile.id == ModelCatalog.ocr10.id {
                return mmprojCandidates.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("4x") })
                    ?? mmprojCandidates.first
            }
            return mmprojCandidates.first(where: { !$0.lastPathComponent.localizedCaseInsensitiveContains("4x") })
                ?? mmprojCandidates.first
        }()

        if (profile.family == .visionDocs || profile.family == .ocrDocs) && selectedMMProj == nil {
            return nil
        }
        return SpecialistWeightLocation(modelURL: selectedMain.standardizedFileURL, mmprojURL: selectedMMProj?.standardizedFileURL)
    }

    public func resolveWeights(for profile: ModelProfile) -> SpecialistWeightLocation? {
        if let explicit = registeredWeights[profile.id] {
            return explicit
        }
        if let resolved = weightResolver?(profile) {
            return resolved
        }
        if let managed = MacDesktopActions.managedModelDirectory(for: profile),
           let discovered = Self.discoverWeights(in: managed, for: profile) {
            return discovered
        }
        if let envRoot = ProcessInfo.processInfo.environment["SIDELAMP_MODELS_DIR"], !envRoot.isEmpty {
            let rootURL = URL(fileURLWithPath: envRoot, isDirectory: true)
            if let found = resolveInDeveloperModelsDirectory(rootURL, for: profile) {
                return found
            }
        }
        return nil
    }

    private func resolveInDeveloperModelsDirectory(_ root: URL, for profile: ModelProfile) -> SpecialistWeightLocation? {
        let fm = FileManager.default
        switch profile.id {
        case ModelCatalog.text15B.id:
            let direct = root.appendingPathComponent("LCO-MiniCPM5-15B-A2_5B-Q3_gud.gguf")
            if fm.isReadableFile(atPath: direct.path) {
                return SpecialistWeightLocation(modelURL: direct, mmprojURL: nil)
            }
            let dir = root.appendingPathComponent("MiniCPM5-15B-A2.5B", isDirectory: true)
            return Self.discoverWeights(in: dir, for: profile)
        case ModelCatalog.vision35B.id:
            let dir = root.appendingPathComponent("MiniCPM-V-4.7-35B-A3B-gguf", isDirectory: true)
            return Self.discoverWeights(in: dir, for: profile)
        case ModelCatalog.ocr10.id:
            let dir = root.appendingPathComponent("MiniCPM-OCR-1.0-gguf", isDirectory: true)
            return Self.discoverWeights(in: dir, for: profile)
        default:
            let dir = root.appendingPathComponent(profile.id, isDirectory: true)
            return Self.discoverWeights(in: dir, for: profile)
        }
    }

    // MARK: - AssistantRuntime

    public func loadBundle(_ request: BundleLoadRequest) async throws {
        defer { request.directoryURL.stopAccessingSecurityScopedResource() }
        let manager = FileManager.default
        let modelURL = request.directoryURL.appendingPathComponent(request.modelFilename).standardizedFileURL
        guard manager.isReadableFile(atPath: modelURL.path) else {
            throw AdapterError.invalidModelDirectory(AppLS("找不到主模型文件：\(request.modelFilename)"))
        }
        let entries = (try? manager.contentsOfDirectory(at: request.directoryURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        let mmprojCandidates = entries
            .filter { candidate in
                candidate.pathExtension.lowercased() == "gguf"
                    && candidate.lastPathComponent.lowercased().hasPrefix("mmproj")
                    && (try? candidate.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    && manager.isReadableFile(atPath: candidate.path)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let inferredProfile = Self.inferProfile(fromFilename: request.modelFilename, hasVision: !mmprojCandidates.isEmpty)
        let mmprojURL = request.enableVision
            ? Self.pickMMProj(from: mmprojCandidates, for: inferredProfile)?.standardizedFileURL
            : nil
        defaultNCtx = max(2048, request.params.nCtx)
        defaultNGpuLayers = request.params.nGpuLayers
        try await loadSpecialist(
            profile: inferredProfile,
            location: SpecialistWeightLocation(modelURL: modelURL, mmprojURL: mmprojURL),
            nCtx: min(request.params.nCtx, inferredProfile.contextLengthMax),
            nGpuLayers: request.params.nGpuLayers
        )
    }

    public func unloadBundle() async throws {
        await cancelTurnGeneration()
        guard host.isRunning else {
            clearLoadedState()
            onEvent?(.bundleUnloaded(helperFootprintBytes: nil))
            return
        }
        guard pendingUnloadContinuation == nil else { throw StoreActionRejection.invalidState }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            do {
                try host.unloadModel()
                pendingUnloadContinuation = continuation
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    public func selectModelProfile(_ profile: ModelProfile) async throws {
        guard profile.family != .omniDuplex else {
            throw AdapterError.unsupportedProfile(profile.displayName)
        }
        await cancelTurnGeneration()
        guard let location = resolveWeights(for: profile) else {
            throw AdapterError.missingSpecialistWeights(profile.displayName)
        }
        if loadedProfile?.id == profile.id, loadedLocation == location, host.isRunning {
            onEvent?(.bundleReady(modelName: profile.displayName, helperFootprintBytes: lastFootprintBytes))
            return
        }
        let resolvedParams = tuningParamsProvider?()
        let effectiveNCtx = min(max(1024, resolvedParams?.nCtx ?? defaultNCtx), profile.contextLengthMax)
        let effectiveGpuLayers = resolvedParams?.nGpuLayers ?? defaultNGpuLayers
        try await loadSpecialist(
            profile: profile,
            location: location,
            nCtx: effectiveNCtx,
            nGpuLayers: effectiveGpuLayers
        )
    }

    public func sendTurnMessage(_ request: TurnMessageRequest) async throws {
        let targetProfile = ModelCatalog.all.first(where: { $0.id == request.modelID }) ?? loadedProfile
        guard let targetProfile, targetProfile.family != .omniDuplex else {
            throw StoreActionRejection.capabilityUnavailable(.turnBasedText)
        }
        try await dispatchSpecialistTurn(request, specialist: targetProfile)
    }

    public func dispatchSpecialistTurn(_ request: TurnMessageRequest, specialist: ModelProfile) async throws {
        guard specialist.family != .omniDuplex else {
            throw AdapterError.unsupportedProfile(specialist.displayName)
        }
        guard activeTurn == nil else {
            throw StoreActionRejection.invalidState
        }

        let taskDesc = Self.defaultTaskDescription(for: specialist)
        let stepID = UUID()
        let startedAt = Date.now

        if loadedProfile?.id != specialist.id || !host.isRunning {
            let preparingStep = SpecialistDispatchStep(
                id: stepID,
                modelID: specialist.id,
                modelDisplayName: Self.compactName(for: specialist),
                actionSummary: SpecialistDispatchStep.makeSummary(
                    modelDisplayName: Self.compactName(for: specialist),
                    taskDescription: taskDesc,
                    readiness: .preparing
                ),
                readiness: .preparing,
                iconName: specialist.family.symbolName,
                startedAt: startedAt
            )
            onEvent?(.specialistDispatchUpdated(messageID: request.messageID, step: preparingStep))

            do {
                try await selectModelProfile(specialist)
            } catch {
                let fallbackStep = SpecialistDispatchStep(
                    id: stepID,
                    modelID: specialist.id,
                    modelDisplayName: Self.compactName(for: specialist),
                    actionSummary: SpecialistDispatchStep.makeSummary(
                        modelDisplayName: Self.compactName(for: specialist),
                        taskDescription: taskDesc,
                        readiness: .fallback
                    ),
                    detail: error.localizedDescription,
                    readiness: .fallback,
                    iconName: specialist.family.symbolName,
                    startedAt: startedAt,
                    completedAt: .now
                )
                onEvent?(.specialistDispatchUpdated(messageID: request.messageID, step: fallbackStep))
                throw error
            }
        }

        let runningStep = SpecialistDispatchStep(
            id: stepID,
            modelID: specialist.id,
            modelDisplayName: Self.compactName(for: specialist),
            actionSummary: SpecialistDispatchStep.makeSummary(
                modelDisplayName: Self.compactName(for: specialist),
                taskDescription: taskDesc,
                readiness: .running
            ),
            readiness: .running,
            iconName: specialist.family.symbolName,
            startedAt: startedAt
        )
        onEvent?(.specialistDispatchUpdated(messageID: request.messageID, step: runningStep))

        var imagePaths: [String] = []
        var imagesBase64: [String] = []
        for attachment in request.attachments where attachment.kind == .image {
            if let data = attachmentDataProvider?(attachment) {
                imagesBase64.append(data.base64EncodedString())
            } else if let fileURL = attachmentURLProvider?(attachment), fileURL.isFileURL {
                imagePaths.append(fileURL.path)
            }
        }

        let historyEntries = request.history.compactMap { msg -> TurnBasedHelperHost.ChatHistoryEntry? in
            let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return TurnBasedHelperHost.ChatHistoryEntry(
                role: msg.role == .user ? "user" : "assistant",
                content: trimmed
            )
        }

        let recordOCR = (specialist.id == ModelCatalog.ocr10.id || specialist.family == .ocrDocs)
        let reqID = request.messageID.uuidString
        let turnContext = ActiveTurnContext(
            requestID: reqID,
            messageID: request.messageID,
            specialist: specialist,
            stepID: stepID,
            taskDescription: taskDesc,
            startedAt: startedAt,
            recordOCRConfidence: recordOCR
        )
        activeTurn = turnContext

        let wireRequest = TurnBasedHelperHost.GenerateTurnRequest(
            requestID: reqID,
            prompt: request.prompt,
            history: historyEntries,
            imagePaths: imagePaths,
            imagesBase64: imagesBase64,
            deepThinking: request.deepThinking,
            maxTokens: min(4096, max(512, request.nCtx / 2)),
            temperature: recordOCR ? 0.0 : nil,
            recordOCRConfidence: recordOCR
        )
        do {
            try host.generateTurn(wireRequest)
        } catch {
            activeTurn = nil
            let fallbackStep = SpecialistDispatchStep(
                id: stepID,
                modelID: specialist.id,
                modelDisplayName: Self.compactName(for: specialist),
                actionSummary: SpecialistDispatchStep.makeSummary(
                    modelDisplayName: Self.compactName(for: specialist),
                    taskDescription: taskDesc,
                    readiness: .fallback
                ),
                detail: error.localizedDescription,
                readiness: .fallback,
                iconName: specialist.family.symbolName,
                startedAt: startedAt,
                completedAt: .now
            )
            onEvent?(.specialistDispatchUpdated(messageID: request.messageID, step: fallbackStep))
            throw error
        }
    }

    public func cancelTurnGeneration() async {
        guard let turn = activeTurn else { return }
        if !host.isRunning {
            activeTurn = nil
            resumeCancelWaiters()
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pendingCancelContinuations.append(continuation)
            do {
                try host.cancelTurn(requestID: turn.requestID)
            } catch {
                activeTurn = nil
                resumeCancelWaiters()
            }
        }
    }

    public func abortAndTerminate() async {
        clearLoadedState()
        failPendingContinuations(AppLS("专才模型服务已停止。"))
        resumeCancelWaiters()
        host.terminate()
    }

    // Duplex-only methods are unsupported on the pure turn-based helper.
    public func startLiveSession(_ request: SessionStartRequest) async throws {
        throw StoreActionRejection.capabilityUnavailable(.liveVoice)
    }
    public func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        throw StoreActionRejection.capabilityUnavailable(.liveVoice)
    }
    public func interrupt() async throws {}
    public func setForceListen(_ enabled: Bool) async throws {}
    public func updateLiveParams(listenProbScale: Double) async throws {}
    public func suspend() async throws {}
    public func resume() async throws {}
    public func finish() async throws {}
    public func setPressure(_ level: PressureLevel) async throws {
        if level == .critical {
            await cancelTurnGeneration()
        }
    }

    // MARK: - Helper Supervision & Event Mapping

    private func loadSpecialist(
        profile: ModelProfile,
        location: SpecialistWeightLocation,
        nCtx: Int,
        nGpuLayers: Int
    ) async throws {
        guard pendingLoadContinuation == nil else { throw StoreActionRejection.invalidState }
        let loadRequest = TurnBasedHelperHost.LoadModelRequest(
            modelPath: location.modelURL,
            mmprojPath: location.mmprojURL,
            nCtx: max(1024, nCtx),
            nGpuLayers: nGpuLayers,
            enableLES: true,
            fNocache: "auto",
            thinkingKeep: true,
            requestID: UUID().uuidString
        )

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            pendingLoadContinuation = continuation
            if host.isRunning {
                do {
                    try host.loadModel(loadRequest)
                    pendingStartupLoad = (loadRequest, profile, location)
                } catch {
                    pendingLoadContinuation = nil
                    continuation.resume(throwing: error)
                }
            } else {
                guard let executable = executableURLProvider() else {
                    pendingLoadContinuation = nil
                    continuation.resume(throwing: AdapterError.missingHelperExecutable)
                    return
                }
                do {
                    pendingStartupLoad = (loadRequest, profile, location)
                    try host.launch(executable: executable, operationTimeout: 120)
                } catch {
                    pendingStartupLoad = nil
                    pendingLoadContinuation = nil
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func handleHostEvent(_ event: TurnBasedHelperHost.Event) {
        switch event {
        case .hello(_, _, let footprint, let startup):
            if let footprint { lastFootprintBytes = footprint }
            if startup, let pending = pendingStartupLoad {
                do {
                    try host.loadModel(pending.request)
                } catch {
                    pendingStartupLoad = nil
                    resumeLoad(throwing: error)
                }
            }

        case .loading(let stage, let progress, _):
            onEvent?(.bundleLoading(stage: stage, progress: progress))

        case .modelLoaded(let payload):
            let pending = pendingStartupLoad
            pendingStartupLoad = nil
            loadedProfile = pending?.profile ?? Self.inferProfile(
                fromFilename: URL(fileURLWithPath: payload.modelPath).lastPathComponent,
                hasVision: payload.hasMMProj
            )
            loadedLocation = pending?.location ?? SpecialistWeightLocation(
                modelURL: URL(fileURLWithPath: payload.modelPath),
                mmprojURL: nil
            )
            lastLESActive = payload.lesActive
            lastFootprintBytes = payload.footprintBytes
            let displayName = loadedProfile?.displayName ?? URL(fileURLWithPath: payload.modelPath).lastPathComponent
            onEvent?(.bundleReady(modelName: displayName, helperFootprintBytes: payload.footprintBytes))
            resumeLoad(returning: ())

        case .modelUnloaded(_, let footprint):
            clearLoadedState()
            lastFootprintBytes = footprint
            onEvent?(.bundleUnloaded(helperFootprintBytes: footprint))
            if let unload = pendingUnloadContinuation {
                pendingUnloadContinuation = nil
                unload.resume()
            }

        case .turnDelta(let requestID, let delta, let isThinking):
            guard let turn = activeTurn, turn.requestID == requestID else { return }
            onEvent?(.turnTextDelta(messageID: turn.messageID, delta: delta, isThinking: isThinking))

        case .turnCompleted(let payload):
            lastFootprintBeforeParkBytes = payload.footprintBeforeParkBytes
            lastFootprintAfterParkBytes = payload.footprintAfterParkBytes
            if let current = payload.footprintBytes ?? payload.footprintAfterParkBytes {
                lastFootprintBytes = current
            }
            guard let turn = activeTurn, turn.requestID == payload.requestID else {
                resumeCancelWaiters()
                return
            }
            activeTurn = nil
            resumeCancelWaiters()

            let measuredParts = [payload.prefillMs, payload.visionEncodeMs, payload.decodeMs].compactMap { $0 }
            let measuredDurationMs: Double? = measuredParts.isEmpty ? nil : measuredParts.reduce(0, +)
            let lowConfidenceSpans = payload.ocrNumericSpans.filter(\.lowConfidence)

            let stepDetail: String? = {
                guard turn.recordOCRConfidence, !lowConfidenceSpans.isEmpty else { return nil }
                let preview = lowConfidenceSpans.prefix(3).map { span in
                    String(format: "%@ (%.0f%%)", span.text, span.minProb * 100)
                }.joined(separator: "、")
                return AppLS("发现 \(lowConfidenceSpans.count) 处低把握数值建议核对：\(preview)")
            }()

            let readiness: SpecialistReadinessState = payload.cancelled ? .cancelled : .completed
            let compactName = Self.compactName(for: turn.specialist)
            let finalStep = SpecialistDispatchStep(
                id: turn.stepID,
                modelID: turn.specialist.id,
                modelDisplayName: compactName,
                actionSummary: SpecialistDispatchStep.makeSummary(
                    modelDisplayName: compactName,
                    taskDescription: turn.taskDescription,
                    readiness: readiness
                ),
                detail: stepDetail,
                readiness: readiness,
                durationMs: measuredDurationMs,
                iconName: turn.specialist.family.symbolName,
                startedAt: turn.startedAt,
                completedAt: .now
            )
            onEvent?(.specialistDispatchUpdated(messageID: turn.messageID, step: finalStep))

            if !payload.cancelled, turn.recordOCRConfidence, !lowConfidenceSpans.isEmpty {
                let detail = lowConfidenceSpans.prefix(5).map {
                    String(format: AppLS("%@（置信度 %.0f%%）"), $0.text, $0.minProb * 100)
                }.joined(separator: "；")
                let traceItem = ActionTraceItem(
                    kind: .specialistDispatch,
                    iconName: "exclamationmark.triangle",
                    label: AppLS("MiniCPM-OCR 低把握数值核对"),
                    detail: detail,
                    modelID: turn.specialist.id,
                    readiness: .completed,
                    durationMs: measuredDurationMs
                )
                onEvent?(.actionTraceAppended(messageID: turn.messageID, item: traceItem))
            }

            if !payload.cancelled {
                let metrics = TurnMetrics(
                    prefillMs: payload.prefillMs,
                    visionEncodeMs: payload.visionEncodeMs,
                    decodeMs: payload.decodeMs,
                    ttftMs: payload.ttftMs,
                    tokensPerSec: payload.tokensPerSec,
                    outputTokens: payload.outputTokens,
                    peakMemoryBytes: payload.peakFootprintBytes
                )
                onEvent?(.turnCompleted(
                    messageID: turn.messageID,
                    metrics: metrics,
                    footprintBytes: payload.footprintBytes ?? payload.footprintAfterParkBytes
                ))
            }

        case .cancelAcked(_, let footprint):
            if let footprint { lastFootprintBytes = footprint }

        case .status(let status):
            if let footprint = status.footprintBytes {
                lastFootprintBytes = footprint
            }
            lastLESActive = status.lesActive

        case .rejected(let op, let requestID, let reason, let footprint):
            if let footprint { lastFootprintBytes = footprint }
            switch op {
            case "load_model":
                pendingStartupLoad = nil
                resumeLoad(throwing: AdapterError.commandRejected(reason))
            case "unload_model":
                if let unload = pendingUnloadContinuation {
                    pendingUnloadContinuation = nil
                    unload.resume(throwing: AdapterError.commandRejected(reason))
                }
            case "generate_turn":
                if let turn = activeTurn, requestID == nil || turn.requestID == requestID {
                    activeTurn = nil
                    resumeCancelWaiters()
                    emitFallbackStep(for: turn, reason: reason, footprintBytes: lastFootprintBytes)
                }
            case "cancel_turn":
                activeTurn = nil
                resumeCancelWaiters()
            default:
                break
            }
            onEvent?(.commandRejected(op: op, reason: reason))

        case .bye(_, let footprint):
            if let footprint { lastFootprintBytes = footprint }

        case .reaped(_, let clean, let reason):
            let effectiveReason = reason ?? "turnbased_helper_exited"
            let inFlightTurn = activeTurn
            activeTurn = nil
            clearLoadedState()
            if let turn = inFlightTurn {
                emitFallbackStep(for: turn, reason: effectiveReason, footprintBytes: nil)
            }
            failPendingContinuations(effectiveReason)
            resumeCancelWaiters()
            if !clean {
                onEvent?(.faulted(quarantined: false, reason: effectiveReason))
            }
            onEvent?(.processReaped)

        case .unresponsive(let reason):
            let inFlightTurn = activeTurn
            activeTurn = nil
            clearLoadedState()
            if let turn = inFlightTurn {
                emitFallbackStep(for: turn, reason: reason, footprintBytes: nil)
            }
            failPendingContinuations(reason)
            resumeCancelWaiters()
            onEvent?(.faulted(quarantined: true, reason: reason))
        }
    }

    private func emitFallbackStep(for turn: ActiveTurnContext, reason: String, footprintBytes: UInt64?) {
        let compactName = Self.compactName(for: turn.specialist)
        let step = SpecialistDispatchStep(
            id: turn.stepID,
            modelID: turn.specialist.id,
            modelDisplayName: compactName,
            actionSummary: SpecialistDispatchStep.makeSummary(
                modelDisplayName: compactName,
                taskDescription: turn.taskDescription,
                readiness: .fallback
            ),
            detail: RuntimeCopy.faultReason(reason),
            readiness: .fallback,
            iconName: turn.specialist.family.symbolName,
            startedAt: turn.startedAt,
            completedAt: .now
        )
        onEvent?(.specialistDispatchUpdated(messageID: turn.messageID, step: step))
        // Un-wedge DuplexSessionStore.isGeneratingTurn / activeTurnID without padding unmeasured TurnMetrics with 0.
        onEvent?(.turnCompleted(messageID: turn.messageID, metrics: TurnMetrics(), footprintBytes: footprintBytes))
    }

    private func clearLoadedState() {
        loadedProfile = nil
        loadedLocation = nil
        pendingStartupLoad = nil
        lastFootprintBytes = nil
        lastFootprintBeforeParkBytes = nil
        lastFootprintAfterParkBytes = nil
        lastLESActive = false
    }

    private func resumeLoad(returning value: Void) {
        guard let continuation = pendingLoadContinuation else { return }
        pendingLoadContinuation = nil
        continuation.resume(returning: value)
    }

    private func resumeLoad(throwing error: any Error) {
        guard let continuation = pendingLoadContinuation else { return }
        pendingLoadContinuation = nil
        continuation.resume(throwing: error)
    }

    private func failPendingContinuations(_ reason: String) {
        let error = AdapterError.commandRejected(reason)
        resumeLoad(throwing: error)
        if let unload = pendingUnloadContinuation {
            pendingUnloadContinuation = nil
            unload.resume(throwing: error)
        }
    }

    private func resumeCancelWaiters() {
        let waiters = pendingCancelContinuations
        pendingCancelContinuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private static func compactName(for profile: ModelProfile) -> String {
        switch profile.id {
        case ModelCatalog.vision35B.id, ModelCatalog.vision1B.id: "MiniCPM-V 4.7"
        case ModelCatalog.ocr10.id: "MiniCPM-OCR"
        case ModelCatalog.text15B.id: "MiniCPM5"
        default: profile.displayName
        }
    }

    public static func inferProfile(fromFilename filename: String, hasVision: Bool) -> ModelProfile {
        let lower = filename.lowercased()
        if lower.contains("ocr") { return ModelCatalog.ocr10 }
        if lower.contains("35b") { return ModelCatalog.vision35B }
        if lower.contains("minicpm-v") {
            return lower.contains("1b") ? ModelCatalog.vision1B : ModelCatalog.vision35B
        }
        if hasVision { return ModelCatalog.vision1B }
        return ModelCatalog.text15B
    }
}
