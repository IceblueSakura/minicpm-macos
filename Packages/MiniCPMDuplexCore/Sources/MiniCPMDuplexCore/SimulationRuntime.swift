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
        live = Live(params: request.params)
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
        onEvent?(.closed(summary: .init(firstAudioMs: session.firstAudioMs, droppedTurns: session.kv.droppedTurns,
                                        kvPeakUsed: session.kv.used, totalUnits: session.units, speakUnits: session.speakUnits,
                                        listenUnits: session.units - session.speakUnits), helperFootprintBytes: footprint))
    }
    public func abortAndTerminate() async {
        if live != nil { live = nil; onEvent?(.closed(summary: nil, helperFootprintBytes: nil)) }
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
        let speed = rate(model), tokens = chunks.count * 8
        let metrics = TurnMetrics(prefillMs: 48, visionEncodeMs: visionMs, decodeMs: Double(tokens) * 1000 / speed,
                                  ttftMs: 48 + (visionMs ?? 0), tokensPerSec: speed, outputTokens: tokens, peakMemoryBytes: memory)
        turn = Task { [weak self] in
            defer { self?.turn = nil }
            if code, !Task.isCancelled { self?.onEvent?(.turnTextDelta(messageID: id, delta: "先选一个简洁、可验证的实现。", isThinking: true)) }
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
}
