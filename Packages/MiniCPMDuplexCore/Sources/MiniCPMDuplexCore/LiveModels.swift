import Darwin
import Foundation

// MARK: - Four-Axis Live State Model (docs/09-live-session.md)

public enum LiveLifecycle: String, Sendable, Equatable {
    case idle
    case connecting
    case active
    case paused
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

public enum VisionTier: String, CaseIterable, Identifiable, Codable, Sendable {
    case audioOnly = "audio_only", throttled, full
    public var id: String { rawValue }
}

public enum PressureLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case nominal, fair, serious, critical
    public var id: String { rawValue }
}

public enum VisionFrameStatus: String, Codable, Sendable {
    case encoded
    case skippedThrottled = "skipped_throttled"
    case skippedAudioOnly = "skipped_audio_only"
}

public enum VisionTransitionReason: String, Codable, Sendable {
    case user
    case speakThrottle = "speak_throttle", speakRestore = "speak_restore"
    case idleUnload = "idle_unload", idleReload = "idle_reload"
    case pressureFair = "pressure_fair", pressureSerious = "pressure_serious"
    case pressureCritical = "pressure_critical", pressureRecover = "pressure_recover"
}

public struct VisionPolicyConfig: Codable, Sendable, Equatable {
    public var autoThrottleWhileSpeaking: Bool
    public var throttledStride: Int
    public var idleUnloadUnits: UInt32

    public init(autoThrottleWhileSpeaking: Bool = true, throttledStride: Int = 3, idleUnloadUnits: UInt32 = 15) {
        self.autoThrottleWhileSpeaking = autoThrottleWhileSpeaking
        self.throttledStride = throttledStride
        self.idleUnloadUnits = idleUnloadUnits
    }
}

public struct VisionRuntimeState: Sendable, Equatable {
    public let visionLoaded: Bool
    public let effectiveTier: VisionTier
    public let effectiveStride: Int
    public let requestedTier: VisionTier?
    public let requestedStride: Int?
    public let pressure: PressureLevel?
    public let reason: VisionTransitionReason?
    public let pending: Bool

    public init(
        visionLoaded: Bool, effectiveTier: VisionTier, effectiveStride: Int,
        requestedTier: VisionTier? = nil, requestedStride: Int? = nil,
        pressure: PressureLevel? = nil, reason: VisionTransitionReason? = nil, pending: Bool = false
    ) {
        self.visionLoaded = visionLoaded
        self.effectiveTier = effectiveTier
        self.effectiveStride = effectiveStride
        self.requestedTier = requestedTier
        self.requestedStride = requestedStride
        self.pressure = pressure
        self.reason = reason
        self.pending = pending
    }
}

/// A local preview and the engine's report for the current unit are independent.
public struct L1VisionStatus: Sendable, Equatable {
    public let isPreviewActive: Bool
    public let isModelSeeingFrames: Bool
    public let effectiveTier: VisionTier
    public let requestedTier: VisionTier?
    public let visionLoaded: Bool
    public let pressure: PressureLevel?
    public let reason: VisionTransitionReason?

    public init(isPreviewActive: Bool, isSessionActive: Bool, vision: VisionRuntimeState, frameStatus: VisionFrameStatus?) {
        self.isPreviewActive = isPreviewActive
        self.isModelSeeingFrames = isSessionActive && vision.visionLoaded && vision.effectiveTier != .audioOnly
            && frameStatus == .encoded
        self.effectiveTier = vision.effectiveTier
        self.requestedTier = vision.requestedTier
        self.visionLoaded = vision.visionLoaded
        self.pressure = vision.pressure
        self.reason = vision.reason
    }
}

public struct VoiceProfileRequest: Sendable, Equatable {
    public let displayName: String
    public let referenceAudioURL: URL
    public let promptCacheURL: URL?
    public let promptBundleDirectoryURL: URL?

    public init(
        displayName: String, referenceAudioURL: URL, promptCacheURL: URL? = nil,
        promptBundleDirectoryURL: URL? = nil
    ) {
        self.displayName = displayName
        self.referenceAudioURL = referenceAudioURL
        self.promptCacheURL = promptCacheURL
        self.promptBundleDirectoryURL = promptBundleDirectoryURL
    }

    func simulatedState(reusing previous: Self?) -> VoiceRuntimeState {
        let hit = referenceAudioURL == previous?.referenceAudioURL && promptCacheURL == previous?.promptCacheURL
            && promptBundleDirectoryURL == previous?.promptBundleDirectoryURL
        return VoiceRuntimeState(displayName: displayName, referenceAudioPath: referenceAudioURL.path,
                                 promptSource: promptBundleDirectoryURL != nil ? "prompt_bundle" :
                                     (promptCacheURL != nil ? "prompt_cache" : "default"),
                                 lastTransitionMs: hit ? 0.2 : 22)
    }
}

