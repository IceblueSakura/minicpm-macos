import Foundation

public enum ModelFamily: String, CaseIterable, Identifiable, Codable, Sendable {
    case textCode, visionDocs, ocrDocs, omniDuplex

    public var id: String { rawValue }
    public var roleTitle: String {
        switch self {
        case .textCode: CoreL10n.string("文字与文档")
        case .visionDocs: CoreL10n.string("高清视觉与相册")
        case .ocrDocs: CoreL10n.string("文档解析")
        case .omniDuplex: CoreL10n.string("全双工语音与看屏")
        }
    }
    public var symbolName: String {
        switch self {
        case .textCode: "chevron.left.forwardslash.chevron.right"
        case .visionDocs: "photo.on.rectangle.angled"
        case .ocrDocs: "doc.text.viewfinder"
        case .omniDuplex: "waveform"
        }
    }
}

public struct ModelProfile: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let shortName: String
    public let family: ModelFamily
    private let storedSummary: String
    private let storedParameterLabel: String
    public let quantizationLabel: String
    public let estimatedWeightBytes: UInt64
    public let estimatedVisionEncoderBytes: UInt64
    public let contextLengthMax: Int
    public let capabilities: Set<RuntimeCapability>
    private let storedAvailabilityNote: String?

    /// Dynamically localized summary for built-in catalog profiles so switching interface language updates live.
    public var summary: String {
        switch id {
        case ModelCatalog.omni45.id: CoreL10n.string("能听、能看、能随时插话的实时语音助手。")
        case ModelCatalog.text15B.id: CoreL10n.string("适合写文案、写代码与阅读长文本。")
        case ModelCatalog.vision1B.id: CoreL10n.string("轻量快速识图、看截图与文字提取。")
        case ModelCatalog.vision35B.id: CoreL10n.string("适合复杂图表、文档和细节丰富的图片。")
        case ModelCatalog.ocr10.id: CoreL10n.string("扫描 PDF、票据、表格与公式转 Markdown。")
        case ModelCatalog.sala9B.id: CoreL10n.string("百页长文档与超长对话低内存精读。")
        default: storedSummary
        }
    }

    public var parameterLabel: String {
        switch id {
        case ModelCatalog.omni45.id: CoreL10n.string("9.4B 全模态")
        case ModelCatalog.text15B.id: CoreL10n.string("15B MoE · 2.5B 激活")
        case ModelCatalog.vision1B.id: CoreL10n.string("1.5B 轻量视觉")
        case ModelCatalog.vision35B.id: CoreL10n.string("35B MoE · 3B 激活")
        case ModelCatalog.ocr10.id: CoreL10n.string("1.3B 精准 OCR")
        case ModelCatalog.sala9B.id: CoreL10n.string("9B 混合注意力")
        default: storedParameterLabel
        }
    }

    public var availabilityNote: String? {
        guard storedAvailabilityNote != nil else { return nil }
        if id == ModelCatalog.sala9B.id {
            return CoreL10n.string("后续版本开放")
        }
        return storedAvailabilityNote
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, shortName, family
        case storedSummary = "summary"
        case storedParameterLabel = "parameterLabel"
        case quantizationLabel, estimatedWeightBytes, estimatedVisionEncoderBytes, contextLengthMax, capabilities
        case storedAvailabilityNote = "availabilityNote"
    }

    public init(
        id: String, displayName: String, shortName: String, family: ModelFamily, summary: String,
        parameterLabel: String, quantizationLabel: String, estimatedWeightBytes: UInt64,
        estimatedVisionEncoderBytes: UInt64, contextLengthMax: Int, capabilities: Set<RuntimeCapability>,
        availabilityNote: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.shortName = shortName
        self.family = family
        self.storedSummary = summary
        self.storedParameterLabel = parameterLabel
        self.quantizationLabel = quantizationLabel
        self.estimatedWeightBytes = estimatedWeightBytes
        self.estimatedVisionEncoderBytes = estimatedVisionEncoderBytes
        self.contextLengthMax = contextLengthMax
        self.capabilities = capabilities
        self.storedAvailabilityNote = availabilityNote
    }
}

