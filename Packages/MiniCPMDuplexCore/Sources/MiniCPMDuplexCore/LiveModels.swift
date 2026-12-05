import Foundation

// MARK: - Four-Axis Live State Model (docs/09-live-session.md)

public enum LiveLifecycle: String, Sendable, Equatable {
    case idle
    case connecting
    case active
    case paused
    case reconnecting
    case ended
}

public enum LiveTurnState: String, CaseIterable, Identifiable, Sendable, Equatable {
    case preparing
    case listening
    case userSpeaking
    case responding
    case forceListen
    case overlap
    case paused
    case restarting

    public var id: String { rawValue }

    public var allowsCapture: Bool {
        switch self {
        case .listening, .userSpeaking, .responding, .forceListen, .overlap: true
        case .preparing, .paused, .restarting: false
        }
    }
}

public enum LiveVisionChannel: String, CaseIterable, Identifiable, Sendable, Equatable {
    case off
    case previewOnly
    case screen1fps
    case camera1fps

    public var id: String { rawValue }

    public var isSendingFrames: Bool {
        switch self {
        case .screen1fps, .camera1fps: true
        case .off, .previewOnly: false
        }
    }
}

public enum LiveQualityTier: String, Sendable, Equatable {
    case normal
    case throttled
    case audioOnly
    case suspended
}

public enum LivePauseReason: String, Sendable, Equatable {
    case headphoneUnplugged
    case thermalCritical
    case lowBattery
    case idleTimeout
    case screenLocked
    case appInterrupted
    case userPaused
}

// MARK: - Transcript, Waveform & Four-Layer Measurements

public struct WaveLevelSample: Sendable, Equatable {
    public let you: Double
    public let model: Double
    public let overlap: Bool
    public let frameTick: Bool

    public init(you: Double, model: Double, overlap: Bool = false, frameTick: Bool = false) {
        self.you = you
        self.model = model
        self.overlap = overlap
        self.frameTick = frameTick
    }
}

public struct LiveTranscriptEntry: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case model(text: String, interrupted: Bool)
        case gap(reason: LivePauseReason, durationSeconds: Int)
        case userNote(label: String, text: String, hasSnapshot: Bool)
    }

    public let id: UUID
    public let elapsedSeconds: Int
    public let kind: Kind

    public init(id: UUID = UUID(), elapsedSeconds: Int, kind: Kind) {
        self.id = id
        self.elapsedSeconds = elapsedSeconds
        self.kind = kind
    }
}

/// Measured per-unit timings. Missing fields stay `nil` and are NEVER fabricated as 0.
public struct LiveUnitMetrics: Sendable, Equatable {
    public let msApm: Double?
    public let msVpm: Double?
    public let msLlmPrefill: Double?
    public let msLlmDecode: Double?
    public let msTts: Double?
    public let msT2wMel: Double?
    public let msT2wVocoder: Double?
    public let msUnitWall: Double?
    public let pendingUnits: Int?
    public let rtf: Double?

    public init(
        msApm: Double? = nil,
        msVpm: Double? = nil,
        msLlmPrefill: Double? = nil,
        msLlmDecode: Double? = nil,
        msTts: Double? = nil,
        msT2wMel: Double? = nil,
        msT2wVocoder: Double? = nil,
        msUnitWall: Double? = nil,
        pendingUnits: Int? = nil,
        rtf: Double? = nil
    ) {
        self.msApm = msApm
        self.msVpm = msVpm
        self.msLlmPrefill = msLlmPrefill
        self.msLlmDecode = msLlmDecode
        self.msTts = msTts
        self.msT2wMel = msT2wMel
        self.msT2wVocoder = msT2wVocoder
        self.msUnitWall = msUnitWall
        self.pendingUnits = pendingUnits
        self.rtf = rtf
    }
}

public struct LiveKvTelemetry: Sendable, Equatable {
    public let used: Int
    public let capacity: Int
    public let systemPreserved: Int
    public let droppedTurns: Int
    public let droppedUnits: Int

