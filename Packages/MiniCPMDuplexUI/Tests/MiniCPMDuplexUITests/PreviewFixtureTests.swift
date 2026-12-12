import Foundation
import MiniCPMDuplexCore
@testable import MiniCPMDuplexUI
import Testing

/// Guards the Xcode Preview fixtures: if store gating changes, a scenario must fail here
/// instead of silently rendering an empty or wrong state in previews.
@MainActor
@Suite("Preview fixture scenarios reach their intended store states")
struct PreviewFixtureTests {
    private func seeded(_ scenario: PreviewScenario) async -> DuplexSessionStore {
        let store = PreviewFixtures.makeStore(scenario)
        await PreviewFixtures.seedAsync(scenario, into: store)
        return store
    }

    private func isLoaded(_ store: DuplexSessionStore) -> Bool {
        if case .loaded = store.bundleState { return true }
        return false
    }

    @Test func noModelStaysUnloaded() async {
        let store = await seeded(.noModel)
        #expect(!isLoaded(store))
        #expect(store.timeline.isEmpty)
    }

    /// Mirrors a real first launch: lands on the pinned Today stream with no topic chats.
    @Test func readyIsLoadedAndEmpty() async {
        let store = await seeded(.ready)
        #expect(isLoaded(store))
        #expect(store.isViewingAmbientStream)
        #expect(store.conversations.isEmpty)
        #expect(store.timeline.isEmpty)
    }

    @Test func conversationShowsTodayHistoryTopicsAndReminder() async {
        let store = await seeded(.conversation)
        #expect(isLoaded(store))
        #expect(store.isViewingAmbientStream)
        #expect(store.messages.count == 4)
        #expect(store.conversations.count == 2)
        #expect(store.reminders.items.count == 1)
        #expect(!store.isGeneratingTurn)
    }

    @Test func generatingLeavesTopicReplyStreaming() async {
        let store = await seeded(.generating)
        #expect(store.isGeneratingTurn)
        #expect(!store.isViewingAmbientStream)
        #expect(store.messages.last?.role == .assistant)
        #expect(store.messages.last?.isStreaming == true)
        #expect(store.messages.last?.text.isEmpty == false)
    }

    @Test func ambientConversationOpensTheWindow() async {
        let store = await seeded(.ambientConversation)
        #expect(store.lifecycle == .active)
        #expect(store.liveSessionKind == .ambientListening)
        #expect(store.isConversationActive)
        #expect(store.turnState == .listening)
    }

    @Test func deskAwayShowsCameraL1AndSoftAwayState() async {
        let store = await seeded(.deskAway)
        #expect(store.presenceSensingEnabled)
        #expect(store.hardwareCapture.cameraSending)
        #expect(store.deskPresence.isAway)
        #expect(store.turnState == .away)
    }

    @Test func dueReminderSurfacesCardFirstOverlay() async {
        let store = await seeded(.dueReminder)
        #expect(store.activeDueReminderOverlays.count == 1)
    }

    @Test func liveSessionIsActive() async {
        let store = await seeded(.live)
        #expect(store.lifecycle == .active)
        #expect(store.isLiveNonEnded)
    }

    @Test func previewDownloadMarksInstalledInMemory() async {
        let manifest = ModelDownloadManifest(
            profileID: ModelCatalog.ocr10.id,
            files: [ModelDownloadFile(path: "ocr.gguf", bytes: 100)],
            sources: [URL(string: "https://models.example/ocr")!]
        )
        let center = ModelDownloadCenter(
            manifests: [manifest],
            transport: PreviewDownloadTransport(step: 1.0),
            networkLog: NetworkActivityLog(),
            isOffline: { false }
        )
        #expect(!center.hasInMemoryInstalledModel(manifest.profileID))
        await center.start(manifest.profileID)
        for _ in 0..<200 where center.status(for: manifest.profileID)?.isActive != false {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(center.status(for: manifest.profileID) == .finished)
        #expect(center.hasInMemoryInstalledModel(manifest.profileID))
    }
}
