import Foundation
@testable import MiniCPMDuplexCore

extension VoiceProfileRequest {
    func simulatedState(reusing previous: Self?) -> VoiceRuntimeState {
        let hit = referenceAudioURL == previous?.referenceAudioURL && promptCacheURL == previous?.promptCacheURL
            && promptBundleDirectoryURL == previous?.promptBundleDirectoryURL
        return VoiceRuntimeState(displayName: displayName, referenceAudioPath: referenceAudioURL.path,
                                 promptSource: promptBundleDirectoryURL != nil ? "prompt_bundle" :
                                     (promptCacheURL != nil ? "prompt_cache" : "default"),
                                 lastTransitionMs: hit ? 0.2 : 22)
    }
}

/// Deterministic runtime for testing store actions and event ordering.
@MainActor
final class FakeAssistantRuntime: AssistantRuntime {
    var capabilities: Set<RuntimeCapability>
    var onEvent: (@MainActor (RuntimeEvent) -> Void)?

    private(set) var loadedRequests: [BundleLoadRequest] = []
    private(set) var suspendCount = 0
    private(set) var resumeCount = 0
    private(set) var interruptCount = 0
    private(set) var finishCount = 0
    private(set) var latestListenProbScale: Double?
    var failNextLoadWith: (any Error)?
    private(set) var pushedAudioUnits: [Data] = []
    private(set) var ackedPlaybacks: [(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)] = []
    private(set) var pressureUpdates: [PressureLevel] = []
    private(set) var visionTiers: [(tier: VisionTier, stride: Int?)] = []
    private(set) var visionPolicies: [VisionPolicyConfig] = []
    private(set) var sentTurnRequests: [TurnMessageRequest] = []
    private(set) var selectedProfiles: [ModelProfile] = []
    private(set) var unloadCount = 0
    private(set) var dispatchedSpecialists: [(request: TurnMessageRequest, specialist: ModelProfile)] = []
    var supportsCoResidentSpecialists: Bool = false
    var failNextSpecialistWith: (any Error)?
    var onSpecialistDispatch: (@MainActor (TurnMessageRequest, ModelProfile) async throws -> Void)?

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

    init(capabilities: Set<RuntimeCapability> = Set(ModelCatalog.all.flatMap(\.capabilities))) {
        self.capabilities = capabilities
    }

    func loadBundle(_ request: BundleLoadRequest) async throws {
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

    private(set) var cancelTurnCount = 0

    func unloadBundle() async throws {
        unloadCount += 1
        voiceProfile = nil
        onEvent?(.bundleUnloaded(helperFootprintBytes: nil))
    }

    func setVoice(_ profile: VoiceProfileRequest) async throws {
        let state = profile.simulatedState(reusing: voiceProfile)
        voiceProfile = profile
        onEvent?(.voiceState(state, footprintBytes: nil))
    }

    func startLiveSession(_ request: SessionStartRequest) async throws {
        liveSessionID = request.sessionID
        epoch = 0
        let kv = LiveKvTelemetry(used: 180, capacity: request.params.nCtx, systemPreserved: 180, droppedTurns: 0, droppedUnits: 0)
        onEvent?(.sessionReady(sessionID: request.sessionID, kv: kv, helperFootprintBytes: nil))
    }

    func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        pushedAudioUnits.append(pcm16k)
        await onAudioPush?(pcm16k)
    }

