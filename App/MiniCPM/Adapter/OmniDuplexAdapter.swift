import Foundation
import MiniCPMDuplexCore
import OmniSessionHost
import OSLog

public struct OmniModelDirectoryValidation: Sendable, Equatable {
    public let modelFilename: String
    public let hasVisionWeights: Bool
}

/// The only App boundary that imports the resident Helper's wire types.
@MainActor
public final class OmniDuplexAdapter: AssistantRuntime {
    public enum AdapterError: LocalizedError {
        case missingHelperExecutable, missingReferenceAudio, invalidTuning, invalidModelDirectory(String)
        case voiceSwitchFailed(String), commandRejected(String)

        public var errorDescription: String? {
            switch self {
            case .missingHelperExecutable: AppLS("应用缺少模型服务组件，请重新安装完整应用。")
            case .missingReferenceAudio: AppLS("应用缺少默认参考音色文件，请重新安装完整应用。")
            case .invalidTuning: AppLS("模型或会话参数超出支持范围，请恢复默认参数。")
            case .invalidModelDirectory(let reason): AppLS("无法导入模型目录：\(reason)")
            case .voiceSwitchFailed(let reason): AppLS("无法切换参考音色：\(reason)")
            case .commandRejected(let reason): RuntimeCopy.faultReason(reason)
            }
        }
    }

    private let baseCapabilities: Set<RuntimeCapability> = [.liveVoice, .duplexTextInject, .voiceCloning, .localDirectoryImport]
    private let visionCapabilities: Set<RuntimeCapability> = [.visionStillFrame, .screenSharing]
    public var capabilities: Set<RuntimeCapability> {
        loadedHasVisionWeights == false ? baseCapabilities : baseCapabilities.union(visionCapabilities)
    }
    public var onEvent: (@MainActor (RuntimeEvent) -> Void)?
    public var onSystemPressureChanged: (@MainActor (PressureLevel) -> Void)? {
        didSet {
            if pressureMonitor.currentLevel != .nominal {
                onSystemPressureChanged?(Self.mapPressure(pressureMonitor.currentLevel))
            }
        }
    }

    private lazy var host = ResidentHelperHost { [weak self] event in self?.handleHostEvent(event) }
    private lazy var pressureMonitor = SystemPressureMonitor { [weak self] level in
        guard let self else { return }
        if let onSystemPressureChanged {
            onSystemPressureChanged(Self.mapPressure(level))
        } else {
            forwardPressure(level)
        }
    }
    private enum BundleLoadSource {
        case directModelPath(URL)
        case securityScopedDirectory(bookmark: ResidentHelperHost.ModelDirectoryBookmark, filename: String)
    }

    private struct PendingBundleLoad {
        let source: BundleLoadSource
        let referenceAudio: URL
        let options: ResidentHelperHost.BundleLoadOptions
    }

    private static var isAppSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    private let log = Logger(subsystem: "MiniCPM", category: "OmniDuplexAdapter")
    private var acceptsSessionControls = false
    private var activeSessionID: String?
    private var pendingLoad: PendingBundleLoad?
    private var pendingHasVisionWeights: Bool?
    private var loadedHasVisionWeights: Bool?
    private var pendingVoice: (displayName: String, completion: CheckedContinuation<Void, any Error>)?
    private var pendingUnload: CheckedContinuation<Void, any Error>?
    private var pendingSuspend: CheckedContinuation<Void, any Error>?
    private var pendingResume: CheckedContinuation<Void, any Error>?
    private var pendingFinish: CheckedContinuation<Void, any Error>?
    private var activeModelName = "MiniCPM-o 4.5"

    public init() { _ = pressureMonitor }

