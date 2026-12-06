import Foundation
import Observation

public enum ConversationDateGroup: String, CaseIterable, Identifiable, Sendable {
    case today = "今天"
    case yesterday = "昨天"
    case earlier = "更早"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class ConversationTimelineStore {
    public struct PendingConversationDeletion: Equatable, Sendable {
        public let summary: ConversationSummary
        let document: ConversationDocument
        let index: Int
    }

    @ObservationIgnored public let persistence: ConversationPersistenceStore

    public internal(set) var conversations: [ConversationSummary] = []
    public internal(set) var activeConversationID: UUID
    public internal(set) var liveConversationID: UUID?
    var liveSessionIsTemporary: Bool = false
    public var searchQuery: String = ""

    public var scene: SceneID = .work
    public var isTemporary: Bool = false
    public var draftText: String = ""
    public var draftAttachments: [TurnAttachment] = []
    public internal(set) var timeline: [TimelineEntry] = []
    public internal(set) var lastRecording: DualTrackRecordingRef?
    public internal(set) var pendingDeletionRecording: DualTrackRecordingRef?
    public internal(set) var pendingDeletionConversation: PendingConversationDeletion?

    var activeTurnID: UUID?
    var isCancellingTurn = false
    @ObservationIgnored private var activeTitle: String = "新对话"
    @ObservationIgnored private var activeCreatedAt: Date = .now
    @ObservationIgnored private var activeUpdatedAt: Date = .now
    @ObservationIgnored private var activeLastSummary: LiveSessionSummary?
    @ObservationIgnored private var persistedIDs: Set<UUID> = []
    @ObservationIgnored private var inMemoryDocuments: [UUID: ConversationDocument] = [:]

    public init(persistenceDirectory: URL? = nil) {
        let persistence = ConversationPersistenceStore(directory: persistenceDirectory)
        self.persistence = persistence
        let index = persistence.loadIndex()
        self.conversations = index
        self.persistedIDs = Set(index.map(\.id))

        if let first = index.first, let doc = persistence.loadDocument(id: first.id) {
            self.activeConversationID = doc.id
            self.inMemoryDocuments[doc.id] = doc
            self.apply(document: doc)
        } else {
            let fresh = ConversationDocument()
            self.activeConversationID = fresh.id
            self.apply(document: fresh)
            self.conversations = [fresh.summary]
        }
    }

    public var messages: [TurnMessage] {
        timeline.compactMap {
            if case .turnMessage(let msg) = $0 { return msg }
            return nil
        }
    }

    public var transcript: [LiveTranscriptEntry] {
        timeline.compactMap {
            if case .liveEntry(let entry) = $0 { return entry }
            return nil
        }
    }

    public var isGeneratingTurn: Bool { activeTurnID != nil || isCancellingTurn }

    public var isViewingOtherConversationDuringLive: Bool {
        liveConversationID != nil && liveConversationID != activeConversationID
    }

    public var filteredConversations: [ConversationSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return conversations }
        return conversations.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    public func groupedFilteredConversations(now: Date = .now) -> [(group: ConversationDateGroup, items: [ConversationSummary])] {
        let calendar = Calendar.current
        var buckets: [ConversationDateGroup: [ConversationSummary]] = [:]
        for item in filteredConversations {
            let group: ConversationDateGroup
            if calendar.isDateInToday(item.updatedAt) || item.updatedAt > now {
                group = .today
            } else if calendar.isDateInYesterday(item.updatedAt) {
                group = .yesterday
            } else {
                group = .earlier
            }
            buckets[group, default: []].append(item)
        }
        return ConversationDateGroup.allCases.compactMap { group in
            guard let items = buckets[group], !items.isEmpty else { return nil }
            return (group, items)
        }
    }

    public func setTemporary(_ temporary: Bool) {
        guard isTemporary != temporary else { return }
        isTemporary = temporary
        if temporary {
            if currentDocumentSnapshot().isEmptyContent && !persistedIDs.contains(activeConversationID) {
                conversations.removeAll { $0.id == activeConversationID }
            }
        } else {
            let doc = currentDocumentSnapshot()
            updateSummary(inList: doc.summary, persist: !doc.isEmptyContent && persistence.directory != nil)
        }
    }

    public func createNewConversation(isTemporary: Bool = false, scene: SceneID? = nil) {
        commitCurrentBeforeSwitch()
        let resolvedScene = scene ?? self.scene
        self.scene = resolvedScene
        let fresh = ConversationDocument(scene: resolvedScene)
        activeConversationID = fresh.id
        self.isTemporary = isTemporary
        apply(document: fresh)
        if !isTemporary {
            conversations.insert(fresh.summary, at: 0)
        }
    }

    public func clearAllConversations(
        makeTemporary: Bool = false,
        defaultScene: SceneID? = nil,
        reclaimRecording: (DualTrackRecordingRef) -> Void
    ) {
        var reclaimed: [UUID: DualTrackRecordingRef] = [:]
        for ref in [pendingDeletionConversation?.document.lastRecording, pendingDeletionRecording, lastRecording].compactMap({ $0 }) {
            reclaimed[ref.id] = ref
        }
        for summary in conversations {
            if let ref = summary.lastRecording { reclaimed[ref.id] = ref }
        }
        for doc in inMemoryDocuments.values {
            if let ref = doc.lastRecording { reclaimed[ref.id] = ref }
        }
        for ref in reclaimed.values {
            reclaimRecording(ref)
        }

        pendingDeletionConversation = nil
        pendingDeletionRecording = nil
        persistedIDs.removeAll()
        inMemoryDocuments.removeAll()
        persistence.deleteAllDocuments()

        let resolvedScene = defaultScene ?? scene
        scene = resolvedScene
        let fresh = ConversationDocument(scene: resolvedScene)
        activeConversationID = fresh.id
        isTemporary = makeTemporary
        apply(document: fresh)
        conversations = makeTemporary ? [] : [fresh.summary]
    }

    public func selectConversation(_ id: UUID) {
        guard id != activeConversationID else { return }
        guard let idx = conversations.firstIndex(where: { $0.id == id }) else { return }
        commitCurrentBeforeSwitch()
        isTemporary = false
        activeConversationID = id
        if let doc = inMemoryDocuments[id] ?? persistence.loadDocument(id: id) {
            inMemoryDocuments[id] = doc
            apply(document: doc)
        } else {
            let summary = conversations[idx]
            apply(document: ConversationDocument(id: summary.id, title: summary.title, scene: summary.scene,
                                                 createdAt: summary.createdAt, updatedAt: summary.updatedAt,
                                                 lastRecording: summary.lastRecording))
        }
    }

    public func returnToLiveConversation() {
        guard let liveID = liveConversationID else { return }
        selectConversation(liveID)
    }

    public func deleteConversation(_ id: UUID, reclaimRecording: (DualTrackRecordingRef) -> Void) throws {
        guard liveConversationID != id else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        if pendingDeletionConversation != nil {
            commitConversationDeletion(reclaimRecording: reclaimRecording)
        }
        let doc: ConversationDocument
        if id == activeConversationID {
            doc = currentDocumentSnapshot()
        } else {
            doc = inMemoryDocuments[id] ?? persistence.loadDocument(id: id) ?? ConversationDocument(
                id: conversations[index].id,
                title: conversations[index].title,
                scene: conversations[index].scene,
                createdAt: conversations[index].createdAt,
                updatedAt: conversations[index].updatedAt,
                lastRecording: conversations[index].lastRecording
            )
        }
        let summary = conversations.remove(at: index)
        pendingDeletionConversation = PendingConversationDeletion(summary: summary, document: doc, index: index)

        if id == activeConversationID {
            if let next = conversations.first {
                activeConversationID = next.id
                isTemporary = false
                if let nextDoc = inMemoryDocuments[next.id] ?? persistence.loadDocument(id: next.id) {
                    inMemoryDocuments[next.id] = nextDoc
                    apply(document: nextDoc)
                } else {
                    apply(document: ConversationDocument(id: next.id, title: next.title, scene: next.scene,
                                                         createdAt: next.createdAt, updatedAt: next.updatedAt,
                                                         lastRecording: next.lastRecording))
                }
            } else {
                let fresh = ConversationDocument(scene: scene)
                activeConversationID = fresh.id
                isTemporary = false
                apply(document: fresh)
                conversations = [fresh.summary]
            }
        }
        savePersistedIndex()
    }

    public func undoConversationDeletion() {
        guard let pending = pendingDeletionConversation else { return }
        pendingDeletionConversation = nil
        let targetIndex = min(pending.index, conversations.count)
        conversations.insert(pending.summary, at: targetIndex)
        savePersistedIndex()
    }

    public func commitConversationDeletion(reclaimRecording: (DualTrackRecordingRef) -> Void) {
        guard let pending = pendingDeletionConversation else { return }
        pendingDeletionConversation = nil
        persistedIDs.remove(pending.summary.id)
        inMemoryDocuments.removeValue(forKey: pending.summary.id)
        persistence.deleteDocument(id: pending.summary.id)
        if let rec = pending.document.lastRecording {
            reclaimRecording(rec)
        }
        savePersistedIndex()
    }

    // MARK: - Timeline Mutations & Persistence

    func appendTurnMessage(_ message: TurnMessage) {
        timeline.append(.turnMessage(message))
        if message.role == .user, activeTitle == "新对话" {
            updateTitleIfNeeded(from: message.text)
        }
        touchAndPersistActiveIfOrdinary()
    }

    func mutateTurnMessage(at index: Int, _ body: (inout TurnMessage) -> Void) {
        guard timeline.indices.contains(index), case .turnMessage(var message) = timeline[index] else { return }
        body(&message)
        timeline[index] = .turnMessage(message)
        if !message.isStreaming {
            touchAndPersistActiveIfOrdinary()
        }
    }

    func removeTrailingTurnPair() {
        guard timeline.count >= 2 else { return }
        timeline.removeLast(2)
        touchAndPersistActiveIfOrdinary()
    }

    func activeTurnIndex(for id: UUID) -> Int? {
        guard id == activeTurnID, let index = timeline.indices.last,
              case .turnMessage(let msg) = timeline[index], msg.id == id else { return nil }
        return index
    }

    func appendLiveEntry(_ entry: LiveTranscriptEntry) {
        let targetIsTemporary = (liveConversationID == nil || liveConversationID == activeConversationID)
            ? isTemporary
            : liveSessionIsTemporary
        guard !targetIsTemporary else { return }
        if let liveID = liveConversationID, liveID != activeConversationID {
            var doc = inMemoryDocuments[liveID] ?? persistence.loadDocument(id: liveID) ?? ConversationDocument(id: liveID)
            doc.timeline.append(.liveEntry(entry))
            doc.updatedAt = .now
            if doc.title == "新对话" {
                doc.title = titleSuggestion(for: entry) ?? "实时对话"
            }
            inMemoryDocuments[doc.id] = doc
            persistedIDs.insert(doc.id)
            if persistence.directory != nil {
                persistence.saveDocument(doc)
            }
            updateSummary(inList: doc.summary, persist: persistence.directory != nil)
            return
        }
        timeline.append(.liveEntry(entry))
        if activeTitle == "新对话" {
            activeTitle = titleSuggestion(for: entry) ?? "实时对话"
        }
        touchAndPersistActiveIfOrdinary()
    }

    func recordLiveCompletion(recording: DualTrackRecordingRef?, summary: LiveSessionSummary?, wasTemporary: Bool) {
        if wasTemporary {
            removeTemporaryTranscript()
            lastRecording = nil
            return
        }
        if let liveID = liveConversationID, liveID != activeConversationID {
            var doc = inMemoryDocuments[liveID] ?? persistence.loadDocument(id: liveID) ?? ConversationDocument(id: liveID)
            if let recording { doc.lastRecording = recording }
            if let summary { doc.lastSummary = summary }
            doc.updatedAt = .now
            inMemoryDocuments[doc.id] = doc
            persistedIDs.insert(doc.id)
            if persistence.directory != nil {
                persistence.saveDocument(doc)
            }
            updateSummary(inList: doc.summary, persist: persistence.directory != nil)
            return
        }
        if let recording { lastRecording = recording }
        if let summary { activeLastSummary = summary }
        touchAndPersistActiveIfOrdinary()
    }

    func removeTemporaryTranscript() {
        timeline.removeAll {
            if case .liveEntry = $0 { return true }
            return false
        }
    }

    func persistActiveIfOrdinary() {
        touchAndPersistActiveIfOrdinary()
    }

    // MARK: - Private Helpers

    private func commitCurrentBeforeSwitch() {
        if isTemporary {
            // I5: leaving a temporary conversation discards everything with zero disk touch.
            timeline.removeAll()
            draftText = ""
            draftAttachments.removeAll()
            lastRecording = nil
            pendingDeletionRecording = nil
            activeLastSummary = nil
            return
        }
        let doc = currentDocumentSnapshot()
        if !doc.isEmptyContent || persistedIDs.contains(doc.id) {
            saveOrdinary(doc)
        } else {
            conversations.removeAll { $0.id == doc.id }
        }
    }

    private func apply(document: ConversationDocument) {
        activeTitle = document.title
        scene = document.scene
        activeCreatedAt = document.createdAt
        activeUpdatedAt = document.updatedAt
        timeline = document.timeline
        draftText = document.draftText
        draftAttachments = document.draftAttachments
        lastRecording = document.lastRecording
        activeLastSummary = document.lastSummary
        pendingDeletionRecording = nil
    }

    private func currentDocumentSnapshot() -> ConversationDocument {
        ConversationDocument(
            id: activeConversationID,
            title: activeTitle,
            scene: scene,
            createdAt: activeCreatedAt,
            updatedAt: activeUpdatedAt,
            timeline: timeline,
            draftText: draftText,
            draftAttachments: draftAttachments,
            lastRecording: lastRecording,
            lastSummary: activeLastSummary
        )
    }

    private func touchAndPersistActiveIfOrdinary() {
        guard !isTemporary else { return }
        activeUpdatedAt = .now
        let doc = currentDocumentSnapshot()
        if doc.isEmptyContent && !persistedIDs.contains(doc.id) {
            updateSummary(inList: doc.summary, persist: false)
            return
        }
        saveOrdinary(doc)
    }

    private func saveOrdinary(_ doc: ConversationDocument) {
        persistedIDs.insert(doc.id)
        inMemoryDocuments[doc.id] = doc
        if persistence.directory != nil {
            persistence.saveDocument(doc)
        }
        updateSummary(inList: doc.summary, persist: persistence.directory != nil)
    }

    private func updateSummary(inList summary: ConversationSummary, persist: Bool) {
        if let idx = conversations.firstIndex(where: { $0.id == summary.id }) {
            conversations[idx] = summary
        } else {
            conversations.insert(summary, at: 0)
        }
        conversations.sort { $0.updatedAt > $1.updatedAt }
        if persist { savePersistedIndex() }
    }

    private func savePersistedIndex() {
        let ordinarySummaries = conversations.filter { persistedIDs.contains($0.id) }
        persistence.saveIndex(ordinarySummaries)
    }

    private func updateTitleIfNeeded(from raw: String) {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        activeTitle = String(clean.prefix(28))
    }

    private func titleSuggestion(for entry: LiveTranscriptEntry) -> String? {
        switch entry.kind {
        case .userNote(_, let text, _), .model(let text, _):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : String(clean.prefix(24))
        case .gap:
            return nil
        }
    }
}
