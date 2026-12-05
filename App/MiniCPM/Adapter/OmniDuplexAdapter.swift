import Foundation
import MiniCPMDuplexCore
import OmniSessionHost

/// Outermost adapter isolating `vendor/omni-duplex` (`OmniSessionHost`) from the rest of the app.
/// This is the ONLY file in `minicpm-macos` permitted to `import OmniSessionHost`.
@MainActor
public final class OmniDuplexAdapter: AssistantRuntime {
    public enum AdapterError: LocalizedError {
        case missingHelperExecutable
        case missingReferenceAudio
        case invalidModelDirectory

        public var errorDescription: String? {
            switch self {
            case .missingHelperExecutable: "应用尚未包含本机推理组件（omni-duplex-helper），请使用签名打包脚本构建。"
            case .missingReferenceAudio: "应用缺少默认参考音色文件（default_ref_audio.wav）。"
            case .invalidModelDirectory: "请选择只含一份主模型 GGUF 的本地目录。"
            }
        }
    }

    public let capabilities: Set<RuntimeCapability> = [
        .liveVoice,
        .localDirectoryImport,
    ]

    public var onEvent: (@MainActor (RuntimeEvent) -> Void)?

    private lazy var host = ResidentHelperHost { [weak self] event in
        self?.handleHostEvent(event)
    }

    private var pendingLoad: (bookmark: ResidentHelperHost.ModelDirectoryBookmark, request: BundleLoadRequest, voiceURL: URL)?
    private var activeModelName = "MiniCPM-o 4.5"

    public init() {}