public enum ModelCatalog {
    public static let omni45 = ModelProfile(
        id: "minicpm-o-4.5", displayName: "MiniCPM-o 4.5", shortName: "o 4.5", family: .omniDuplex,
        summary: "能听、能看、能随时插话的实时语音助手。", parameterLabel: "9.4B 全模态", quantizationLabel: "Q4_K_M",
        estimatedWeightBytes: 3_650_000_000, estimatedVisionEncoderBytes: 1_180_000_000, contextLengthMax: 8192,
        capabilities: [.liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .voiceCloning,
                       .turnBasedText, .turnBasedVisionDocs, .localDirectoryImport]
    )
    public static let text15B = ModelProfile(
        id: "minicpm5-15b-a2.5b", displayName: "MiniCPM5 15B-A2.5B", shortName: "CPM5 15B", family: .textCode,
        summary: "适合写文案、写代码与阅读长文本。", parameterLabel: "15B MoE · 2.5B 激活", quantizationLabel: "Q4_K_M",
        estimatedWeightBytes: 9_400_000_000, estimatedVisionEncoderBytes: 0, contextLengthMax: 131072,
        capabilities: [.turnBasedText, .localDirectoryImport]
    )
    public static let vision1B = ModelProfile(
        id: "minicpm-v-4.7-1b", displayName: "MiniCPM-V 4.7 1B", shortName: "V 4.7 1B", family: .visionDocs,
        summary: "轻量快速识图、看截图与文字提取。", parameterLabel: "1.5B 轻量视觉", quantizationLabel: "Q4_K_M",
        estimatedWeightBytes: 1_550_000_000, estimatedVisionEncoderBytes: 450_000_000, contextLengthMax: 32768,
        capabilities: [.turnBasedText, .turnBasedVisionDocs, .localDirectoryImport]
    )
    public static let vision35B = ModelProfile(
        id: "minicpm-v-4.7-35b-a3b", displayName: "MiniCPM-V 4.7 35B-A3B", shortName: "V 4.7 35B", family: .visionDocs,
        summary: "适合复杂图表、文档和细节丰富的图片。", parameterLabel: "35B MoE · 3B 激活", quantizationLabel: "MXFP4",
        estimatedWeightBytes: 22_600_000_000, estimatedVisionEncoderBytes: 1_200_000_000, contextLengthMax: 32768,
        capabilities: [.turnBasedText, .turnBasedVisionDocs, .localDirectoryImport]
    )
    public static let ocr10 = ModelProfile(
        id: "minicpm-ocr-1.0", displayName: "MiniCPM-OCR 1.0", shortName: "OCR 1.0", family: .ocrDocs,
        summary: "扫描 PDF、票据、表格与公式转 Markdown。",
        parameterLabel: "1.3B 精准 OCR", quantizationLabel: "Q4_K_M",
        estimatedWeightBytes: 950_000_000, estimatedVisionEncoderBytes: 350_000_000, contextLengthMax: 16384,
        capabilities: [.turnBasedText, .turnBasedVisionDocs, .localDirectoryImport]
    )
    public static let sala9B = ModelProfile(
        id: "minicpm-sala-9b", displayName: "MiniCPM-SALA 9B", shortName: "SALA 9B", family: .textCode,
        summary: "百页长文档与超长对话低内存精读。",
        parameterLabel: "9B 混合注意力", quantizationLabel: "Q4_K_M",
        estimatedWeightBytes: 5_800_000_000, estimatedVisionEncoderBytes: 0, contextLengthMax: 262144,
        capabilities: [.turnBasedText, .localDirectoryImport],
        availabilityNote: "后续版本开放"
    )
    public static let all = [omni45, text15B, ocr10, sala9B, vision1B, vision35B]
    public static let allCapabilities: Set<RuntimeCapability> = Set(all.flatMap(\.capabilities))
}

public enum MemoryFitLevel: String, Sendable, Equatable {
    case fits, tight, contextTooLong, modelTooLarge
}

