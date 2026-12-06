import Foundation

/// Deterministic runtime for testing store actions and event ordering.
@MainActor
public final class FakeAssistantRuntime: AssistantRuntime {
    public var capabilities: Set<RuntimeCapability>
    public var onEvent: (@MainActor (RuntimeEvent) -> Void)?

    public private(set) var loadedRequests: [BundleLoadRequest] = []
    public private(set) var suspendCount = 0
    public private(set) var resumeCount = 0
    public private(set) var interruptCount = 0
    public private(set) var finishCount = 0
    public private(set) var latestListenProbScale: Double?
    public var failNextLoadWith: (any Error)?
    public private(set) var pushedAudioUnits: [Data] = []
    public private(set) var ackedPlaybacks: [(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)] = []
    public private(set) var pressureUpdates: [PressureLevel] = []
    public private(set) var visionTiers: [(tier: VisionTier, stride: Int?)] = []
    public private(set) var visionPolicies: [VisionPolicyConfig] = []
    public private(set) var sentTurnRequests: [TurnMessageRequest] = []
    public private(set) var selectedProfiles: [ModelProfile] = []
    public private(set) var cancelTurnCount = 0

    // Test synchronization at command receipt, before a simulated reply.
    var onAudioPush: (@MainActor (Data) async -> Void)?
    var onPlaybackAck: (@MainActor () async throws -> Void)?
    var onInterrupt: (@MainActor () -> Void)?
    var onForceListen: (@MainActor (Bool) -> Void)?
    var onVisionTier: (@MainActor () async -> Void)?
    var onCancelTurn: (@MainActor () async -> Void)?
    private var epoch: UInt64 = 0
    private var liveSessionID: String?
    private var voiceProfile: VoiceProfileRequest?

    public init(capabilities: Set<RuntimeCapability> = Set(ModelCatalog.all.flatMap(\.capabilities))) {
        self.capabilities = capabilities
    }

    public func loadBundle(_ request: BundleLoadRequest) async throws {
        if let err = failNextLoadWith {
            failNextLoadWith = nil
            throw err
        }
        loadedRequests.append(request)
        voiceProfile = nil
        onEvent?(.bundleLoading(stage: "validating", progress: 0.2))
        onEvent?(.bundleLoading(stage: "warming_up", progress: 0.9))
        onEvent?(.bundleReady(modelName: request.modelFilename, helperFootprintBytes: nil))
    }

    public func unloadBundle() async throws {
        voiceProfile = nil
        onEvent?(.bundleUnloaded(helperFootprintBytes: nil))
    }

    public func setVoice(_ profile: VoiceProfileRequest) async throws {
        let state = profile.simulatedState(reusing: voiceProfile)
        voiceProfile = profile
        onEvent?(.voiceState(state, footprintBytes: nil))
    }

    public func startLiveSession(_ request: SessionStartRequest) async throws {
        liveSessionID = request.sessionID
        epoch = 0
        let kv = LiveKvTelemetry(used: 180, capacity: request.params.nCtx, systemPreserved: 180, droppedTurns: 0, droppedUnits: 0)
        onEvent?(.sessionReady(sessionID: request.sessionID, kv: kv, helperFootprintBytes: nil))
    }