    public static func validateOmniDirectory(_ url: URL) throws -> OmniModelDirectoryValidation {
        let manager = FileManager.default
        func isReadableFile(_ file: URL) -> Bool {
            (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                && manager.isReadableFile(atPath: file.path)
        }
        guard url.isFileURL, let files = try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            throw AdapterError.invalidModelDirectory(AppLS("请选择可读取的模型文件夹。"))
        }
        let models = files.filter { $0.lastPathComponent.hasPrefix("MiniCPM-o-4_5-") && $0.pathExtension == "gguf" && isReadableFile($0) }
        guard models.count == 1, let model = models.first else {
            throw AdapterError.invalidModelDirectory(AppLS("目录根部须有且仅有一份可读的 MiniCPM-o-4_5-*.gguf 主模型，请补齐文件或移走其他量化版本。"))
        }
        let required = ["audio/MiniCPM-o-4_5-audio-F16.gguf", "tts/MiniCPM-o-4_5-tts-F16.gguf", "tts/MiniCPM-o-4_5-projector-F16.gguf"]
            + ["encoder", "flow_matching", "flow_extra", "prompt_cache", "hifigan2"].map { "token2wav-gguf/\($0).gguf" }
        let missing = required.filter { !isReadableFile(url.appendingPathComponent($0)) }
        guard missing.isEmpty else {
            throw AdapterError.invalidModelDirectory(AppLS("请补齐以下缺失或不可读的组件：\(missing.joined(separator: "、"))。"))
        }
        let vision = url.appendingPathComponent("vision/MiniCPM-o-4_5-vision-F16.gguf")
        return OmniModelDirectoryValidation(modelFilename: model.lastPathComponent, hasVisionWeights: isReadableFile(vision))
    }