public enum MemoryFitConstraint: Sendable, Equatable {
    case lowHeadroom, fixedMemoryExceedsBudget, invalidContextLength, contextExceedsBudget
    case modelContextLimit(maxTokens: Int)
}

public struct MemoryFitAssessment: Sendable, Equatable {
    public let level: MemoryFitLevel
    public let estimatedTotalBytes: UInt64
    public let safeBudgetBytes: UInt64
    public let deviceMemoryBytes: UInt64
    public let summaryText: String
    public let badgeLabel: String
    public let breakdown: UnifiedMemoryBreakdown
    public let constraint: MemoryFitConstraint?
    /// Largest positive context allowed by both the estimate and the model, or zero if none fits.
    public let contextTokensWithinBudget: Int

    /// Budget ruler uses physical (or explicitly simulated) capacity, not the safety threshold, as its axis.
    public func deviceFraction(for bytes: UInt64) -> Double {
        guard deviceMemoryBytes > 0 else { return 0 }
        return Double(min(bytes, deviceMemoryBytes)) / Double(deviceMemoryBytes)
    }
}

/// Planning estimates, not process or system measurements. `totalBytes` is the effective device cap.
/// `freeHeadroomBytes` is what remains inside the safe inference budget (not OS free memory).
public struct UnifiedMemoryBreakdown: Sendable, Equatable {
    public let weightsBytes: UInt64
    public let kvCacheBytes: UInt64
    public let multimodalEncodersBytes: UInt64
    public let appShellBytes: UInt64
    public let systemOtherBytes: UInt64
    public let freeHeadroomBytes: UInt64
    public let totalBytes: UInt64
    public let safeBudgetBytes: UInt64

    fileprivate var baseBytes: UInt64 {
        UnifiedMemoryEstimator.saturatingAdd(weightsBytes, multimodalEncodersBytes, appShellBytes)
    }
    var workloadBytes: UInt64 { UnifiedMemoryEstimator.saturatingAdd(baseBytes, kvCacheBytes) }
}

public enum UnifiedMemoryEstimator {
    public static let bytesPerGiB: UInt64 = 1 << 30

