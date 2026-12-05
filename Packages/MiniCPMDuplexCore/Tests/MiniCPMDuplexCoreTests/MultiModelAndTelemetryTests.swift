import Foundation
import Testing
@testable import MiniCPMDuplexCore

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MultiModelAndTelemetryTests {
    private let attachment = TurnAttachment(filename: "chart.png", kind: .image, byteCount: 4096)

    private func makeLiveStore() async throws -> (DuplexSessionStore, FakeAssistantRuntime, FakeMediaHost) {
        let runtime = FakeAssistantRuntime()
        let media = FakeMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media, platformVerified: runtime.capabilities,
                                       simulatedMemoryCapGiB: 16)
        try await store.switchModel(to: ModelCatalog.omni45)
        try await store.startLiveSession()
        return (store, runtime, media)
    }

    @Test func inputCreditAdmitsOnlyLatestCapturedUnit() async throws {
        let (store, runtime, media) = try await makeLiveStore()
        let older = Data(repeating: 1, count: 32_000), latest = Data(repeating: 2, count: 32_000)
        let (pushes, pushed) = AsyncStream<Data>.makeStream()
        defer { pushed.finish() }
        runtime.onAudioPush = { pushed.yield($0) }
        media.simulateCapturedAudioUnit(older)
        media.simulateCapturedAudioUnit(latest)
        await Task.yield()
        #expect(runtime.pushedAudioUnits.isEmpty && !store.hasInputCredit)
        runtime.emit(.inputCredit(nextUnitSeq: 1, prefetch: false, epoch: 0))
        var received = pushes.makeAsyncIterator()
        #expect(await received.next() == latest)
        #expect(!store.hasInputCredit)
        media.simulateCapturedAudioUnit(older)
        runtime.emit(.inputCredit(nextUnitSeq: 1, prefetch: true, epoch: 0))
        #expect(!store.hasInputCredit)
        runtime.emit(.inputCredit(nextUnitSeq: 2, prefetch: true, epoch: 0))
        #expect(await received.next() == older)
        #expect(runtime.pushedAudioUnits == [latest, older])
        await store.endLiveSession()
    }

    @Test func playbackAcksDeduplicateAndFlushBeforeControlCommands() async throws {
        let (store, runtime, media) = try await makeLiveStore()
        media.onPlaybackFlush = { [unowned media] in media.simulatePlayedFramesAdvanced(unitSeq: 1, epoch: 0, playedFrames: 20) }
        runtime.onForceListen = { [unowned runtime] enabled in
            #expect(enabled && runtime.ackedPlaybacks.map(\.playedFrames) == [20])
        }
        try await store.setForceListen(true)
        try await store.setForceListen(true) // Flush reports the already acknowledged position again.
        #expect(store.forceListen && store.lastPlaybackAck?.playedFrames == 20)
        media.onPlaybackFlush = { [unowned media] in media.simulatePlayedFramesAdvanced(unitSeq: 1, epoch: 0, playedFrames: 30) }
        runtime.onInterrupt = { [unowned runtime] in #expect(runtime.ackedPlaybacks.map(\.playedFrames) == [20, 30]) }
        try await store.interruptResponse()
        #expect(runtime.interruptCount == 1 && store.currentEpoch == 1)
    }

    @Test func criticalPressureNeedsManualResumeEvenAfterRecovery() async throws {
        let (store, runtime, _) = try await makeLiveStore()
        await store.applySystemPressure(.critical)
        #expect(store.lifecycle == .paused && store.pauseReason == .thermalCritical && !store.isActivelyCapturing)
        #expect(runtime.suspendCount == 1)
        await #expect(throws: StoreActionRejection.manualResumeRequired) { try await store.userResumeFromPause() }
        await store.applySystemPressure(.nominal)
        #expect(store.lifecycle == .paused && runtime.resumeCount == 0)
        try await store.userResumeFromPause()
        #expect(store.lifecycle == .active && store.isActivelyCapturing && runtime.resumeCount == 1)
    }

    @Test func visionPreviewIsNotProofOfEncoding() async throws {
        let runtime = SimulationRuntime(), media = FakeMediaHost()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: media, simulatedMemoryCapGiB: 16)
        try await store.switchModel(to: ModelCatalog.omni45)
        try await store.startLiveSession()
        try await store.setVisionTier(.throttled, stride: 2)
        try store.setVisionChannel(.previewOnly)
        #expect(store.l1VisionStatus?.isPreviewActive == true && store.l1VisionStatus?.isModelSeeingFrames == false)
        try store.setVisionChannel(.screen1fps)
        media.simulateVisionCapture(screen: true)
        let pcm = Data(count: 32_000), image = Data([1])
        try await runtime.pushAudioUnit(pcm, imageJPEG: image, forceListen: false)
        #expect(store.latestMetrics?.visionFrame == .skippedThrottled && store.l1VisionStatus?.isModelSeeingFrames == false)
        try await runtime.pushAudioUnit(pcm, imageJPEG: image, forceListen: false)
        #expect(store.l1VisionStatus?.isModelSeeingFrames == true && store.nextCreditSeq == 3)
    }

    @Test func modelSwitchDrainsComputeAndPreservesThreadAndDraft() async throws {
        let (store, runtime, _) = try await makeLiveStore()
        runtime.emit(.decision(kind: .speak, text: "Live note", kv: nil, metrics: nil))
        await #expect(throws: StoreActionRejection.liveSessionBlocksGlobalSwitch) { try await store.switchModel(to: ModelCatalog.text15B) }
        #expect(runtime.selectedProfiles == [ModelCatalog.omni45])
        await store.endLiveSession()
        let transcript = store.transcript
        try #require(!transcript.isEmpty)
        store.draftText = "Sent"
        try await store.sendDraftMessage()
        let id = try #require(runtime.sentTurnRequests.last?.messageID)
        runtime.emit(.turnTextDelta(messageID: id, delta: "Partial", isThinking: false))
        store.draftText = "Unsent"
        store.attachDraftItemOrPrompt(attachment)
        let (drains, parked) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        runtime.onCancelTurn = { await withCheckedContinuation { parked.yield($0) } }
        async let switching: Void = store.switchModel(to: ModelCatalog.text15B)
        var waiting = drains.makeAsyncIterator()
        let release = try #require(await waiting.next())
        #expect(runtime.selectedProfiles == [ModelCatalog.omni45] && store.isGeneratingTurn)
        runtime.emit(.turnTextDelta(messageID: id, delta: "Ignored", isThinking: false))
        release.resume()
        try await switching
        #expect(runtime.cancelTurnCount == 1 && !store.isGeneratingTurn)
        #expect(store.messages.map(\.text) == ["Sent", "Partial"] && store.messages.last?.wasCancelled == true)
        #expect(store.transcript == transcript && store.draftText == "Unsent" && store.draftAttachments == [attachment])
        #expect(store.residentModelIDs == [ModelCatalog.text15B.id])
        #expect(store.selectedModel == ModelCatalog.text15B && store.place == .local)
    }

    @Test func capabilityGapsRequireConfirmation() async throws {
        let runtime = SimulationRuntime()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: FakeMediaHost(), simulatedMemoryCapGiB: 16)
        try await store.switchModel(to: ModelCatalog.text15B)
        try await store.requestStartLiveOrPrompt()
        #expect(store.capabilityGapPrompt?.missingCapability == .liveVoice && store.lifecycle == .idle)
        #expect(store.selectedModel == ModelCatalog.text15B && store.place == .local)
        try await store.confirmCapabilityGapSwitch()
        #expect(store.selectedModel == ModelCatalog.omni45 && store.lifecycle == .active && store.place == .local)
        await store.endLiveSession()

        try await store.switchModel(to: ModelCatalog.text15B)
        store.attachDraftItemOrPrompt(attachment)
        #expect(store.capabilityGapPrompt?.missingCapability == .turnBasedVisionDocs && store.selectedModel == ModelCatalog.text15B)
        #expect(store.place == .local)
        try await store.confirmCapabilityGapSwitch()
        #expect(store.selectedModel == ModelCatalog.vision1B && store.place == .local)
        #expect(store.draftAttachments == [attachment] && store.capabilityGapPrompt == nil)
    }

    @Test func memoryCapRejectsWithoutChangingPlaceOrProfile() async throws {
        let profile = ModelCatalog.vision35B, runtime = SimulationRuntime()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: FakeMediaHost(), simulatedMemoryCapGiB: 16)
        let rejection = StoreActionRejection.insufficientMemory(.modelTooLarge)
        #expect(UnifiedMemoryEstimator.assess(profile: profile, simulatedMemoryCapGiB: 16).level == .modelTooLarge)
        #expect(UnifiedMemoryEstimator.assess(profile: profile, simulatedMemoryCapGiB: 32).level == .tight)
        await #expect(throws: rejection) { try await runtime.selectModelProfile(profile) }
        await #expect(throws: rejection) { try await store.switchModel(to: profile) }
        #expect(store.place == .local && store.selectedModel == ModelCatalog.omni45 && runtime.selectedModel == ModelCatalog.omni45)
        store.simulatedMemoryCapGiB = 32
        try await store.switchModel(to: profile)
        store.simulatedMemoryCapGiB = 16
        await #expect(throws: rejection) {
            try await store.loadModel(.init(directoryURL: URL(fileURLWithPath: "/tmp/models"), modelFilename: "35B.gguf", params: store.params))
        }
        #expect(store.place == .local && store.selectedModel == profile)
    }

    @Test func simulatedStreamingCanCancelAndUpdatesBenchmarksOnCompletion() async throws {
        let runtime = SimulationRuntime()
        let store = DuplexSessionStore(runtime: runtime, mediaHost: FakeMediaHost(), simulatedMemoryCapGiB: 16)
        runtime.seedShowcaseHistory(into: store)
        #expect(store.telemetryHistory.count == 12 && Set(store.benchmarks.keys) == Set(ModelCatalog.all.map(\.id)))
        try await store.switchModel(to: ModelCatalog.text15B)
        let baseline = store.benchmarks[ModelCatalog.text15B.id]
        let forward = runtime.onEvent
        var cancellation: Task<Void, Never>?
        runtime.onEvent = { event in
            forward?(event)
            if case .turnTextDelta(_, _, false) = event, cancellation == nil {
                let partial = store.messages.last?.text
                cancellation = Task {
                    await store.cancelTurnGeneration()
                    #expect(store.messages.last?.text == partial)
                }
            }
        }
        store.draftText = "Write a Swift example"
        try await store.sendDraftMessage()
        await cancellation?.value
        runtime.onEvent = forward
        #expect(store.messages.last?.wasCancelled == true && store.messages.last?.text.isEmpty == false)
        #expect(store.messages.last?.thinkingText?.isEmpty == false && !store.isGeneratingTurn)
        #expect(store.benchmarks[ModelCatalog.text15B.id] == baseline && store.telemetryHistory.count == 12)

        store.draftText = "Write a Swift example again"
        try await store.sendDraftMessage()
        #expect(store.messages.last?.text.contains("```swift") == true && store.messages.last?.isStreaming == false)
        #expect(store.latestTurnMetrics?.tokensPerSec == 68 && store.telemetryHistory.count == 13)
        #expect(store.benchmarks[ModelCatalog.text15B.id]?.tokensPerSec == 68 && store.benchmarks[ModelCatalog.text15B.id] != baseline)
    }
}