    public func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        pushedAudioUnits.append(pcm16k)
        await onAudioPush?(pcm16k)
    }

    public func pushMediaUnit(pcm16k: Data?, imageJPEG: Data?, maxSliceNums: Int, userText: String?, forceListen: Bool) async throws {
        guard pcm16k != nil || imageJPEG?.isEmpty == false || userText?.isEmpty == false else {
            throw StoreActionRejection.invalidState
        }
        if let pcm16k { try await pushAudioUnit(pcm16k, imageJPEG: imageJPEG, forceListen: forceListen) }
        let hasImage = imageJPEG != nil
        let metrics = LiveUnitMetrics(msApm: pcm16k.map { _ in 25 }, msVpm: hasImage ? 48 : nil,
                                      visionFrame: hasImage ? .encoded : nil,
                                      visionSlices: hasImage ? min(max(1, maxSliceNums), 4) : nil)
        let reply = if hasImage { "已收到高清画面。" }
            else if let userText, !userText.isEmpty { "已收到文字补充：\(userText)" }
            else { "" }
        let speak = !forceListen && !reply.isEmpty
        onEvent?(.decision(kind: speak ? .speak : .listen, text: speak ? reply : "", kv: nil, metrics: metrics))
        onEvent?(.unitMetrics(metrics, helperFootprintBytes: nil))
    }

    public func interrupt() async throws {
        interruptCount += 1
        onInterrupt?()
        epoch += 1
        onEvent?(.interrupted(newEpoch: epoch))
    }

    public func setForceListen(_ enabled: Bool) async throws { onForceListen?(enabled) }

    public func ackPlayback(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) async throws {
        try await onPlaybackAck?()
        ackedPlaybacks.append((unitSeq, epoch, playedFrames))
        onEvent?(.playbackAcked(unitSeq: unitSeq, epoch: epoch, playedFrames: playedFrames))
    }

    public func setVisionTier(_ tier: VisionTier, stride: Int?) async throws {
        visionTiers.append((tier, stride))
        await onVisionTier?()
    }
    public func setVisionPolicy(_ policy: VisionPolicyConfig) async throws { visionPolicies.append(policy) }
    public func setPressure(_ level: PressureLevel) async throws { pressureUpdates.append(level) }
    public func sendTurnMessage(_ request: TurnMessageRequest) async throws { sentTurnRequests.append(request) }

    public func cancelTurnGeneration() async {
        cancelTurnCount += 1
        await onCancelTurn?()
    }

    public func selectModelProfile(_ profile: ModelProfile) async throws {
        selectedProfiles.append(profile)
        voiceProfile = nil
        onEvent?(.bundleReady(modelName: profile.displayName, helperFootprintBytes: nil))
    }

    public func updateLiveParams(listenProbScale: Double) async throws { latestListenProbScale = listenProbScale }

    public func suspend() async throws {
        suspendCount += 1
        onEvent?(.suspended(kv: nil))
    }

    public func resume() async throws {
        resumeCount += 1
        onEvent?(.resumed(kv: nil, helperFootprintBytes: nil))
    }

    public func finish() async throws {
        finishCount += 1
        guard let id = liveSessionID else { return }
        liveSessionID = nil
        onEvent?(.closed(sessionID: id, summary: nil, helperFootprintBytes: nil))
    }

    public func abortAndTerminate() async {
        liveSessionID = nil
        voiceProfile = nil
        onEvent?(.processReaped)
    }
    public func emit(_ event: RuntimeEvent) { onEvent?(event) }
}