    public static func assess(
        profile: ModelProfile, nCtx: Int = 4096, deviceMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> MemoryFitAssessment {
        let memory = breakdown(profile: profile, nCtx: nCtx, deviceMemoryBytes: deviceMemoryBytes)
        let level: MemoryFitLevel
        let summary: String
        let badge: String
        let constraint: MemoryFitConstraint?
        let tokensWithinBudget = min(max(0, profile.contextLengthMax),
                                     Int(clamping: (memory.safeBudgetBytes - min(memory.baseBytes, memory.safeBudgetBytes)) / kvBytesPerToken(profile)))
        if memory.baseBytes > memory.safeBudgetBytes {
            (level, summary, badge) = (.modelTooLarge, CoreL10n.string("模型所需内存已超出当前设备的安全可用空间。"), CoreL10n.string("内存不足"))
            constraint = .fixedMemoryExceedsBudget
        } else if nCtx <= 0 || nCtx > profile.contextLengthMax || memory.workloadBytes > memory.safeBudgetBytes {
            (level, summary, badge) = (.contextTooLong, CoreL10n.string("请调短对话记忆范围以适应当前内存。"), CoreL10n.string("记忆偏长"))
            if nCtx <= 0 { constraint = .invalidContextLength }
            else if nCtx > profile.contextLengthMax { constraint = .modelContextLimit(maxTokens: profile.contextLengthMax) }
            else { constraint = .contextExceedsBudget }
        } else if Double(memory.workloadBytes) >= Double(memory.safeBudgetBytes) * 0.85 {
            (level, summary, badge) = (.tight, CoreL10n.string("可以运行，但可用内存余量较少。"), CoreL10n.string("余量较紧"))
            constraint = .lowHeadroom
        } else {
            (level, summary, badge) = (.fits, CoreL10n.string("可在当前设备上顺畅运行。"), CoreL10n.string("可运行"))
            constraint = nil
        }
        return MemoryFitAssessment(level: level, estimatedTotalBytes: memory.workloadBytes,
                                   safeBudgetBytes: memory.safeBudgetBytes, deviceMemoryBytes: memory.totalBytes,
                                   summaryText: summary, badgeLabel: badge, breakdown: memory,
                                   constraint: constraint, contextTokensWithinBudget: tokensWithinBudget)
    }

    public static func breakdown(
        profile: ModelProfile, nCtx: Int = 4096, deviceMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> UnifiedMemoryBreakdown {
        let total = deviceMemoryBytes
        let budget = UInt64(Double(total) * (total >= 32 * bytesPerGiB ? 0.70 : 0.65))
        // Conservative planning coefficients for quantized KV; replace with measured/model-specific costs when available.
        let kv = saturatingMultiply(UInt64(max(0, nCtx)), kvBytesPerToken(profile))
        let shell: UInt64 = 128 * 1024 * 1024
        let workload = saturatingAdd(profile.estimatedWeightBytes, profile.estimatedVisionEncoderBytes, shell, kv)
        return UnifiedMemoryBreakdown(
            weightsBytes: profile.estimatedWeightBytes, kvCacheBytes: kv,
            multimodalEncodersBytes: profile.estimatedVisionEncoderBytes, appShellBytes: shell,
            systemOtherBytes: total - budget, freeHeadroomBytes: budget - min(workload, budget),
            totalBytes: total, safeBudgetBytes: budget
        )
    }

    private static func kvBytesPerToken(_ profile: ModelProfile) -> UInt64 {
        if profile.id == ModelCatalog.sala9B.id { return 8 * 1024 }
        switch profile.family {
        case .textCode: return 64 * 1024
        case .visionDocs: return 24 * 1024
        case .ocrDocs: return 20 * 1024
        case .omniDuplex: return 96 * 1024
        }
    }

    fileprivate static func saturatingAdd(_ values: UInt64...) -> UInt64 {
        values.reduce(0) { sum, value in
            let (result, overflow) = sum.addingReportingOverflow(value)
            return overflow ? .max : result
        }
    }

    private static func saturatingMultiply(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (result, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? .max : result
    }
}

public struct TurnAttachment: Identifiable, Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case image, document }
    public let id: UUID
    public let filename: String
    public let kind: Kind
    public let byteCount: UInt64

    public let asset: MediaAssetRef?

    public init(id: UUID = UUID(), filename: String, kind: Kind, byteCount: UInt64, asset: MediaAssetRef? = nil) {
        self.id = id
        self.filename = filename
        self.kind = kind
        self.byteCount = byteCount
        self.asset = asset
    }
}

public struct TurnMetrics: Codable, Sendable, Equatable {
    public let prefillMs: Double?
    public let visionEncodeMs: Double?
    public let decodeMs: Double?
    public let ttftMs: Double?
    public let tokensPerSec: Double?
    public let outputTokens: Int?
    public let peakMemoryBytes: UInt64?

    public init(
        prefillMs: Double? = nil, visionEncodeMs: Double? = nil, decodeMs: Double? = nil,
        ttftMs: Double? = nil, tokensPerSec: Double? = nil, outputTokens: Int? = nil, peakMemoryBytes: UInt64? = nil
    ) {
        self.prefillMs = prefillMs
        self.visionEncodeMs = visionEncodeMs
        self.decodeMs = decodeMs
        self.ttftMs = ttftMs
        self.tokensPerSec = tokensPerSec
        self.outputTokens = outputTokens
        self.peakMemoryBytes = peakMemoryBytes
    }
}

public struct TurnMessage: Identifiable, Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public let id: UUID
    public let role: Role
    public let modelID: String
    public let modelShortName: String
    public internal(set) var text: String
    public internal(set) var thinkingText: String?
    public let attachments: [TurnAttachment]
    public internal(set) var metrics: TurnMetrics?
    public internal(set) var isStreaming: Bool
    public internal(set) var wasCancelled: Bool
    public let createdAt: Date
    /// Per-turn specialist dispatch steps (`I12`), always available independent of `isDeveloperMode`.
    public internal(set) var dispatchSteps: [SpecialistDispatchStep]
    /// Optional structured action trace (`I11` / `I12`), always available independent of `isDeveloperMode`.
    public internal(set) var actionTrace: TurnActionTrace?