public struct VoiceRuntimeState: Sendable, Equatable {
    public let displayName: String
    public let referenceAudioPath: String
    public let promptSource: String
    public let lastTransitionMs: Double?

    public init(displayName: String, referenceAudioPath: String, promptSource: String, lastTransitionMs: Double? = nil) {
        self.displayName = displayName
        self.referenceAudioPath = referenceAudioPath
        self.promptSource = promptSource
        self.lastTransitionMs = lastTransitionMs
    }
}

public enum LiveQualityTier: String, Sendable, Equatable {
    case normal
    case throttled
    case audioOnly
    case suspended
}

public enum LivePauseReason: String, Codable, Sendable, Equatable {
    case headphoneUnplugged
    case thermalCritical
    case lowBattery
    case idleTimeout
    case screenLocked
    case appInterrupted
    case userPaused
}

public enum TelemetrySource: String, Sendable, Equatable {
    case live
    case turn
}

// MARK: - Transcript, Waveform & Four-Layer Measurements

public struct WaveLevelSample: Codable, Sendable, Equatable {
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

public struct LiveTranscriptEntry: Identifiable, Codable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable {
        case model(text: String, interrupted: Bool)
        case userSpeech(text: String)
        case gap(reason: LivePauseReason, durationSeconds: Int)
        case userNote(label: String, text: String, hasSnapshot: Bool, snapshotAsset: MediaAssetRef? = nil)
    }

    public let id: UUID
    public let elapsedSeconds: Int
    public let kind: Kind
    public let sessionID: UUID?
    public let startSeconds: Double?
    public let endSeconds: Double?

    public init(id: UUID = UUID(), elapsedSeconds: Int, kind: Kind, sessionID: UUID? = nil,
                startSeconds: Double? = nil, endSeconds: Double? = nil) {
        self.id = id
        self.elapsedSeconds = elapsedSeconds
        self.kind = kind
        self.sessionID = sessionID
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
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
    public let visionFrame: VisionFrameStatus?
    public let visionSlices: Int?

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
        rtf: Double? = nil,
        visionFrame: VisionFrameStatus? = nil,
        visionSlices: Int? = nil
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
        self.visionFrame = visionFrame
        self.visionSlices = visionSlices
    }
}

public struct LiveKvTelemetry: Sendable, Equatable {
    public let used: Int
    public let capacity: Int
    public let systemPreserved: Int
    public let droppedTurns: Int
    public let droppedUnits: Int
    public let revision: UInt64?
    public let rolledBackUnits: UInt64?
    public let rolledBackTokens: UInt64?

    public init(
        used: Int, capacity: Int, systemPreserved: Int, droppedTurns: Int, droppedUnits: Int,
        revision: UInt64? = nil, rolledBackUnits: UInt64? = nil, rolledBackTokens: UInt64? = nil
    ) {
        self.used = used
        self.capacity = capacity
        self.systemPreserved = systemPreserved
        self.droppedTurns = droppedTurns
        self.droppedUnits = droppedUnits
        self.revision = revision
        self.rolledBackUnits = rolledBackUnits
        self.rolledBackTokens = rolledBackTokens
    }
}

public struct LiveSessionSummary: Sendable, Equatable {
    public let firstAudioMs: Double?
    public let decisionP50Ms: Double?
    public let decisionP95Ms: Double?
    public let droppedTurns: Int?
    public let kvPeakUsed: Int?
    public let totalUnits: UInt64?
    public let speakUnits: UInt64?
    public let listenUnits: UInt64?
    public let listenWithTailUnits: UInt64?
    public let unitTotalP50Ms: Double?
    public let unitTotalP95Ms: Double?

