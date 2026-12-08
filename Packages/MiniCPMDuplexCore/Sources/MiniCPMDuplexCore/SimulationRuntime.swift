import Foundation

/// In-memory showcase runtime. Replies and measurements are scripted, not hardware results.
@MainActor
public final class SimulationRuntime: AssistantRuntime {
    public var selectedModel = ModelCatalog.omni45
    public var simulatedMemoryCapGiB: Int?
    public var capabilities: Set<RuntimeCapability> { ModelCatalog.allCapabilities }
    public var onEvent: (@MainActor (RuntimeEvent) -> Void)?
    public private(set) var lastStartedSessionRequest: SessionStartRequest?
    public init() {}

    private var bundleLoaded = false
    private var voiceProfile: VoiceProfileRequest?
    private var live: Live?
    private var turn: Task<Void, Never>?
    private var tier: VisionTier = .audioOnly
    private var stride: Int?
    private var throttledStride = 3
    private var pressure: PressureLevel = .nominal

    private struct Live {
        let sessionID: String
        var params: DuplexTuningParams
        var units: UInt64 = 0, epoch: UInt64 = 0, speakUnits: UInt64 = 0
        var firstAudioMs: Double?
        var suspended = false, forceListen = false
        var kv: LiveKvTelemetry {
            let system = min(180, params.nCtx), total = system + Int(units) * 42
            return .init(used: min(params.nCtx, total), capacity: params.nCtx, systemPreserved: system,
                         droppedTurns: 0, droppedUnits: (max(0, total - params.nCtx) + 41) / 42, revision: units)
        }
    }

    private func checkFit(_ profile: ModelProfile, nCtx: Int = 4096) throws {
        let level = UnifiedMemoryEstimator.assess(profile: profile, nCtx: nCtx, simulatedMemoryCapGiB: simulatedMemoryCapGiB).level
        if level == .modelTooLarge || level == .contextTooLong { throw StoreActionRejection.insufficientMemory(level) }
    }
    private func prepare(_ profile: ModelProfile, request: BundleLoadRequest? = nil) throws {
        guard live == nil, turn == nil else { throw StoreActionRejection.invalidState }
        if request != nil { onEvent?(.bundleLoading(stage: "validating", progress: 0.2)) }
        try checkFit(profile, nCtx: request?.params.nCtx ?? 4096)
        selectedModel = profile
        voiceProfile = nil
        tier = request?.enableVision == true && profile.capabilities.contains(.visionStillFrame) ? .full : .audioOnly
        bundleLoaded = true
        onEvent?(.bundleReady(modelName: profile.displayName, helperFootprintBytes: profile.estimatedWeightBytes))
    }
    public func selectModelProfile(_ profile: ModelProfile) async throws { try prepare(profile) }
    public func loadBundle(_ request: BundleLoadRequest) async throws {
        try prepare(selectedModel, request: request)
    }
    public func unloadBundle() async throws {
        guard live == nil, turn == nil else { throw StoreActionRejection.invalidState }
        bundleLoaded = false
        voiceProfile = nil
        onEvent?(.bundleUnloaded(helperFootprintBytes: nil))
    }

    public func setVoice(_ profile: VoiceProfileRequest) async throws {
        guard bundleLoaded, live == nil, turn == nil else { throw StoreActionRejection.invalidState }
        guard selectedModel.capabilities.contains(.voiceCloning) else { throw StoreActionRejection.capabilityUnavailable(.voiceCloning) }
        let state = profile.simulatedState(reusing: voiceProfile)
        voiceProfile = profile
        onEvent?(.voiceState(state, footprintBytes: footprint))
    }