    public init(
        id: UUID = UUID(), role: Role, modelID: String, modelShortName: String, text: String,
        thinkingText: String? = nil, attachments: [TurnAttachment] = [], metrics: TurnMetrics? = nil,
        isStreaming: Bool = false, wasCancelled: Bool = false, createdAt: Date = .now,
        dispatchSteps: [SpecialistDispatchStep] = [], actionTrace: TurnActionTrace? = nil
    ) {
        self.id = id
        self.role = role
        self.modelID = modelID
        self.modelShortName = modelShortName
        self.text = text
        self.thinkingText = thinkingText
        self.attachments = attachments
        self.metrics = metrics
        self.isStreaming = isStreaming
        self.wasCancelled = wasCancelled
        self.createdAt = createdAt
        self.dispatchSteps = dispatchSteps
        self.actionTrace = actionTrace
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, modelID, modelShortName, text, thinkingText, attachments, metrics
        case isStreaming, wasCancelled, createdAt, dispatchSteps, actionTrace
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            role: try c.decode(Role.self, forKey: .role),
            modelID: try c.decode(String.self, forKey: .modelID),
            modelShortName: try c.decode(String.self, forKey: .modelShortName),
            text: try c.decode(String.self, forKey: .text),
            thinkingText: try c.decodeIfPresent(String.self, forKey: .thinkingText),
            attachments: try c.decodeIfPresent([TurnAttachment].self, forKey: .attachments) ?? [],
            metrics: try c.decodeIfPresent(TurnMetrics.self, forKey: .metrics),
            isStreaming: try c.decodeIfPresent(Bool.self, forKey: .isStreaming) ?? false,
            wasCancelled: try c.decodeIfPresent(Bool.self, forKey: .wasCancelled) ?? false,
            createdAt: try c.decode(Date.self, forKey: .createdAt),
            dispatchSteps: try c.decodeIfPresent([SpecialistDispatchStep].self, forKey: .dispatchSteps) ?? [],
            actionTrace: try c.decodeIfPresent(TurnActionTrace.self, forKey: .actionTrace)
        )
        // A decoded message is a record, never a turn in flight: a turn cut short by quitting must not
        // reopen as an endless spinner or 正在准备… row.
        isStreaming = false
        for index in dispatchSteps.indices where dispatchSteps[index].isPending {
            dispatchSteps[index].settle(as: .cancelled, taskDescription: "")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(role, forKey: .role)
        try c.encode(modelID, forKey: .modelID)
        try c.encode(modelShortName, forKey: .modelShortName)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(thinkingText, forKey: .thinkingText)
        try c.encode(attachments, forKey: .attachments)
        try c.encodeIfPresent(metrics, forKey: .metrics)
        try c.encode(isStreaming, forKey: .isStreaming)
        try c.encode(wasCancelled, forKey: .wasCancelled)
        try c.encode(createdAt, forKey: .createdAt)
        if !dispatchSteps.isEmpty { try c.encode(dispatchSteps, forKey: .dispatchSteps) }
        try c.encodeIfPresent(actionTrace, forKey: .actionTrace)
    }

    /// Unified default-visible trace combining `dispatchSteps` and `actionTrace` (decoupled from `isDeveloperMode`).
    public var effectiveActionTrace: TurnActionTrace? {
        var combinedDispatches = dispatchSteps
        var seen = Set(combinedDispatches.map(\.id))
        if let trace = actionTrace {
            for step in trace.specialistDispatches where seen.insert(step.id).inserted {
                combinedDispatches.append(step)
            }
        }
        let items = actionTrace?.actionItems ?? []
        guard !combinedDispatches.isEmpty || !items.isEmpty else { return nil }
        return TurnActionTrace(specialistDispatches: combinedDispatches, actionItems: items)
    }