    public init(
        firstAudioMs: Double? = nil,
        decisionP50Ms: Double? = nil,
        decisionP95Ms: Double? = nil,
        droppedTurns: Int? = nil,
        kvPeakUsed: Int? = nil,
        totalUnits: UInt64? = nil,
        speakUnits: UInt64? = nil,
        listenUnits: UInt64? = nil,
        listenWithTailUnits: UInt64? = nil,
        unitTotalP50Ms: Double? = nil,
        unitTotalP95Ms: Double? = nil
    ) {
        self.firstAudioMs = firstAudioMs
        self.decisionP50Ms = decisionP50Ms
        self.decisionP95Ms = decisionP95Ms
        self.droppedTurns = droppedTurns
        self.kvPeakUsed = kvPeakUsed
        self.totalUnits = totalUnits
        self.speakUnits = speakUnits
        self.listenUnits = listenUnits
        self.listenWithTailUnits = listenWithTailUnits
        self.unitTotalP50Ms = unitTotalP50Ms
        self.unitTotalP95Ms = unitTotalP95Ms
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

public struct TelemetryPoint: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let elapsedSeconds: Int
    public let rtf: Double?
    public let tokensPerSec: Double?
    public let msUnitWall: Double?
    public let memoryBytes: UInt64?
    public let pressure: PressureLevel

    public init(
        id: UUID = UUID(), timestamp: Date = .now, elapsedSeconds: Int,
        rtf: Double? = nil, tokensPerSec: Double? = nil, msUnitWall: Double? = nil,
        memoryBytes: UInt64? = nil, pressure: PressureLevel
    ) {
        self.id = id
        self.timestamp = timestamp
        self.elapsedSeconds = elapsedSeconds
        self.rtf = rtf
        self.tokensPerSec = tokensPerSec
        self.msUnitWall = msUnitWall
        self.memoryBytes = memoryBytes
        self.pressure = pressure
    }
}

public enum ProcessFootprintSampler {
    public static func currentProcessBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { info in
            info.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        // Revision 1 ends at the 64-bit phys_footprint field; the C macro isn't imported by Swift.
        let footprintEnd = MemoryLayout.offset(of: \task_vm_info_data_t.phys_footprint).map { $0 + MemoryLayout<UInt64>.size }
        guard result == KERN_SUCCESS, let footprintEnd,
              Int(count) * MemoryLayout<integer_t>.stride >= footprintEnd,
              info.phys_footprint > 0 else { return nil }
        return info.phys_footprint
    }
}

// MARK: - Presets & Parameter Controls

public enum RunPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case powerSave, balanced, detailed
    public var id: String { rawValue }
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

    public func modifiedCount(comparedTo preset: RunPreset) -> Int {
        let base = Self.forPreset(preset)
        var count = 0
        if abs(listenProbScale - base.listenProbScale) > 0.001 { count += 1 }
        if startupListenUnits != base.startupListenUnits { count += 1 }
        if maxSpeakTokensPerChunk != base.maxSpeakTokensPerChunk { count += 1 }
        if abs(llmTemperature - base.llmTemperature) > 0.001 { count += 1 }
        if abs(ttsTemperature - base.ttsTemperature) > 0.001 { count += 1 }
        if overlapEncode != base.overlapEncode { count += 1 }
        if nCtx != base.nCtx { count += 1 }
        if nGpuLayers != base.nGpuLayers { count += 1 }
        return count
    }
}

public enum SessionTranscriptionState: Codable, Sendable, Equatable {
    case idle, transcribing, completed
    case unavailable(reason: String)
}

public struct UserTranscriptSegment: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let startSeconds: Double
    public let endSeconds: Double
    public let text: String

    public init(id: UUID = UUID(), startSeconds: Double, endSeconds: Double, text: String) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
    }
}

public struct DualTrackRecordingRef: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let userTrackFilename: String
    public let modelTrackFilename: String
    public let durationSeconds: Int
    public let conversationID: UUID?
    public let waveformPeaks: [WaveLevelSample]?
    public internal(set) var transcriptionState: SessionTranscriptionState
    public internal(set) var summary: LiveSessionSummary?
    /// Legacy MediaHost adapters may assign their own recording ID for playback and reclamation.
    public internal(set) var sessionID: UUID?

    public init(id: UUID = UUID(), userTrackFilename: String, modelTrackFilename: String, durationSeconds: Int,
                conversationID: UUID? = nil, waveformPeaks: [WaveLevelSample]? = nil,
                transcriptionState: SessionTranscriptionState = .idle, summary: LiveSessionSummary? = nil) {
        self.id = id
        self.userTrackFilename = userTrackFilename
        self.modelTrackFilename = modelTrackFilename
        self.durationSeconds = durationSeconds
        self.conversationID = conversationID
        self.waveformPeaks = waveformPeaks
        self.transcriptionState = transcriptionState
        self.summary = summary
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  userTrackFilename: try c.decode(String.self, forKey: .userTrackFilename),
                  modelTrackFilename: try c.decode(String.self, forKey: .modelTrackFilename),
                  durationSeconds: try c.decode(Int.self, forKey: .durationSeconds),
                  conversationID: try c.decodeIfPresent(UUID.self, forKey: .conversationID),
                  waveformPeaks: try c.decodeIfPresent([WaveLevelSample].self, forKey: .waveformPeaks),
                  transcriptionState: try c.decodeIfPresent(SessionTranscriptionState.self, forKey: .transcriptionState) ?? .idle,
                  summary: try c.decodeIfPresent(LiveSessionSummary.self, forKey: .summary))
        sessionID = try c.decodeIfPresent(UUID.self, forKey: .sessionID)
    }

    public var liveSessionID: UUID { sessionID ?? id }
}
