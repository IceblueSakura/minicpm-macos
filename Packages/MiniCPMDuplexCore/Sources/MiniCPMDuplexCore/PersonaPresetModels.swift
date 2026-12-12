import Foundation

// MARK: - Persona Presets & Natural-Language Attention Notes (`live-session.md` §1 & §声音库与场景人设体系)

/// Built-in default template for natural-language attention notes ("可以主动开口的情况").
public struct AttentionNoteTemplate: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let text: String

    public init(id: String, label: String, text: String) {
        self.id = id
        self.label = label
        self.text = text
    }

    /// Default templates defined in `live-session.md` §1 and `copy-i18n.md`.
    public static var defaults: [AttentionNoteTemplate] {
        [
            AttentionNoteTemplate(
                id: "sedentary-fatigue",
                label: CoreL10n.string("久坐与疲惫"),
                text: CoreL10n.string("连续坐了很久或看起来很疲惫时，提醒我休息。")
            ),
            AttentionNoteTemplate(
                id: "gestures-and-objects",
                label: CoreL10n.string("手势与实物"),
                text: CoreL10n.string("我对着镜头比划或举起东西时，直接回应。")
            )
        ]
    }

    public static var defaultTexts: [String] {
        defaults.map(\.text)
    }
}

/// Lightweight shareable persona preset (`PersonaPreset` in `information-architecture.md`).
/// Exported JSON carries only instructions and preset preferences — never conversations,
/// global user preferences, personal call names, or custom reference voices (`I10`).
public struct PersonaPresetItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var callName: String
    public var systemPrompt: String
    public var replyLanguage: String
    public var defaultVoice: String
    public var proactiveCooldownSeconds: Int
    public var routingPreference: String
    /// Natural-language conditions describing when the companion may speak up ("可以主动开口的情况").
    public var attentionNotes: [String]

    public init(
        id: String,
        title: String,
        callName: String = "",
        systemPrompt: String,
        replyLanguage: String = "跟随输入",
        defaultVoice: String = "温和自然",
        proactiveCooldownSeconds: Int = 45,
        routingPreference: String = "auto",
        attentionNotes: [String] = []
    ) {
        self.id = id
        self.title = title
        self.callName = callName
        self.systemPrompt = systemPrompt
        self.replyLanguage = replyLanguage
        self.defaultVoice = defaultVoice
        self.proactiveCooldownSeconds = proactiveCooldownSeconds
        self.routingPreference = routingPreference
        self.attentionNotes = Self.normalizedNotes(attentionNotes)
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, callName, systemPrompt, replyLanguage, defaultVoice
        case proactiveCooldownSeconds, routingPreference, attentionNotes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let decodedNotes = try c.decodeIfPresent([String].self, forKey: .attentionNotes)
        let fallbackNotes = id == "companion" ? AttentionNoteTemplate.defaultTexts : []
        self.init(
            id: id,
            title: try c.decode(String.self, forKey: .title),
            callName: try c.decodeIfPresent(String.self, forKey: .callName) ?? "",
            systemPrompt: try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? "",
            replyLanguage: try c.decodeIfPresent(String.self, forKey: .replyLanguage) ?? "跟随输入",
            defaultVoice: try c.decodeIfPresent(String.self, forKey: .defaultVoice) ?? "温和自然",
            proactiveCooldownSeconds: try c.decodeIfPresent(Int.self, forKey: .proactiveCooldownSeconds) ?? 45,
            routingPreference: try c.decodeIfPresent(String.self, forKey: .routingPreference) ?? "auto",
            attentionNotes: decodedNotes ?? fallbackNotes
        )
    }

    public static func normalizedNotes(_ notes: [String]) -> [String] {
        var seen: Set<String> = []
        var cleaned: [String] = []
        for note in notes {
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            cleaned.append(trimmed)
        }
        return cleaned
    }

    /// Returns a copy with an additional natural-language attention note appended (trimmed and deduplicated).
    public func addingAttentionNote(_ note: String) -> PersonaPresetItem {
        var copy = self
        copy.attentionNotes = Self.normalizedNotes(copy.attentionNotes + [note])
        return copy
    }

    /// Strips personal call names while keeping instructions and attention notes for safe single-file export (`I10`).
    public func sanitizedForExport() -> PersonaPresetItem {
        var copy = self
        copy.callName = ""
        copy.attentionNotes = Self.normalizedNotes(copy.attentionNotes)
        return copy
    }

    /// Assigns a fresh identifier and strips any personal call name on import.
    public func sanitizedForImport(newID: String = UUID().uuidString) -> PersonaPresetItem {
        var copy = sanitizedForExport()
        copy.id = newID
        return copy
    }

    /// Composes the effective live system prompt from call name, reply language, persona instruction, and attention notes.
    /// In `.quietObserver`, attention notes are explicitly marked context-only so the companion never speaks up on them alone.
    public static func composeLiveSystemPrompt(
        callName: String,
        replyLanguagePreference: String,
        systemPrompt: String,
        attentionNotes: [String],
        proactivityLevel: ProactivityLevel
    ) -> String {
        let name = callName.trimmingCharacters(in: .whitespacesAndNewlines)
        let style = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = normalizedNotes(attentionNotes)

        var parts: [String] = []
        if !name.isEmpty { parts.append("请称呼用户为「\(name)」。") }
        switch replyLanguagePreference {
        case "简体中文": parts.append("请优先使用简体中文回答。")
        case "英文优先": parts.append("Please reply in English unless asked otherwise.")
        default: break
        }
        if !style.isEmpty { parts.append(style) }
        if !notes.isEmpty {
            let bullets = notes.map { "- \($0)" }.joined(separator: "\n")
            switch proactivityLevel {
            case .proactive:
                parts.append("可以主动开口的情况（仅在合适时机简短开口）：\n\(bullets)")
            case .quietObserver:
                parts.append("以下关注说明仅用于理解语境，当前为克制观察档，不要据此主动开口：\n\(bullets)")
            }
        }
        return parts.joined(separator: "\n")
    }

    public static let defaults: [PersonaPresetItem] = [
        PersonaPresetItem(
            id: "companion",
            title: "日常伴侣",
            callName: "",
            systemPrompt: "请以克制自然、清晰有用的中文陪我处理日常问题与桌面事务。",
            replyLanguage: "跟随输入",
            defaultVoice: "温和自然",
            proactiveCooldownSeconds: 45,
            routingPreference: "auto",
            attentionNotes: AttentionNoteTemplate.defaultTexts
        ),
        PersonaPresetItem(
            id: "focus",
            title: "专注陪伴",
            callName: "",
            systemPrompt: "在我工作或学习时保持安静陪伴，回答尽量简短不打断思路。",
            replyLanguage: "跟随输入",
            defaultVoice: "温和自然",
            proactiveCooldownSeconds: 120,
            routingPreference: "auto",
            attentionNotes: [
                "我分心刷手机时，轻声提醒我回到手头的事。",
                AttentionNoteTemplate.defaults[0].text
            ]
        ),
        PersonaPresetItem(
            id: "tutor",
            title: "口语陪练",
            callName: "",
            systemPrompt: "请用自然地道的外语/双语陪我练习对话，指出关键表达后让我继续开口。",
            replyLanguage: "英文优先",
            defaultVoice: "清澈明亮",
            proactiveCooldownSeconds: 12,
            routingPreference: "omni"
        ),
        PersonaPresetItem(
            id: "doc",
            title: "文档导读",
            callName: "",
            systemPrompt: "请重点提炼文档结构、关键条款、数字差异与需人工复核的条目。",
            replyLanguage: "简体中文",
            defaultVoice: "沉稳播报",
            proactiveCooldownSeconds: 0,
            routingPreference: "text"
        ),
        PersonaPresetItem(
            id: "screen",
            title: "看屏讨论搭档",
            callName: "",
            systemPrompt: "围绕我共享或圈注的画面局部直接给诊断建议，不确定就先问清范围。",
            replyLanguage: "跟随输入",
            defaultVoice: "温和自然",
            proactiveCooldownSeconds: 45,
            routingPreference: "vision",
            attentionNotes: [AttentionNoteTemplate.defaults[1].text]
        ),
        PersonaPresetItem(
            id: "direct",
            title: "简洁直答",
            callName: "",
            systemPrompt: "请用最少废话直接给结论和可执行清单。",
            replyLanguage: "简体中文",
            defaultVoice: "沉稳播报",
            proactiveCooldownSeconds: 0,
            routingPreference: "auto"
        )
    ]
}