    /// Lightweight collapsed summary always rendered above the reply when specialists or actions ran (`I12`).
    public var visibleDispatchSummary: String? {
        effectiveActionTrace?.collapsedSummary
    }
}

public struct TurnMessageRequest: Sendable, Equatable {
    public let messageID: UUID
    public let modelID: String
    public let prompt: String
    public let attachments: [TurnAttachment]
    public let nCtx: Int
    /// Prior messages, including model provenance, survive explicit switches (no model-private KV reuse).
    public let history: [TurnMessage]
    /// Explicit deep-thinking preference for this turn (`nil` defers to runtime/model default).
    public let deepThinking: Bool?

    public init(messageID: UUID, modelID: String, prompt: String, attachments: [TurnAttachment] = [], nCtx: Int,
                history: [TurnMessage] = [], deepThinking: Bool? = nil) {
        self.messageID = messageID
        self.modelID = modelID
        self.prompt = prompt
        self.attachments = attachments
        self.nCtx = nCtx
        self.history = history
        self.deepThinking = deepThinking
    }
}

public struct CapabilityGapPrompt: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let missingCapability: RuntimeCapability
    public let currentModelName: String
    public let suggestedModel: ModelProfile
    public let headline: String
    public let actionLabel: String
    public let pendingAttachment: TurnAttachment?
    public let wantsLiveStart: Bool

    public init(
        id: UUID = UUID(), missingCapability: RuntimeCapability, currentModelName: String, suggestedModel: ModelProfile,
        headline: String, actionLabel: String, pendingAttachment: TurnAttachment? = nil, wantsLiveStart: Bool = false
    ) {
        self.id = id
        self.missingCapability = missingCapability
        self.currentModelName = currentModelName
        self.suggestedModel = suggestedModel
        self.headline = headline
        self.actionLabel = actionLabel
        self.pendingAttachment = pendingAttachment
        self.wantsLiveStart = wantsLiveStart
    }
}

public enum TimelineEntry: Identifiable, Codable, Sendable, Equatable {
    case turnMessage(TurnMessage)
    case liveSessionCard(DualTrackRecordingRef)
    case liveEntry(LiveTranscriptEntry)
    case modelSwitch(ModelSwitchEvent)

    public var id: UUID {
        switch self {
        case .turnMessage(let message): message.id
        case .liveSessionCard(let recording): recording.id
        case .liveEntry(let entry): entry.id
        case .modelSwitch(let event): event.id
        }
    }
}

public struct ModelSwitchEvent: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let fromModelID: String
    public let fromModelName: String
    public let toModelID: String
    public let toModelName: String
    public let timestamp: Date

    public init(id: UUID = UUID(), fromModelID: String, fromModelName: String,
                toModelID: String, toModelName: String, timestamp: Date = .now) {
        self.id = id
        self.fromModelID = fromModelID
        self.fromModelName = fromModelName
        self.toModelID = toModelID
        self.toModelName = toModelName
        self.timestamp = timestamp
    }
}

public struct ModelBenchmarkRecord: Identifiable, Sendable, Equatable {
    public let modelID: String
    public var id: String { modelID }
    public let modelName: String
    public let family: ModelFamily
    public let ttftMs: Double?
    public let tokensPerSec: Double?
    public let firstAudioMs: Double?
    public let rtf: Double?
    public let peakMemoryBytes: UInt64?
    public let updatedAt: Date

    public init(
        modelID: String, modelName: String, family: ModelFamily, ttftMs: Double? = nil, tokensPerSec: Double? = nil,
        firstAudioMs: Double? = nil, rtf: Double? = nil, peakMemoryBytes: UInt64? = nil, updatedAt: Date = .now
    ) {
        self.modelID = modelID
        self.modelName = modelName
        self.family = family
        self.ttftMs = ttftMs
        self.tokensPerSec = tokensPerSec
        self.firstAudioMs = firstAudioMs
        self.rtf = rtf
        self.peakMemoryBytes = peakMemoryBytes
        self.updatedAt = updatedAt
    }
}
