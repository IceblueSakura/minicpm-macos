import Foundation
import Testing
@testable import MiniCPMDuplexCore

@MainActor
private final class AsyncDelayedRuntime: AssistantRuntime {
    var capabilities: Set<RuntimeCapability> = [
        .liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject,
        .voiceCloning, .turnBasedText, .turnBasedVisionDocs, .localDirectoryImport
    ]
    var onEvent: (@MainActor (RuntimeEvent) -> Void)?

    private(set) var unloadCount = 0
    private(set) var pushedAudioUnits: [Data] = []
    var failVisionTierWith: (any Error)?
    var pendingResumeContinuation: CheckedContinuation<Void, any Error>?
    var pendingFinishContinuation: CheckedContinuation<Void, any Error>?
    var onFinishRequested: (() -> Void)?
    private var activeSessionID: String?

    func loadBundle(_ request: BundleLoadRequest) async throws {
        onEvent?(.bundleReady(modelName: request.modelFilename, helperFootprintBytes: 4_000_000_000))
    }

    func unloadBundle() async throws {
        unloadCount += 1
        onEvent?(.bundleUnloaded(helperFootprintBytes: nil))
    }

    func startLiveSession(_ request: SessionStartRequest) async throws {
        activeSessionID = request.sessionID
        onEvent?(.sessionReady(sessionID: request.sessionID, kv: nil, helperFootprintBytes: 4_100_000_000, epoch: 0))
    }

    func pushAudioUnit(_ pcm16k: Data, imageJPEG: Data?, forceListen: Bool) async throws {
        pushedAudioUnits.append(pcm16k)
    }

    func interrupt() async throws { onEvent?(.interrupted(newEpoch: 1)) }
    func setForceListen(_ enabled: Bool) async throws {}
    func updateLiveParams(listenProbScale: Double) async throws {}
    func suspend() async throws { onEvent?(.suspended(kv: nil, epoch: 1)) }

    func resume() async throws {
        try await withCheckedThrowingContinuation { continuation in
            pendingResumeContinuation = continuation
        }
    }

    func finish() async throws {
        try await withCheckedThrowingContinuation { continuation in
            pendingFinishContinuation = continuation
            onFinishRequested?()
        }
    }

    func abortAndTerminate() async { onEvent?(.processReaped) }

    func setVisionTier(_ tier: VisionTier, stride: Int?) async throws {
        if let err = failVisionTierWith {
            failVisionTierWith = nil
            throw err
        }
    }

    func selectModelProfile(_ profile: ModelProfile) async throws {
        onEvent?(.bundleReady(modelName: profile.displayName, helperFootprintBytes: profile.estimatedWeightBytes))
    }

    func resolveResumeSuccess(epoch: UInt64 = 1) {
        onEvent?(.resumed(kv: nil, helperFootprintBytes: 4_105_000_000, epoch: epoch))
        let c = pendingResumeContinuation
        pendingResumeContinuation = nil
        c?.resume()
    }

    func resolveResumeRejected(reason: String = "thermal_critical") {
        onEvent?(.commandRejected(op: "resume", reason: reason))
        let c = pendingResumeContinuation
        pendingResumeContinuation = nil
        c?.resume(throwing: StoreActionRejection.invalidState)
    }

    func resolveFinish(summary: LiveSessionSummary) {
        if let id = activeSessionID {
            activeSessionID = nil
            onEvent?(.closed(sessionID: id, summary: summary, helperFootprintBytes: 4_000_000_000))
        }
        let c = pendingFinishContinuation
        pendingFinishContinuation = nil
        c?.resume()
    }
}

@MainActor
@Suite("Async Adapter & Pipeline Contracts")
struct AsyncAdapterContractTests {
    @Test func delayedResumeWaitsForRuntimeBeforeEnablingCapture() async throws {
        let runtime = AsyncDelayedRuntime()
        let media = FakeMediaHost(initialRoute: .privateHeadphones)
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media, platformVerified: runtime.capabilities)