/// Deterministic fake MediaHost. Opt into an in-memory capture/playback clock for previews.
@MainActor
public final class FakeMediaHost: MediaHost {
    public private(set) var captureTruth = HardwareCaptureTruth()
    public private(set) var currentOutputRoute: AudioOutputRoute
    public var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)?
    public var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)?
    public var onWaveSample: (@MainActor (WaveLevelSample) -> Void)?
    public var onCapturedAudioUnit: (@MainActor (Data) -> Void)?
    public var onPlayedFramesAdvanced: (@MainActor (UInt64, UInt64, UInt64) -> Void)?

    public private(set) var playbackFlushCount = 0
    public private(set) var recorderOpenedCount = 0
    public private(set) var reclaimedRecordings: [DualTrackRecordingRef] = []
    public private(set) var latestEnqueuedPlayback: (data: Data, unitSeq: UInt64, epoch: UInt64)?
    var onPlaybackFlush: (@MainActor () -> Void)?
    private var recordingTemporaryBypass = true
    private var recordingSessionID: UUID?
    private var recordingConversationID: UUID?
    private var audioCaptureStarted = false
    private let simulatesAudio: Bool
    private var captureTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var playbackQueue: [(unitSeq: UInt64, epoch: UInt64, frames: UInt64)] = []
    private var playbackPosition: (unitSeq: UInt64, epoch: UInt64, frames: UInt64)?

    public init(initialRoute: AudioOutputRoute = .privateHeadphones, simulatesAudio: Bool = false) {
        self.currentOutputRoute = initialRoute
        self.simulatesAudio = simulatesAudio
    }

    public func startAudioCapture(isTemporary: Bool) throws {
        try startAudioCapture(isTemporary: isTemporary, conversationID: nil, sessionID: nil)
    }

    public func startAudioCapture(isTemporary: Bool, conversationID: UUID?, sessionID: UUID?) throws {
        if !audioCaptureStarted { playbackPosition = nil }
        audioCaptureStarted = true
        recordingTemporaryBypass = isTemporary
        recordingSessionID = isTemporary ? nil : sessionID ?? UUID()
        recordingConversationID = isTemporary ? nil : conversationID
        if !isTemporary { recorderOpenedCount += 1 }
        beginCaptureTask()
    }

    public func pauseAudioCapture() {
        audioCaptureStarted = false
        captureTask?.cancel()
        captureTask = nil
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    public func resumeAudioCapture() throws {
        audioCaptureStarted = true
        beginCaptureTask()
    }

    private func beginCaptureTask() {
        captureTruth.micCapturing = true
        onCaptureTruthChanged?(captureTruth)
        if simulatesAudio, captureTask == nil {
            captureTask = Task { [weak self] in
                var tick = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
                    guard let self else { break }
                    tick += 1
                    let you = self.captureTruth.micCapturing ? Double(tick * 7 % 13) / 17 : 0
                    let model = self.playbackTask == nil ? 0 : Double(tick * 5 % 11) / 14
                    self.onWaveSample?(WaveLevelSample(you: you, model: model, overlap: you > 0.2 && model > 0.2))
                    if tick.isMultiple(of: 10) { self.simulateCapturedAudioUnit(Data(repeating: 0, count: 32_000)) }
                }
            }
        }
    }

    public func stopAudioCapture() {
        audioCaptureStarted = false
        captureTask?.cancel()
        captureTask = nil
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    public func setMicMuted(_ muted: Bool) {
        captureTruth.micCapturing = audioCaptureStarted && !muted
        onCaptureTruthChanged?(captureTruth)
    }

    public func enqueueModelPlayback(_ pcm24k: Data, unitSeq: UInt64, epoch: UInt64) {
        latestEnqueuedPlayback = (pcm24k, unitSeq, epoch)
        guard simulatesAudio else { return }
        playbackQueue.append((unitSeq, epoch, UInt64(pcm24k.count / 2)))
        guard playbackTask == nil else { return }
        playbackTask = Task { [weak self] in
            while !Task.isCancelled, let frames = self?.advanceSimulatedPlayback() {
                // Simulated render time; FakeMediaHost never plays physical audio.
                do { try await Task.sleep(for: .seconds(Double(frames) / 24_000)) } catch { return }
                self?.reportSimulatedPlayback(frames: frames)
            }
            if !Task.isCancelled { self?.playbackTask = nil }
        }
    }

    private func advanceSimulatedPlayback() -> UInt64? {
        guard let chunk = playbackQueue.first else { return nil }
        let frames = min(2400, chunk.frames)
        if frames == chunk.frames { playbackQueue.removeFirst() } else { playbackQueue[0].frames -= frames }
        if playbackPosition?.unitSeq != chunk.unitSeq || playbackPosition?.epoch != chunk.epoch {
            playbackPosition = (chunk.unitSeq, chunk.epoch, 0)
        }
        return frames
    }

    private func reportSimulatedPlayback(frames: UInt64) {
        guard var position = playbackPosition else { return }
        position.frames += frames
        playbackPosition = position
        simulatePlayedFramesAdvanced(unitSeq: position.unitSeq, epoch: position.epoch, playedFrames: position.frames)
    }

    public func flushPlaybackImmediately() {
        playbackFlushCount += 1
        playbackTask?.cancel()
        playbackTask = nil
        playbackQueue.removeAll()
        onPlaybackFlush?()
    }

    public func finalizeRecording() -> DualTrackRecordingRef? {
        guard !recordingTemporaryBypass, let id = recordingSessionID else { return nil }
        recordingSessionID = nil
        return DualTrackRecordingRef(id: id, userTrackFilename: "user-16k.pcm", modelTrackFilename: "model-24k.pcm",
                                     durationSeconds: 95, conversationID: recordingConversationID)
    }

    public func reclaimRecording(_ ref: DualTrackRecordingRef) { reclaimedRecordings.append(ref) }

    public func simulateRouteChange(to next: AudioOutputRoute) {
        let transition = AudioRouteTransition.classify(from: currentOutputRoute, to: next)
        currentOutputRoute = next
        onRouteTransition?(transition)
    }

    public func simulateCapturedAudioUnit(_ data: Data) {
        if captureTruth.micCapturing { onCapturedAudioUnit?(data) }
    }

    public func simulatePlayedFramesAdvanced(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) {
        onPlayedFramesAdvanced?(unitSeq, epoch, playedFrames)
    }

    public func simulateVisionCapture(screen: Bool = false, camera: Bool = false) {
        captureTruth.screenSending = screen
        captureTruth.cameraSending = camera
        onCaptureTruthChanged?(captureTruth)
    }
}