    private var vision: VisionRuntimeState {
        let effective: VisionTier = switch pressure {
        case .serious, .critical: .audioOnly
        case .fair where tier == .full: .throttled
        default: tier
        }
        return .init(visionLoaded: effective != .audioOnly, effectiveTier: effective,
                     effectiveStride: effective == .throttled ? stride ?? throttledStride : 1,
                     requestedTier: tier, requestedStride: stride, pressure: pressure)
    }
    private var footprint: UInt64 {
        selectedModel.estimatedWeightBytes + (vision.visionLoaded ? selectedModel.estimatedVisionEncoderBytes : 0)
    }
    private func publishVision() { onEvent?(.visionState(vision, footprintBytes: bundleLoaded ? footprint : nil)) }
    private func offerCredit() {
        guard let live, !live.suspended else { return }
        onEvent?(.inputCredit(nextUnitSeq: live.units + 1, prefetch: false, epoch: live.epoch))
    }
    public func startLiveSession(_ request: SessionStartRequest) async throws {
        guard selectedModel.capabilities.contains(.liveVoice) else { throw StoreActionRejection.capabilityUnavailable(.liveVoice) }
        guard bundleLoaded, live == nil, turn == nil, pressure != .critical else { throw StoreActionRejection.invalidState }
        try checkFit(selectedModel, nCtx: request.params.nCtx)
        lastStartedSessionRequest = request
        live = Live(sessionID: request.sessionID, params: request.params)
        onEvent?(.sessionReady(sessionID: request.sessionID, kv: live?.kv, helperFootprintBytes: footprint, epoch: 0))
        publishVision()
        offerCredit()
    }
    public func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        try await pushMediaUnit(pcm16k: pcm16k, imageJPEG: imageJPEG, maxSliceNums: 1, userText: nil, forceListen: forceListen)
    }

    public func pushMediaUnit(pcm16k: Data?, imageJPEG: Data?, maxSliceNums: Int, userText: String?, forceListen: Bool) async throws {
        guard var session = live, !session.suspended, pressure != .critical,
              pcm16k.map({ $0.count == 32_000 }) ?? true,
              pcm16k != nil || imageJPEG?.isEmpty == false || userText?.isEmpty == false else {
            throw StoreActionRejection.invalidState
        }
        session.units += 1
        let seq = session.units, epoch = session.epoch, state = vision
        let frame: VisionFrameStatus? = imageJPEG.map { _ in
            if !state.visionLoaded { return .skippedAudioOnly }
            return pcm16k == nil || seq.isMultiple(of: UInt64(state.effectiveStride)) ? .encoded : .skippedThrottled
        }
        let directReply = if frame == .encoded && pcm16k == nil { "我已收到高清画面，可以根据画面继续讨论。" }
            else if let userText, !userText.isEmpty { "我已收到文字补充：\(userText)" }
            else { "" }
        let audioReply = seq > UInt64(max(0, session.params.startupListenUnits)) &&
            Double((seq - 1) % 5) >= 2 + min(2, max(0, session.params.listenProbScale))
        let speak = !forceListen && !session.forceListen && (!directReply.isEmpty || (pcm16k != nil && audioReply))
        let reply = speak ? (directReply.isEmpty ? "我在听，可以继续。" : directReply) : ""
        let apm = pcm16k.map { _ in 28 + Double(seq % 7) }, vpm: Double? = frame == .encoded ? 71 : nil
        let wall = (apm ?? 0) + (vpm ?? 0) + 67 + (speak ? 212 : 0)
        let metrics = LiveUnitMetrics(msApm: apm, msVpm: vpm, msLlmPrefill: 43, msLlmDecode: speak ? 91 : 24,
                                      msTts: speak ? 69 : nil, msT2wMel: speak ? 32 : nil, msT2wVocoder: speak ? 44 : nil,
                                      msUnitWall: wall, pendingUnits: 0, rtf: pcm16k.map { _ in wall / 1000 }, visionFrame: frame,
                                      visionSlices: frame == .encoded ? min(max(1, maxSliceNums), 4) : nil)
        if speak { session.speakUnits += 1; session.firstAudioMs = session.firstAudioMs ?? wall }
        live = session
        onEvent?(.decision(kind: speak ? .speak : .listen, text: reply,
                           kv: session.kv, metrics: metrics, unitSeq: seq, epoch: epoch))
        onEvent?(.unitMetrics(metrics, helperFootprintBytes: footprint, unitSeq: seq, epoch: epoch))
        if speak { onEvent?(.audioPCM24k(unitSeq: seq, epoch: epoch, data: Data(count: 24_000), final: true)) }
        offerCredit()
    }

    public func interrupt() async throws {
        guard let live, !live.suspended else { return }
        self.live?.epoch += 1
        onEvent?(.interrupted(newEpoch: live.epoch + 1))
        offerCredit()
    }
    public func setForceListen(_ enabled: Bool) async throws { live?.forceListen = enabled }
    public func updateLiveParams(listenProbScale: Double) async throws { live?.params.listenProbScale = listenProbScale }
    public func suspend() async throws {
        guard live?.suspended == false else { return }
        live?.suspended = true; live?.forceListen = false; live?.epoch += 1
        onEvent?(.suspended(kv: live?.kv, epoch: live?.epoch))
    }
    public func resume() async throws {
        guard live?.suspended == true, pressure != .critical else { throw StoreActionRejection.invalidState }
        live?.suspended = false
        onEvent?(.resumed(kv: live?.kv, helperFootprintBytes: footprint, epoch: live?.epoch))
        offerCredit()
    }
    public func finish() async throws {
        guard let session = live else { return }
        live = nil
        onEvent?(.closed(sessionID: session.sessionID, summary: .init(firstAudioMs: session.firstAudioMs, droppedTurns: session.kv.droppedTurns,
                                        kvPeakUsed: session.kv.used, totalUnits: session.units, speakUnits: session.speakUnits,
                                        listenUnits: session.units - session.speakUnits), helperFootprintBytes: footprint))
    }
    public func abortAndTerminate() async {
        if let session = live {
            live = nil
            onEvent?(.closed(sessionID: session.sessionID, summary: nil, helperFootprintBytes: nil))
        }
        voiceProfile = nil
        if bundleLoaded { bundleLoaded = false; onEvent?(.bundleUnloaded(helperFootprintBytes: nil)) }
        await cancelTurnGeneration()
        onEvent?(.processReaped)
    }
    public func ackPlayback(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) async throws {
        guard let live, epoch == live.epoch, unitSeq > 0, unitSeq <= live.units, playedFrames > 0 else { return }
        onEvent?(.playbackAcked(unitSeq: unitSeq, epoch: epoch, playedFrames: playedFrames))
    }
    public func setVisionTier(_ tier: VisionTier, stride: Int?) async throws {
        guard stride.map({ $0 > 0 }) ?? true else { throw StoreActionRejection.invalidState }
        self.tier = tier; self.stride = stride
        publishVision()
    }
    public func setVisionPolicy(_ policy: VisionPolicyConfig) async throws {
        throttledStride = max(1, policy.throttledStride); publishVision()
    }
    public func setPressure(_ level: PressureLevel) async throws { pressure = level; publishVision() }

    private func rate(_ model: ModelProfile) -> Double {
        switch model.family {
        case .omniDuplex: 32
        case .textCode: 68
        case .visionDocs: model.id == ModelCatalog.vision35B.id ? 34 : 85
        case .ocrDocs: 62
        }
    }
    public func sendTurnMessage(_ request: TurnMessageRequest) async throws {
        let model = selectedModel, id = request.messageID
        guard live == nil, turn == nil, request.modelID == model.id else { throw StoreActionRejection.invalidState }
        try checkFit(model, nCtx: request.nCtx)
        let hasVision = !request.attachments.isEmpty, code = model.family == .textCode
        guard !hasVision || model.capabilities.contains(.turnBasedVisionDocs) else {
            throw StoreActionRejection.capabilityUnavailable(.turnBasedVisionDocs)
        }
        let visionMs: Double? = hasVision ? (model.id == ModelCatalog.vision1B.id ? 52 : 116) : nil
        let memory = model.estimatedWeightBytes + (hasVision ? model.estimatedVisionEncoderBytes : 0)
        let chunks = code ? ["可以这样实现：\n", "```swift\nlet result = values.sorted()\n```"] :
            (hasVision ? ["附件分析示例：", "先核对标题，再提取关键内容。"] : ["我在听。", "我们可以先梳理要点。"])
        let shouldThink = request.deepThinking ?? code
        let thinkingSummary = code
            ? "先选一个简洁、可验证的实现。"
            : (hasVision ? "先核对附件中的重点信息与数值差异，再给出结论。" : "先梳理问题要点与边界条件，再整理直接可执行的回复。")
        let speed = rate(model), tokens = chunks.count * 8
        let metrics = TurnMetrics(prefillMs: 48, visionEncodeMs: visionMs, decodeMs: Double(tokens) * 1000 / speed,
                                  ttftMs: 48 + (visionMs ?? 0), tokensPerSec: speed, outputTokens: tokens, peakMemoryBytes: memory)
        turn = Task { [weak self] in
            defer { self?.turn = nil }
            if shouldThink, !Task.isCancelled {
                self?.onEvent?(.turnTextDelta(messageID: id, delta: thinkingSummary, isThinking: true))
            }
            for chunk in chunks {
                guard !Task.isCancelled else { return }
                self?.onEvent?(.turnTextDelta(messageID: id, delta: chunk, isThinking: false))
                do { try await Task.sleep(for: .seconds(8 / speed)) } catch { return }
            }
            if !Task.isCancelled { self?.onEvent?(.turnCompleted(messageID: id, metrics: metrics, footprintBytes: memory)) }
        }
        await turn?.value
    }
    public func cancelTurnGeneration() async {
        turn?.cancel()
        await turn?.value
    }

    public func seedShowcaseHistory(into store: DuplexSessionStore) {
        let now = Date.now
        let points = (0..<12).map { index in
            let wall = Double(284 + index * 17 % 61)
            return TelemetryPoint(timestamp: now.addingTimeInterval(Double(index - 11) * 3), elapsedSeconds: index * 3,
                                  rtf: wall / 1000, msUnitWall: wall, memoryBytes: 4_830_000_000 + UInt64(index) * 8_000_000,
                                  pressure: index == 8 ? .fair : .nominal)
        }
        let records = ModelCatalog.all.map { model in
            ModelBenchmarkRecord(modelID: model.id, modelName: model.displayName, family: model.family, ttftMs: 48 + (model.family == .visionDocs ? 80 : 0),
                                 tokensPerSec: rate(model), firstAudioMs: model == ModelCatalog.omni45 ? 310 : nil,
                                 rtf: model == ModelCatalog.omni45 ? 0.31 : nil,
                                 peakMemoryBytes: model.estimatedWeightBytes + model.estimatedVisionEncoderBytes, updatedAt: now)
        }
        store.seedSimulationHistory(from: self, points: points, records: records)
    }

    /// App supplies in-memory media bytes; Core seeds only timeline metadata and references.
    @discardableResult
    public func seedShowcaseConversation(into store: DuplexSessionStore, image: MediaAssetRef, pdf: MediaAssetRef,
                                         snapshot: MediaAssetRef) -> UUID? {
        guard store.runtime === self, store.conversation.persistence.directory == nil else { return nil }
        let now = Date.now
        let vision = ModelCatalog.vision1B
        let omni = ModelCatalog.omni45
        let conversationID = UUID()
        let switchEvent = ModelSwitchEvent(fromModelID: vision.id, fromModelName: vision.displayName,
                                           toModelID: omni.id, toModelName: omni.displayName,
                                           timestamp: now.addingTimeInterval(-45))
        let recording = DualTrackRecordingRef(userTrackFilename: "user-16k.pcm", modelTrackFilename: "model-24k.pcm",
                                               durationSeconds: 36, conversationID: conversationID, waveformPeaks: Self.showcaseWaveform,
                                               summary: .init(firstAudioMs: 310, kvPeakUsed: 1_240, totalUnits: 36,
                                                              speakUnits: 14, listenUnits: 22, unitTotalP50Ms: 312))
        let attachments = [image, pdf].map { TurnAttachment(filename: $0.originalFilename, kind: $0.kind, byteCount: $0.byteCount, asset: $0) }
        let document = ConversationDocument(id: conversationID, title: "实时对话", createdAt: now.addingTimeInterval(-120), updatedAt: now,
                                            timeline: [
            .turnMessage(.init(role: .user, modelID: vision.id, modelShortName: vision.shortName,
                               text: "结合图表和附页，帮我找出这周最值得复盘的一项。", attachments: attachments,
                               createdAt: now.addingTimeInterval(-120))),
            .turnMessage(.init(role: .assistant, modelID: vision.id, modelShortName: vision.shortName,
                               text: "建议先看**周四**：流量变化最大，但完成量没有同步增长。可以对照附页核对当日的入口分布。",
                               createdAt: now.addingTimeInterval(-100))),
            .modelSwitch(switchEvent),
            .liveSessionCard(recording),
            .liveEntry(.init(elapsedSeconds: 6, kind: .model(text: "先从周四的入口分布说起。", interrupted: false),
                             sessionID: recording.id, startSeconds: 6)),
            .liveEntry(.init(elapsedSeconds: 13, kind: .userNote(label: "高清看图", text: "这张是周四的分组截图。",
                                                               hasSnapshot: true, snapshotAsset: snapshot),
                             sessionID: recording.id, startSeconds: 13)),
            .liveEntry(.init(elapsedSeconds: 26, kind: .model(text: "蓝色这一组最值得追踪；建议把设备类型也加进下一次复盘。", interrupted: false),
                             sessionID: recording.id, startSeconds: 26))
        ], recordings: [recording])
        let earlier = now.addingTimeInterval(-3_600)
        let second = ConversationDocument(title: "下一次复盘", createdAt: earlier, updatedAt: earlier, timeline: [
            .turnMessage(.init(role: .user, modelID: omni.id, modelShortName: omni.shortName,
                               text: "记下三项：设备类型、入口来源、完成时段。", createdAt: earlier))
        ])
        store.conversation.seedInMemoryDocuments([document, second])
        return conversationID
    }

    public static var showcaseWaveform: [WaveLevelSample] {
        (0..<72).map { index in
            let upper = index < 11 || (16..<32).contains(index) || (40..<50).contains(index)
            let lower = (12..<23).contains(index) || (29..<42).contains(index) || (51..<68).contains(index)
            let you = upper ? Double(4 + (7 * index) % 11) / 16 : 0.03
            let model = lower ? Double(3 + (5 * index) % 12) / 16 : 0.02
            return WaveLevelSample(you: you, model: model, overlap: you > 0.35 && model > 0.35, frameTick: index == 26)
        }
    }
}