        try await store.loadModel(.init(directoryURL: URL(fileURLWithPath: "/tmp/m"),
                                        modelFilename: "MiniCPM-o-4_5-Q4_K_M.gguf", params: store.params))
        try await store.startLiveSession()
        #expect(media.recorderOpenedCount == 1)

        await store.pauseForSystemReason(.headphoneUnplugged)
        #expect(store.lifecycle == .paused)
        #expect(!store.isActivelyCapturing)

        let resumeTask = Task { try await store.userResumeFromPause() }
        await Task.yield()
        #expect(store.lifecycle == .paused)
        #expect(!media.captureTruth.micCapturing)

        runtime.resolveResumeRejected(reason: "audio_device_unavailable")
        await #expect(throws: StoreActionRejection.self) { try await resumeTask.value }
        #expect(store.lifecycle == .paused)
        #expect(!store.isActivelyCapturing)

        let secondResume = Task { try await store.userResumeFromPause() }
        await Task.yield()
        runtime.resolveResumeSuccess(epoch: 1)
        try await secondResume.value
        #expect(store.lifecycle == .active)
        #expect(store.isActivelyCapturing)
        // Pause + resume must keep the single ordinary recording session without opening a second one.
        #expect(media.recorderOpenedCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func delayedFinishBindsEachSummaryToItsRecordingAndBenchmarks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = AsyncDelayedRuntime()
        let media = FakeMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media, platformVerified: runtime.capabilities,
                                       conversationsDirectory: directory)
        let (requests, received) = AsyncStream<Void>.makeStream()
        defer { received.finish() }
        runtime.onFinishRequested = { received.yield(()) }
        var finishes = requests.makeAsyncIterator()

        try await store.loadModel(.init(directoryURL: URL(fileURLWithPath: "/tmp/m"),
                                        modelFilename: "MiniCPM-o-4_5-Q4_K_M.gguf", params: store.params))
        try await store.startLiveSession()
        let firstID = try #require(store.activeLiveSessionUUID)
        runtime.onEvent?(.unitMetrics(.init(msApm: 30, msUnitWall: 310, rtf: 0.31), helperFootprintBytes: 4_200_000_000, unitSeq: 1, epoch: 0))

        let endTask = Task { await store.endLiveSession() }
        _ = await finishes.next()
        #expect(store.isLiveNonEnded)

        let expectedSummary = LiveSessionSummary(firstAudioMs: 420, droppedTurns: 0, kvPeakUsed: 900, totalUnits: 5, speakUnits: 2, listenUnits: 3)
        runtime.resolveFinish(summary: expectedSummary)
        await endTask.value

        #expect(store.lifecycle == .ended)
        #expect(store.lastSummary == expectedSummary)
        #expect(store.benchmarks[ModelCatalog.omni45.id]?.firstAudioMs == 420)
        #expect(store.benchmarks[ModelCatalog.omni45.id]?.rtf == 0.31)

        try await store.startLiveSession()
        let secondID = try #require(store.activeLiveSessionUUID)
        let secondEnd = Task { await store.endLiveSession() }
        _ = await finishes.next()
        runtime.onEvent?(.closed(sessionID: firstID.uuidString, summary: expectedSummary, helperFootprintBytes: nil))
        #expect(store.isLiveNonEnded && store.activeLiveSessionUUID == secondID)
        let secondSummary = LiveSessionSummary(firstAudioMs: 275, kvPeakUsed: 1_310, unitTotalP50Ms: 310)
        runtime.resolveFinish(summary: secondSummary)
        await secondEnd.value

        let id = store.activeConversationID
        let persistence = store.conversation.persistence
        let document = try #require(persistence.loadDocument(id: id))
        #expect(document.recordings.map(\.id) == [firstID, secondID])
        #expect(document.recordings.map(\.summary) == [expectedSummary, secondSummary])
        let cards = document.timeline.compactMap { entry -> DualTrackRecordingRef? in
            if case .liveSessionCard(let ref) = entry { return ref }
            return nil
        }
        #expect(cards == document.recordings)
        for ref in cards {
            let session = try #require(persistence.sessionDirectory(conversationID: id, sessionID: ref.id))
            let file = try Data(contentsOf: session.appendingPathComponent("session.json"))
            #expect(try JSONDecoder().decode(DualTrackRecordingRef.self, from: file).summary == ref.summary)
        }
    }

    @Test func commandRejectedDoesNotTearDownLiveSessionOrLoadedBundle() async throws {
        let runtime = AsyncDelayedRuntime()
        let media = FakeMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media, platformVerified: runtime.capabilities)

        try await store.loadModel(.init(directoryURL: URL(fileURLWithPath: "/tmp/m"),
                                        modelFilename: "MiniCPM-o-4_5-Q4_K_M.gguf", params: store.params))
        try await store.startLiveSession()

        runtime.onEvent?(.commandRejected(op: "set_vision_tier", reason: "vision disabled"))
        #expect(store.lifecycle == .active)
        #expect(store.isModelLoaded)
        #expect(store.lastRuntimeError != nil)
    }

    @Test func rejectedVisionTierUnblocksPendingAudioPush() async throws {
        let runtime = AsyncDelayedRuntime()
        let media = FakeMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media, platformVerified: runtime.capabilities)

        try await store.loadModel(.init(directoryURL: URL(fileURLWithPath: "/tmp/m"),
                                        modelFilename: "MiniCPM-o-4_5-Q4_K_M.gguf", params: store.params))
        try await store.startLiveSession()
        runtime.onEvent?(.visionState(.init(visionLoaded: false, effectiveTier: .audioOnly, effectiveStride: 0), footprintBytes: nil))

        runtime.failVisionTierWith = StoreActionRejection.capabilityUnavailable(.visionStillFrame)
        await #expect(throws: StoreActionRejection.self) {
            try await store.sendHDVisionFrame(Data([0xFF, 0xD8]), maxSliceNums: 4, note: "看图")
        }

        let pcm = Data(repeating: 7, count: 32_000)
        media.simulateCapturedAudioUnit(pcm)
        runtime.onEvent?(.inputCredit(nextUnitSeq: 1, prefetch: false, epoch: 0))
        await Task.yield()
        #expect(runtime.pushedAudioUnits == [pcm])
    }

    @Test func switchModelUnloadsLoadedBundleBeforeSelectingNewProfile() async throws {
        let runtime = AsyncDelayedRuntime()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: FakeMediaHost(), platformVerified: runtime.capabilities,
                                       deviceMemoryBytes: 32 * UnifiedMemoryEstimator.bytesPerGiB)
        try await store.loadModel(.init(directoryURL: URL(fileURLWithPath: "/tmp/m"),
                                        modelFilename: "MiniCPM-o-4_5-Q4_K_M.gguf", params: store.params))
        try await store.switchModel(to: ModelCatalog.text15B)
        #expect(runtime.unloadCount == 1)
        #expect(store.selectedModel == ModelCatalog.text15B)
    }

    @Test func waveSamplesDriveUserSpeakingAndOverlapTurnStates() async throws {
        let runtime = AsyncDelayedRuntime()
        let media = FakeMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media, platformVerified: runtime.capabilities)

        try await store.loadModel(.init(directoryURL: URL(fileURLWithPath: "/tmp/m"),
                                        modelFilename: "MiniCPM-o-4_5-Q4_K_M.gguf", params: store.params))
        try await store.startLiveSession()
        #expect(store.turnState == .listening)

        media.onWaveSample?(WaveLevelSample(you: 0.25, model: 0.0))
        #expect(store.turnState == .userSpeaking)

        runtime.onEvent?(.decision(kind: .speak, text: "回应中", kv: nil, metrics: nil, unitSeq: 1, epoch: 0))
        media.onWaveSample?(WaveLevelSample(you: 0.25, model: 0.22, overlap: true))
        #expect(store.turnState == .overlap)

        for _ in 0..<7 {
            media.onWaveSample?(WaveLevelSample(you: 0.0, model: 0.2))
        }
        #expect(store.turnState == .responding)
    }
}