    public init(used: Int, capacity: Int, systemPreserved: Int, droppedTurns: Int, droppedUnits: Int) {
        self.used = used
        self.capacity = capacity
        self.systemPreserved = systemPreserved
        self.droppedTurns = droppedTurns
        self.droppedUnits = droppedUnits
    }
}

public struct LiveSessionSummary: Sendable, Equatable {
    public let firstAudioMs: Double?
    public let decisionP50Ms: Double?
    public let decisionP95Ms: Double?
    public let droppedTurns: Int?
    public let kvPeakUsed: Int?

    public init(
        firstAudioMs: Double? = nil,
        decisionP50Ms: Double? = nil,
        decisionP95Ms: Double? = nil,
        droppedTurns: Int? = nil,
        kvPeakUsed: Int? = nil
    ) {
        self.firstAudioMs = firstAudioMs
        self.decisionP50Ms = decisionP50Ms
        self.decisionP95Ms = decisionP95Ms
        self.droppedTurns = droppedTurns
        self.kvPeakUsed = kvPeakUsed
    }
}

public struct RuntimeFootprint: Sendable, Equatable {
    public var appBytes: UInt64?
    public var helperBytes: UInt64?

    public init(appBytes: UInt64? = nil, helperBytes: UInt64? = nil) {
        self.appBytes = appBytes
        self.helperBytes = helperBytes
    }
}

// MARK: - Presets & Three-Boundary Parameter Controls

public enum RunPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case powerSave, balanced, detailed
    public var id: String { rawValue }
}

public enum ParameterEffectBoundary: String, Sendable, Equatable {
    case live
    case nextSession
    case reloadBundle
}

public struct DuplexTuningParams: Codable, Sendable, Equatable {
    /// Effect boundary: `.live`
    public var listenProbScale: Double
    /// Effect boundary: `.nextSession`
    public var startupListenUnits: Int
    public var maxSpeakTokensPerChunk: Int
    public var llmTemperature: Double
    public var ttsTemperature: Double
    public var overlapEncode: Bool
    /// Effect boundary: `.reloadBundle`
    public var nCtx: Int
    public var nGpuLayers: Int

    public init(
        listenProbScale: Double = 1.0,
        startupListenUnits: Int = 3,
        maxSpeakTokensPerChunk: Int = 26,
        llmTemperature: Double = 0.8,
        ttsTemperature: Double = 0.8,
        overlapEncode: Bool = true,
        nCtx: Int = 4096,
        nGpuLayers: Int = 99
    ) {
        self.listenProbScale = listenProbScale
        self.startupListenUnits = startupListenUnits
        self.maxSpeakTokensPerChunk = maxSpeakTokensPerChunk
        self.llmTemperature = llmTemperature
        self.ttsTemperature = ttsTemperature
        self.overlapEncode = overlapEncode
        self.nCtx = nCtx
        self.nGpuLayers = nGpuLayers
    }

    public static func forPreset(_ preset: RunPreset) -> DuplexTuningParams {
        switch preset {
        case .powerSave:
            DuplexTuningParams(listenProbScale: 1.25, startupListenUnits: 3, maxSpeakTokensPerChunk: 18, nCtx: 2048)
        case .balanced:
            DuplexTuningParams()
        case .detailed:
            DuplexTuningParams(listenProbScale: 0.9, startupListenUnits: 2, maxSpeakTokensPerChunk: 30, nCtx: 8192)
        }
    }
}

public struct DualTrackRecordingRef: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let userTrackFilename: String
    public let modelTrackFilename: String
    public let durationSeconds: Int

    public init(id: UUID = UUID(), userTrackFilename: String, modelTrackFilename: String, durationSeconds: Int) {
        self.id = id
        self.userTrackFilename = userTrackFilename
        self.modelTrackFilename = modelTrackFilename
        self.durationSeconds = durationSeconds
    }
}