    public func loadBundle(_ request: BundleLoadRequest) async throws {
        guard let voiceURL = Bundle.main.url(forResource: "default_ref_audio", withExtension: "wav") else {
            throw AdapterError.missingReferenceAudio
        }
        // Powerbox read grant ends BEFORE helper launch or IPC send; only the in-memory bookmark crosses the pipe.
        let bookmark: ResidentHelperHost.ModelDirectoryBookmark = try {
            defer { request.directoryURL.stopAccessingSecurityScopedResource() }
            return try ResidentHelperHost.ModelDirectoryBookmark(selectedDirectory: request.directoryURL)
        }()
        activeModelName = request.modelFilename

        if host.processID != nil {
            try sendLoad(bookmark: bookmark, request: request, voiceURL: voiceURL)
        } else {
            let helperURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/omni-duplex-helper")
            guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
                throw AdapterError.missingHelperExecutable
            }
            pendingLoad = (bookmark, request, voiceURL)
            try host.launch(executable: helperURL, log: .nullDevice, operationTimeout: 60)
        }
    }

    public func unloadBundle() async throws {
        try host.unloadBundle()
    }

    public func startLiveSession(_ request: SessionStartRequest) async throws {
        let options = ResidentHelperHost.SessionOptions(
            sessionId: request.sessionID,
            systemPrompt: request.systemPrompt.isEmpty ? nil : request.systemPrompt,
            startupListen: Int32(request.params.startupListenUnits),
            overlapEncode: request.params.overlapEncode,
            listenProbScale: request.params.listenProbScale,
            maxNewSpeakTokensPerChunk: Int32(request.params.maxSpeakTokensPerChunk),
            llmTemperature: request.params.llmTemperature,
            ttsTemperature: request.params.ttsTemperature
        )
        try host.createSession(options)
    }

    public func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        // Vision frame forwarding hooks here once F1-1a frame transport is enabled in the adapter.
        _ = imageJPEG
        try host.pushPCM(pcm16k, forceListen: forceListen)
    }

    public func interrupt() async throws {
        try host.interrupt()
    }

    public func setForceListen(_ enabled: Bool) async throws {
        try host.setForceListen(enabled)
    }

    public func updateLiveParams(listenProbScale: Double) async throws {
        try host.updateRuntimeParams(.init(listenProbScale: listenProbScale))
    }

    public func suspend() async throws {
        try host.suspend()
    }

    public func resume() async throws {
        try host.resume()
    }

    public func finish() async throws {
        try host.finish()
    }

    public func abortAndTerminate() async {
        host.terminate()
    }

    private func sendLoad(
        bookmark: ResidentHelperHost.ModelDirectoryBookmark,
        request: BundleLoadRequest,
        voiceURL: URL
    ) throws {
        let options = ResidentHelperHost.BundleLoadOptions(
            nCtx: Int32(request.params.nCtx),
            nGpuLayers: Int32(request.params.nGpuLayers),
            enableVision: request.enableVision
        )
        try host.loadBundle(
            modelDirectory: bookmark,
            modelFilename: request.modelFilename,
            referenceAudio: voiceURL,
            options: options
        )
    }

    private func handleHostEvent(_ event: ResidentHelperHost.Event) {
        switch event {
        case .audio(let audio):
            onEvent?(.audioPCM24k(audio.pcm16le, final: audio.final))

        case .reaped(_, let clean, let reason):
            pendingLoad = nil
            if !clean {
                onEvent?(.faulted(quarantined: false, reason: reason ?? "helper_exited"))
            }
            onEvent?(.processReaped)

        case .unresponsive(let reason):
            onEvent?(.faulted(quarantined: true, reason: reason))

        case .control:
            guard let control = event.decodedControl else { return }
            handleControlEvent(control)
        }
    }

    private func handleControlEvent(_ control: ResidentHelperHost.ControlEvent) {
        switch control {
        case .hello:
            if let pending = pendingLoad {
                pendingLoad = nil
                do {
                    try sendLoad(bookmark: pending.bookmark, request: pending.request, voiceURL: pending.voiceURL)
                } catch {
                    onEvent?(.faulted(quarantined: false, reason: error.localizedDescription))
                }
            }

        case .bundleLoading(let stage, let progress):
            onEvent?(.bundleLoading(stage: stage, progress: progress))

        case .bundleReady(let footprint):
            onEvent?(.bundleReady(modelName: activeModelName, helperFootprintBytes: footprint))

        case .bundleUnloaded(let footprint):
            onEvent?(.bundleUnloaded(helperFootprintBytes: footprint))

        case .sessionReady(_, let sid, _, let kv, let footprint):
            onEvent?(.sessionReady(sessionID: sid, kv: kv.map(Self.mapKv), helperFootprintBytes: footprint))

        case .inputCredit(_, _, _, let seq, let prefetch):
            onEvent?(.inputCredit(nextUnitSeq: seq, prefetch: prefetch))

        case .decision(_, _, _, _, let kind, let text, let kv, let metrics):
            let outcome: DecisionOutcome = switch kind {
            case .listen: .listen
            case .speak: .speak
            case .listenWithTail: .listenWithTail
            }
            onEvent?(.decision(kind: outcome, text: text, kv: kv.map(Self.mapKv), metrics: metrics.map(Self.mapMetrics)))

        case .unitMetrics(_, _, _, _, let metrics, let footprint):
            onEvent?(.unitMetrics(Self.mapMetrics(metrics), helperFootprintBytes: footprint))

        case .interrupted(_, _, let epoch):
            onEvent?(.interrupted(newEpoch: epoch))

        case .suspended(_, _, _, let kv):
            onEvent?(.suspended(kv: kv.map(Self.mapKv)))

        case .resumed(_, _, _, let kv, let footprint):
            onEvent?(.resumed(kv: kv.map(Self.mapKv), helperFootprintBytes: footprint))

        case .closed(_, _, _, _, _, _, let summary, let footprint):
            onEvent?(.closed(summary: summary.map(Self.mapSummary), helperFootprintBytes: footprint))

        case .faulted(_, _, _, let life, let reason):
            let quarantined = (life == "quarantined")
            onEvent?(.faulted(quarantined: quarantined, reason: reason))
            if quarantined { host.terminate() }

        case .rejected(_, _, let reason):
            onEvent?(.faulted(quarantined: false, reason: reason))

        case .status, .visionState, .inputIdle, .stage, .playbackAcked, .forceListenChanged, .runtimeParamsUpdated, .bye:
            break
        }
    }

    private static func mapKv(_ kv: ResidentHelperHost.KvTelemetry) -> LiveKvTelemetry {
        LiveKvTelemetry(
            used: kv.used,
            capacity: kv.capacity,
            systemPreserved: kv.systemPreserved,
            droppedTurns: kv.droppedTurns,
            droppedUnits: kv.droppedUnits
        )
    }

    private static func mapMetrics(_ m: ResidentHelperHost.UnitMetrics) -> LiveUnitMetrics {
        LiveUnitMetrics(
            msApm: m.msApm,
            msVpm: m.msVpm,
            msLlmPrefill: m.msLlmPrefill,
            msLlmDecode: m.msLlmDecode,
            msTts: m.msTts,
            msT2wMel: m.msT2wMel,
            msT2wVocoder: m.msT2wVocoder,
            msUnitWall: m.msUnitWall,
            pendingUnits: m.pendingUnits,
            rtf: m.rtf
        )
    }

    private static func mapSummary(_ s: ResidentHelperHost.SessionSummaryMetrics) -> LiveSessionSummary {
        LiveSessionSummary(
            firstAudioMs: s.firstPcmMs,
            decisionP50Ms: s.decisionP50Ms,
            decisionP95Ms: s.decisionP95Ms,
            droppedTurns: s.droppedTurns.map(Int.init),
            kvPeakUsed: s.kvPeakUsed.map(Int.init)
        )
    }
}
