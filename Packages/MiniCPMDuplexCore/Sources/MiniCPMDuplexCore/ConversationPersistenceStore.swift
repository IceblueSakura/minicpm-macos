import Foundation

public struct ConversationSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var title: String
    public var scene: SceneID
    public let createdAt: Date
    public var updatedAt: Date
    public var messageCount: Int
    public var lastRecording: DualTrackRecordingRef?

    public init(
        id: UUID = UUID(),
        title: String = "新对话",
        scene: SceneID = .work,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        messageCount: Int = 0,
        lastRecording: DualTrackRecordingRef? = nil
    ) {
        self.id = id
        self.title = title
        self.scene = scene
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messageCount = messageCount
        self.lastRecording = lastRecording
    }
}

public struct ConversationDocument: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var title: String
    public var scene: SceneID
    public let createdAt: Date
    public var updatedAt: Date
    public var timeline: [TimelineEntry]
    public var draftText: String
    public var draftAttachments: [TurnAttachment]
    public var lastRecording: DualTrackRecordingRef?
    public var lastSummary: LiveSessionSummary?

    public init(
        id: UUID = UUID(),
        title: String = "新对话",
        scene: SceneID = .work,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        timeline: [TimelineEntry] = [],
        draftText: String = "",
        draftAttachments: [TurnAttachment] = [],
        lastRecording: DualTrackRecordingRef? = nil,
        lastSummary: LiveSessionSummary? = nil
    ) {
        self.id = id
        self.title = title
        self.scene = scene
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.timeline = timeline
        self.draftText = draftText
        self.draftAttachments = draftAttachments
        self.lastRecording = lastRecording
        self.lastSummary = lastSummary
    }

    public var isEmptyContent: Bool {
        timeline.isEmpty &&
            draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            draftAttachments.isEmpty &&
            lastRecording == nil
    }

    public var summary: ConversationSummary {
        ConversationSummary(
            id: id,
            title: title,
            scene: scene,
            createdAt: createdAt,
            updatedAt: updatedAt,
            messageCount: timeline.count,
            lastRecording: lastRecording
        )
    }
}

extension LiveSessionSummary: Codable {
    private enum CodingKeys: String, CodingKey {
        case firstAudioMs, decisionP50Ms, decisionP95Ms, droppedTurns, kvPeakUsed
        case totalUnits, speakUnits, listenUnits, listenWithTailUnits, unitTotalP50Ms, unitTotalP95Ms
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            firstAudioMs: try c.decodeIfPresent(Double.self, forKey: .firstAudioMs),
            decisionP50Ms: try c.decodeIfPresent(Double.self, forKey: .decisionP50Ms),
            decisionP95Ms: try c.decodeIfPresent(Double.self, forKey: .decisionP95Ms),
            droppedTurns: try c.decodeIfPresent(Int.self, forKey: .droppedTurns),
            kvPeakUsed: try c.decodeIfPresent(Int.self, forKey: .kvPeakUsed),
            totalUnits: try c.decodeIfPresent(UInt64.self, forKey: .totalUnits),
            speakUnits: try c.decodeIfPresent(UInt64.self, forKey: .speakUnits),
            listenUnits: try c.decodeIfPresent(UInt64.self, forKey: .listenUnits),
            listenWithTailUnits: try c.decodeIfPresent(UInt64.self, forKey: .listenWithTailUnits),
            unitTotalP50Ms: try c.decodeIfPresent(Double.self, forKey: .unitTotalP50Ms),
            unitTotalP95Ms: try c.decodeIfPresent(Double.self, forKey: .unitTotalP95Ms)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(firstAudioMs, forKey: .firstAudioMs)
        try c.encodeIfPresent(decisionP50Ms, forKey: .decisionP50Ms)
        try c.encodeIfPresent(decisionP95Ms, forKey: .decisionP95Ms)
        try c.encodeIfPresent(droppedTurns, forKey: .droppedTurns)
        try c.encodeIfPresent(kvPeakUsed, forKey: .kvPeakUsed)
        try c.encodeIfPresent(totalUnits, forKey: .totalUnits)
        try c.encodeIfPresent(speakUnits, forKey: .speakUnits)
        try c.encodeIfPresent(listenUnits, forKey: .listenUnits)
        try c.encodeIfPresent(listenWithTailUnits, forKey: .listenWithTailUnits)
        try c.encodeIfPresent(unitTotalP50Ms, forKey: .unitTotalP50Ms)
        try c.encodeIfPresent(unitTotalP95Ms, forKey: .unitTotalP95Ms)
    }
}

/// Atomic per-conversation JSON persistence. Never writes temporary conversations (I5)
/// and gracefully skips corrupt files without affecting valid sessions.
@MainActor
public final class ConversationPersistenceStore {
    public let directory: URL?
    private let manager = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(directory: URL?) {
        self.directory = directory
    }

    public func loadIndex() -> [ConversationSummary] {
        guard let directory else { return [] }
        let indexURL = directory.appendingPathComponent("index.json")
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? decoder.decode([ConversationSummary].self, from: data) {
            return decoded.sorted { $0.updatedAt > $1.updatedAt }
        }
        guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return []
        }
        var recovered: [ConversationSummary] = []
        for url in files where url.pathExtension == "json" && url.lastPathComponent != "index.json" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let doc = loadDocument(id: id) else { continue }
            recovered.append(doc.summary)
        }
        return recovered.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func loadDocument(id: UUID) -> ConversationDocument? {
        guard let directory else { return nil }
        let url = documentURL(directory: directory, id: id)
        guard let data = try? Data(contentsOf: url),
              let doc = try? decoder.decode(ConversationDocument.self, from: data),
              doc.id == id else {
            return nil
        }
        return doc
    }

    public func saveDocument(_ doc: ConversationDocument) {
        guard let directory else { return }
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(doc)
            try data.write(to: documentURL(directory: directory, id: doc.id), options: .atomic)
        } catch {}
    }

    public func saveIndex(_ summaries: [ConversationSummary]) {
        guard let directory else { return }
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(summaries)
            try data.write(to: directory.appendingPathComponent("index.json"), options: .atomic)
        } catch {}
    }

    public func deleteDocument(id: UUID) {
        guard let directory else { return }
        try? manager.removeItem(at: documentURL(directory: directory, id: id))
    }

    public func deleteAllDocuments() {
        guard let directory,
              let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return
        }
        for url in files where url.pathExtension == "json" {
            try? manager.removeItem(at: url)
        }
    }

    private func documentURL(directory: URL, id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }
}