    public func loadBundle(_ request: BundleLoadRequest) async throws {
        // Release the App's security-scoped grant before launching/sending to the Helper.
        let (source, hasVisionWeights): (BundleLoadSource, Bool) = try {
            defer { request.directoryURL.stopAccessingSecurityScopedResource() }
            let validation = try Self.validateOmniDirectory(request.directoryURL)
            guard validation.modelFilename == request.modelFilename else {
                throw AdapterError.invalidModelDirectory(AppLS("主模型名称与请求不一致，请重新选择目录。"))
            }
            guard !request.enableVision || validation.hasVisionWeights else {
                throw AdapterError.invalidModelDirectory(AppLS("要启用视觉，请补齐 vision/MiniCPM-o-4_5-vision-F16.gguf。"))
            }
            if Self.isAppSandboxed {
                let bookmark = try ResidentHelperHost.ModelDirectoryBookmark(selectedDirectory: request.directoryURL)
                return (.securityScopedDirectory(bookmark: bookmark, filename: request.modelFilename),
                        validation.hasVisionWeights)
            }
            let modelURL = request.directoryURL.appendingPathComponent(request.modelFilename).standardizedFileURL
            return (.directModelPath(modelURL), validation.hasVisionWeights)
        }()
        guard let voice = Bundle.main.url(forResource: "default_ref_audio", withExtension: "wav") else { throw AdapterError.missingReferenceAudio }
        guard let ctx = Int32(exactly: request.params.nCtx), let gpu = Int32(exactly: request.params.nGpuLayers) else { throw AdapterError.invalidTuning }
        let options = ResidentHelperHost.BundleLoadOptions(nCtx: ctx, nGpuLayers: gpu, enableVision: request.enableVision)
        let load = PendingBundleLoad(source: source, referenceAudio: voice, options: options)
        pendingHasVisionWeights = hasVisionWeights
        if host.processID != nil {
            try sendLoadBundle(load)
        } else {
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/omni-duplex-helper")
            guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw AdapterError.missingHelperExecutable }
            try host.launch(executable: helper, log: .nullDevice, operationTimeout: 60)
            pendingLoad = load
        }
        activeModelName = request.modelFilename
    }

    private func sendLoadBundle(_ load: PendingBundleLoad) throws {
        switch load.source {
        case .directModelPath(let modelURL):
            try host.loadBundle(modelPath: modelURL, referenceAudio: load.referenceAudio, options: load.options)
        case .securityScopedDirectory(let bookmark, let filename):
            try host.loadBundle(modelDirectory: bookmark, modelFilename: filename, referenceAudio: load.referenceAudio, options: load.options)
        }
    }

    public func unloadBundle() async throws {
        guard pendingUnload == nil else { throw StoreActionRejection.invalidState }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            do {
                try host.unloadBundle()
                pendingUnload = completion
            } catch {
                completion.resume(throwing: error)
            }
        }
    }
    public static let defaultDuplexSystemPrompt = "Streaming Duplex Conversation! You are a helpful assistant."

    /// Preserves MiniCPM-o 4.5's required duplex system prefix when the user supplies custom persona text.
    /// Returns `nil` when empty so the Helper reuses its default prompt and cached system KV snapshot.
    public static func resolvedDuplexSystemPrompt(_ customPrompt: String) -> String? {
        let trimmed = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.localizedCaseInsensitiveContains("Streaming Duplex Conversation!") {
            return trimmed
        }
        return "\(defaultDuplexSystemPrompt)\n\(trimmed)"
    }

    public func startLiveSession(_ request: SessionStartRequest) async throws {
        let p = request.params
        guard let startup = Int32(exactly: p.startupListenUnits), let tokens = Int32(exactly: p.maxSpeakTokensPerChunk) else { throw AdapterError.invalidTuning }
        let resolvedPrompt = Self.resolvedDuplexSystemPrompt(request.systemPrompt)
        try host.createSession(.init(sessionId: request.sessionID, systemPrompt: resolvedPrompt,
            startupListen: startup, overlapEncode: p.overlapEncode, listenProbScale: p.listenProbScale,
            maxNewSpeakTokensPerChunk: tokens, llmTemperature: p.llmTemperature, ttsTemperature: p.ttsTemperature))
        activeSessionID = request.sessionID
    }

    public func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        try host.pushMedia(pcm16le: pcm16k, imageBytes: imageJPEG, forceListen: forceListen)
    }

    public func pushMediaUnit(pcm16k: Data?, imageJPEG: Data?, maxSliceNums: Int, userText: String?, forceListen: Bool) async throws {
        try host.pushUnit(pcm16le: pcm16k, imageBytes: imageJPEG, maxSliceNums: maxSliceNums, userText: userText, forceListen: forceListen)
    }

    public func setVoice(_ profile: VoiceProfileRequest) async throws {
        guard pendingVoice == nil else { throw StoreActionRejection.invalidState }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            do {
                try host.setVoice(.init(referenceAudio: profile.referenceAudioURL, promptCache: profile.promptCacheURL,
                                        promptBundleDirectory: profile.promptBundleDirectoryURL))
                pendingVoice = (profile.displayName, completion)
            } catch {
                completion.resume(throwing: error)
            }
        }
    }

    public func interrupt() async throws { try host.interrupt() }
    public func setForceListen(_ enabled: Bool) async throws { try host.setForceListen(enabled) }
    public func updateLiveParams(listenProbScale: Double) async throws { try host.updateRuntimeParams(.init(listenProbScale: listenProbScale)) }
    public func suspend() async throws {
        guard pendingSuspend == nil else { throw StoreActionRejection.invalidState }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            do {
                try host.suspend()
                pendingSuspend = completion
            } catch {
                completion.resume(throwing: error)
            }
        }
    }

    public func resume() async throws {
        guard pendingResume == nil else { throw StoreActionRejection.invalidState }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            do {
                try host.resume()
                pendingResume = completion
            } catch {
                completion.resume(throwing: error)
            }
        }
    }

    public func finish() async throws {
        guard pendingFinish == nil else { throw StoreActionRejection.invalidState }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, any Error>) in
            do {
                try host.finish()
                pendingFinish = completion
            } catch {
                completion.resume(throwing: error)
            }
        }
    }

    public func abortAndTerminate() async {
        acceptsSessionControls = false
        pendingLoad = nil
        pendingHasVisionWeights = nil
        loadedHasVisionWeights = nil
        failAllPendingContinuations(AppLS("模型服务已停止。"))
        host.terminate()
    }

    public func ackPlayback(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) async throws {
        try host.ackPlayback(unitSeq: unitSeq, epoch: epoch, playedFrames: playedFrames)
    }
    public func setVisionEnabled(_ enabled: Bool) async throws {
        if acceptsSessionControls { try await setVisionTier(enabled ? .full : .audioOnly, stride: nil) }
        else { try host.setVision(enabled: enabled) }
    }
    public func setVisionTier(_ tier: VisionTier, stride: Int?) async throws {
        try host.setVisionTier(Self.mapHostVisionTier(tier), stride: stride)
    }
    public func setVisionPolicy(_ p: VisionPolicyConfig) async throws {
        try host.setVisionPolicy(.init(autoThrottleWhileSpeaking: p.autoThrottleWhileSpeaking, throttledStride: p.throttledStride, idleUnloadUnits: p.idleUnloadUnits))
    }
    public func setPressure(_ level: PressureLevel) async throws {
        guard acceptsSessionControls else { return }
        try host.setPressure(Self.mapHostPressure(level))
    }
    private func forwardPressure(_ level: ResidentHelperHost.PressureLevel) {
        guard acceptsSessionControls else { return }
        do { try host.setPressure(level) }
        catch { log.error("Helper pressure update failed: \(error.localizedDescription, privacy: .public)") }
    }

    private func handleHostEvent(_ event: ResidentHelperHost.Event) {
        switch event {
        case .audio(let a): onEvent?(.audioPCM24k(unitSeq: a.unitSeq, epoch: a.epoch, data: a.pcm16le, final: a.final))
        case .reaped(_, let clean, let reason):
            pendingLoad = nil
            pendingHasVisionWeights = nil
            loadedHasVisionWeights = nil
            acceptsSessionControls = false
            failAllPendingContinuations(reason ?? AppLS("模型服务意外退出。"))
            if !clean { onEvent?(.faulted(quarantined: false, reason: reason ?? "helper_exited")) }
            onEvent?(.processReaped)
        case .unresponsive(let reason):
            pendingLoad = nil
            pendingHasVisionWeights = nil
            loadedHasVisionWeights = nil
            acceptsSessionControls = false
            failAllPendingContinuations(reason)
            onEvent?(.faulted(quarantined: true, reason: reason))
        case .control:
            if let detail = event.voiceDetail {
                let request = pendingVoice
                pendingVoice = nil
                let name = request?.displayName ?? URL(fileURLWithPath: detail.referenceAudioPath).lastPathComponent
                onEvent?(.voiceState(.init(displayName: name, referenceAudioPath: detail.referenceAudioPath,
                                           promptSource: detail.promptSource, lastTransitionMs: detail.transitionMs),
                                     footprintBytes: detail.footprintBytes))
                request?.completion.resume()
                return
            }
            guard let control = event.decodedControl else { return }
            handleControl(control, event: event)
        }
    }

    private func failPendingVoice(_ reason: String) {
        let request = pendingVoice
        pendingVoice = nil
        request?.completion.resume(throwing: AdapterError.voiceSwitchFailed(reason))
    }

    private func failAllPendingContinuations(_ reason: String) {
        activeSessionID = nil
        failPendingVoice(reason)
        let err = AdapterError.commandRejected(reason)
        if let c = pendingUnload { pendingUnload = nil; c.resume(throwing: err) }
        if let c = pendingSuspend { pendingSuspend = nil; c.resume(throwing: err) }
        if let c = pendingResume { pendingResume = nil; c.resume(throwing: err) }
        if let c = pendingFinish { pendingFinish = nil; c.resume(throwing: err) }
    }

    private func handleControl(_ control: ResidentHelperHost.ControlEvent, event: ResidentHelperHost.Event) {
        switch control {
        case .hello:
            guard let load = pendingLoad else { return }
            pendingLoad = nil
            do { try sendLoadBundle(load) }
            catch { onEvent?(.faulted(quarantined: false, reason: error.localizedDescription)) }
        case .bundleLoading(let stage, let progress): onEvent?(.bundleLoading(stage: stage, progress: progress))
        case .bundleReady(let bytes):
            loadedHasVisionWeights = pendingHasVisionWeights ?? true
            pendingHasVisionWeights = nil
            onEvent?(.bundleReady(modelName: activeModelName, helperFootprintBytes: bytes))
        case .bundleUnloaded(let bytes):
            loadedHasVisionWeights = nil
            pendingHasVisionWeights = nil
            onEvent?(.bundleUnloaded(helperFootprintBytes: bytes))
            let unload = pendingUnload
            pendingUnload = nil
            unload?.resume()
        case .sessionReady(_, let sid, let epoch, let kv, let bytes):
            guard sid == activeSessionID else { return }
            acceptsSessionControls = true
            forwardPressure(pressureMonitor.currentLevel)
            onEvent?(.sessionReady(sessionID: sid, kv: kv.map(Self.mapKv), helperFootprintBytes: bytes, epoch: epoch))
        case .inputCredit(_, _, let epoch, let seq, let prefetch): onEvent?(.inputCredit(nextUnitSeq: seq, prefetch: prefetch, epoch: epoch))
        case .decision(_, _, let epoch, let seq, let kind, let text, let kv, let metrics):
            let outcome: DecisionOutcome = switch kind { case .listen: .listen; case .speak: .speak; case .listenWithTail: .listenWithTail }
            onEvent?(.decision(kind: outcome, text: text, kv: kv.map(Self.mapKv), metrics: metrics.map(Self.mapMetrics), unitSeq: seq, epoch: epoch))
        case .unitMetrics(_, _, let epoch, let seq, let m, let bytes):
            onEvent?(.unitMetrics(Self.mapMetrics(m), helperFootprintBytes: bytes, unitSeq: seq, epoch: epoch))
        case .playbackAcked(_, let seq, let epoch, let frames): onEvent?(.playbackAcked(unitSeq: seq, epoch: epoch, playedFrames: frames))
        case .interrupted(_, _, let epoch): onEvent?(.interrupted(newEpoch: epoch))
        case .suspended(_, _, let epoch, let kv):
            onEvent?(.suspended(kv: kv.map(Self.mapKv), epoch: epoch))
            let suspend = pendingSuspend
            pendingSuspend = nil
            suspend?.resume()
        case .resumed(_, _, let epoch, let kv, let bytes):
            acceptsSessionControls = true
            forwardPressure(pressureMonitor.currentLevel)
            onEvent?(.resumed(kv: kv.map(Self.mapKv), helperFootprintBytes: bytes, epoch: epoch))
            let resume = pendingResume
            pendingResume = nil
            resume?.resume()
        case .closed(_, let sid, _, _, _, _, let summary, let bytes):
            guard sid == activeSessionID else { return }
            activeSessionID = nil
            acceptsSessionControls = false
            let mapped = summary.map { s in
                LiveSessionSummary(firstAudioMs: s.firstPcmMs, decisionP50Ms: s.decisionP50Ms, decisionP95Ms: s.decisionP95Ms,
                    droppedTurns: s.droppedTurns.flatMap(Int.init(exactly:)), kvPeakUsed: s.kvPeakUsed.flatMap(Int.init(exactly:)), totalUnits: s.totalUnits,
                    speakUnits: s.speakUnits, listenUnits: s.listenUnits, listenWithTailUnits: s.listenWithTailUnits,
                    unitTotalP50Ms: s.unitTotalP50Ms, unitTotalP95Ms: s.unitTotalP95Ms)
            }
            onEvent?(.closed(sessionID: sid, summary: mapped, helperFootprintBytes: bytes))
            if let suspend = pendingSuspend {
                pendingSuspend = nil
                suspend.resume()
            }
            let finish = pendingFinish
            pendingFinish = nil
            finish?.resume()
        case .faulted(_, _, _, let life, let reason):
            acceptsSessionControls = false
            pendingHasVisionWeights = nil
            loadedHasVisionWeights = nil
            failAllPendingContinuations(reason)
            onEvent?(.faulted(quarantined: life == "quarantined", reason: reason))
        case .rejected(_, let op, let reason):
            switch op {
            case "set_voice":
                failPendingVoice(reason)
            case "unload_bundle":
                let c = pendingUnload; pendingUnload = nil
                c?.resume(throwing: AdapterError.commandRejected(reason))
                onEvent?(.commandRejected(op: op, reason: reason))
            case "suspend":
                let c = pendingSuspend; pendingSuspend = nil
                c?.resume(throwing: AdapterError.commandRejected(reason))
                onEvent?(.commandRejected(op: op, reason: reason))
            case "resume":
                let c = pendingResume; pendingResume = nil
                c?.resume(throwing: AdapterError.commandRejected(reason))
                onEvent?(.commandRejected(op: op, reason: reason))
            case "finish":
                let c = pendingFinish; pendingFinish = nil
                c?.resume(throwing: AdapterError.commandRejected(reason))
                onEvent?(.commandRejected(op: op, reason: reason))
            default:
                if op == "load_bundle" { pendingHasVisionWeights = nil }
                if op == "create_session" { activeSessionID = nil }
                onEvent?(.commandRejected(op: op, reason: reason))
            }
        case .status(_, _, _, let bytes, _, _, _), .visionState(_, _, _, _, _, _, let bytes, _):
            guard let v = event.visionDetail else { return }
            onEvent?(.visionState(.init(
                visionLoaded: v.visionLoaded,
                effectiveTier: Self.mapVisionTier(v.effectiveTier),
                effectiveStride: v.effectiveStride,
                requestedTier: v.requestedTier.map(Self.mapVisionTier),
                requestedStride: v.requestedStride,
                pressure: v.pressure.map(Self.mapPressure),
                reason: v.reason.map(Self.mapVisionReason),
                pending: v.pending
            ), footprintBytes: bytes))
        case .inputIdle, .stage, .forceListenChanged, .runtimeParamsUpdated, .bye: break
        }
    }

    private static func mapPressure(_ level: ResidentHelperHost.PressureLevel) -> PressureLevel {
        switch level {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        }
    }

    private static func mapHostPressure(_ level: PressureLevel) -> ResidentHelperHost.PressureLevel {
        switch level {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        }
    }

    private static func mapVisionTier(_ tier: ResidentHelperHost.VisionTier) -> VisionTier {
        switch tier {
        case .audioOnly: .audioOnly
        case .throttled: .throttled
        case .full: .full
        }
    }

    private static func mapHostVisionTier(_ tier: VisionTier) -> ResidentHelperHost.VisionTier {
        switch tier {
        case .audioOnly: .audioOnly
        case .throttled: .throttled
        case .full: .full
        }
    }

    private static func mapVisionFrame(_ frame: ResidentHelperHost.VisionFrameStatus) -> VisionFrameStatus {
        switch frame {
        case .encoded: .encoded
        case .skippedThrottled: .skippedThrottled
        case .skippedAudioOnly: .skippedAudioOnly
        }
    }

    private static func mapVisionReason(_ reason: ResidentHelperHost.VisionReason) -> VisionTransitionReason {
        switch reason {
        case .user: .user
        case .speakThrottle: .speakThrottle
        case .speakRestore: .speakRestore
        case .idleUnload: .idleUnload
        case .idleReload: .idleReload
        case .pressureFair: .pressureFair
        case .pressureSerious: .pressureSerious
        case .pressureCritical: .pressureCritical
        case .pressureRecover: .pressureRecover
        }
    }

    private static func mapKv(_ k: ResidentHelperHost.KvTelemetry) -> LiveKvTelemetry {
        .init(used: k.used, capacity: k.capacity, systemPreserved: k.systemPreserved, droppedTurns: k.droppedTurns, droppedUnits: k.droppedUnits,
              revision: k.revision, rolledBackUnits: k.rolledBackUnits, rolledBackTokens: k.rolledBackTokens)
    }
    private static func mapMetrics(_ m: ResidentHelperHost.UnitMetrics) -> LiveUnitMetrics {
        .init(msApm: m.msApm, msVpm: m.msVpm, msLlmPrefill: m.msLlmPrefill, msLlmDecode: m.msLlmDecode, msTts: m.msTts,
              msT2wMel: m.msT2wMel, msT2wVocoder: m.msT2wVocoder, msUnitWall: m.msUnitWall, pendingUnits: m.pendingUnits, rtf: m.rtf,
              visionFrame: m.visionFrame.map(mapVisionFrame), visionSlices: m.visionSlices)
    }
}