    func pushMediaUnit(pcm16k: Data?, imageJPEG: Data?, maxSliceNums: Int, userText: String?, forceListen: Bool) async throws {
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

    func interrupt() async throws {
        interruptCount += 1
        onInterrupt?()
        epoch += 1
        onEvent?(.interrupted(newEpoch: epoch))
    }

    func setForceListen(_ enabled: Bool) async throws { onForceListen?(enabled) }

    func ackPlayback(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) async throws {
        try await onPlaybackAck?()
        ackedPlaybacks.append((unitSeq, epoch, playedFrames))
        onEvent?(.playbackAcked(unitSeq: unitSeq, epoch: epoch, playedFrames: playedFrames))
    }

    func setVisionTier(_ tier: VisionTier, stride: Int?) async throws {
        visionTiers.append((tier, stride))
        await onVisionTier?()
    }
    func setVisionPolicy(_ policy: VisionPolicyConfig) async throws { visionPolicies.append(policy) }
    func setPressure(_ level: PressureLevel) async throws { pressureUpdates.append(level) }
    func sendTurnMessage(_ request: TurnMessageRequest) async throws { sentTurnRequests.append(request) }

    func cancelTurnGeneration() async {
        cancelTurnCount += 1
        await onCancelTurn?()
    }

    func selectModelProfile(_ profile: ModelProfile) async throws {
        selectedProfiles.append(profile)
        voiceProfile = nil
        onEvent?(.bundleReady(modelName: profile.displayName, helperFootprintBytes: nil))
    }

    func dispatchSpecialistTurn(_ request: TurnMessageRequest, specialist: ModelProfile) async throws {
        if let err = failNextSpecialistWith {
            failNextSpecialistWith = nil
            throw err
        }
        dispatchedSpecialists.append((request, specialist))
        sentTurnRequests.append(request)
        try await onSpecialistDispatch?(request, specialist)
    }

    func updateLiveParams(listenProbScale: Double) async throws { latestListenProbScale = listenProbScale }

    func suspend() async throws {
        suspendCount += 1
        onEvent?(.suspended(kv: nil))
    }

    func resume() async throws {
        resumeCount += 1
        onEvent?(.resumed(kv: nil, helperFootprintBytes: nil))
    }

    func finish() async throws {
        finishCount += 1
        guard let id = liveSessionID else { return }
        liveSessionID = nil
        onEvent?(.closed(sessionID: id, summary: nil, helperFootprintBytes: nil))
    }

    func abortAndTerminate() async {
        liveSessionID = nil
        voiceProfile = nil
        onEvent?(.processReaped)
    }
    func emit(_ event: RuntimeEvent) { onEvent?(event) }
}

/// Deterministic fake MediaHost. Opt into an in-memory capture/playback clock for tests.
@MainActor
final class FakeMediaHost: MediaHost {
    private(set) var captureTruth = HardwareCaptureTruth()
    private(set) var currentOutputRoute: AudioOutputRoute
    var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)?
    var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)?
    var onWaveSample: (@MainActor (WaveLevelSample) -> Void)?
    var onCapturedAudioUnit: (@MainActor (Data) -> Void)?
    var onPlayedFramesAdvanced: (@MainActor (UInt64, UInt64, UInt64) -> Void)?
    var onDeskPresenceObservation: (@MainActor (DeskPresenceObservation) -> Void)?
    var cameraStartError: (any Error)?
    private(set) var selectedCameraDeviceIDs: [String?] = []

    private(set) var playbackFlushCount = 0
    private(set) var recorderOpenedCount = 0
    private(set) var lastCaptureRamOnly: Bool?
    private(set) var lastAudioRetention: AudioRetentionPolicy?
    private(set) var reclaimedRecordings: [DualTrackRecordingRef] = []
    private(set) var latestEnqueuedPlayback: (data: Data, unitSeq: UInt64, epoch: UInt64)?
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

    init(initialRoute: AudioOutputRoute = .privateHeadphones, simulatesAudio: Bool = false) {
        self.currentOutputRoute = initialRoute
        self.simulatesAudio = simulatesAudio
    }

    func startAudioCapture(isTemporary: Bool) throws {
        try startAudioCapture(isTemporary: isTemporary, conversationID: nil, sessionID: nil)
    }

    func startAudioCapture(isTemporary: Bool, conversationID: UUID?, sessionID: UUID?) throws {
        if !audioCaptureStarted { playbackPosition = nil }
        audioCaptureStarted = true
        recordingTemporaryBypass = isTemporary
        recordingSessionID = isTemporary ? nil : sessionID ?? UUID()
        recordingConversationID = isTemporary ? nil : conversationID
        if !isTemporary { recorderOpenedCount += 1 }
        beginCaptureTask()
    }

    func startAudioCapture(
        isTemporary: Bool,
        conversationID: UUID?,
        sessionID: UUID?,
        ramOnly: Bool,
        audioRetention: AudioRetentionPolicy
    ) throws {
        lastCaptureRamOnly = ramOnly
        lastAudioRetention = audioRetention
        let bypassDisk = isTemporary || ramOnly || !audioRetention.retainsAnyTrack
        try startAudioCapture(
            isTemporary: bypassDisk,
            conversationID: bypassDisk ? nil : conversationID,
            sessionID: bypassDisk ? nil : sessionID
        )
    }

    func pauseAudioCapture() {
        audioCaptureStarted = false
        captureTask?.cancel()
        captureTask = nil
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    func resumeAudioCapture() throws {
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

    func stopAudioCapture() {
        audioCaptureStarted = false
        captureTask?.cancel()
        captureTask = nil
        captureTruth = HardwareCaptureTruth()
        onCaptureTruthChanged?(captureTruth)
    }

    func setMicMuted(_ muted: Bool) {
        captureTruth.micCapturing = audioCaptureStarted && !muted
        onCaptureTruthChanged?(captureTruth)
    }

    func enqueueModelPlayback(_ pcm24k: Data, unitSeq: UInt64, epoch: UInt64) {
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

    func flushPlaybackImmediately() {
        playbackFlushCount += 1
        playbackTask?.cancel()
        playbackTask = nil
        playbackQueue.removeAll()
        onPlaybackFlush?()
    }

    func finalizeRecording() -> DualTrackRecordingRef? {
        guard !recordingTemporaryBypass, let id = recordingSessionID else { return nil }
        recordingSessionID = nil
        return DualTrackRecordingRef(id: id, userTrackFilename: "user-16k.pcm", modelTrackFilename: "model-24k.pcm",
                                     durationSeconds: 95, conversationID: recordingConversationID)
    }

    func reclaimRecording(_ ref: DualTrackRecordingRef) { reclaimedRecordings.append(ref) }

    func startCameraPresenceSensing(deviceUniqueID: String?) throws {
        selectedCameraDeviceIDs.append(deviceUniqueID)
        if let cameraStartError { throw cameraStartError }
        captureTruth.cameraSending = true
        onCaptureTruthChanged?(captureTruth)
    }

    func stopCameraPresenceSensing() {
        guard captureTruth.cameraSending else { return }
        captureTruth.cameraSending = false
        onCaptureTruthChanged?(captureTruth)
    }

    func emitDeskPresence(_ observation: DeskPresenceObservation) {
        onDeskPresenceObservation?(observation)
    }

    /// Delivers one voice-level sample, as the real capture tap does about every 100 ms.
    func emitWave(you: Double, model: Double = 0) {
        onWaveSample?(WaveLevelSample(you: you, model: model, overlap: you > 0.2 && model > 0.2))
    }

    func simulateRouteChange(to next: AudioOutputRoute) {
        let transition = AudioRouteTransition.classify(from: currentOutputRoute, to: next)
        currentOutputRoute = next
        onRouteTransition?(transition)
    }

    func simulateCapturedAudioUnit(_ data: Data) {
        if captureTruth.micCapturing { onCapturedAudioUnit?(data) }
    }

    func simulatePlayedFramesAdvanced(unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64) {
        onPlayedFramesAdvanced?(unitSeq, epoch, playedFrames)
    }

    func simulateVisionCapture(screen: Bool = false, camera: Bool = false) {
        captureTruth.screenSending = screen
        captureTruth.cameraSending = camera
        onCaptureTruthChanged?(captureTruth)
    }
}
