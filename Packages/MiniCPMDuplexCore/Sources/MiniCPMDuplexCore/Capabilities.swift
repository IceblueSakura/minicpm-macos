import Foundation

/// Stable scene identifiers (display names live in the UI layer).
public enum SceneID: String, CaseIterable, Identifiable, Codable, Sendable {
    case life, work, game, community
    public var id: String { rawValue }
}

/// Processing location. Failures NEVER switch this automatically (Invariant I2).
public enum RunPlace: String, Codable, Sendable, Equatable {
    case local
    case remote
}

/// Truthful privacy projection (Invariant I1).
public enum PrivacyStatement: Sendable, Equatable {
    case onDevice(capabilities: Set<RuntimeCapability>)
    case onDeviceBackedUp(capabilities: Set<RuntimeCapability>)
    case remoteNotSet
    case offlineBlocksRemote
    case sendingTo(host: String)
}

/// Product capabilities gated strictly by `model ∩ engine ∩ platformVerified`.
public enum RuntimeCapability: String, CaseIterable, Hashable, Codable, Sendable {
    case liveVoice
    case visionStillFrame
    case visionLiveStream
    case screenSharing
    case autoBargeIn
    case voiceCloning
    case duplexTextInject
    case turnBasedText
    case turnBasedVisionDocs
    case localDirectoryImport
    case resumableDownload
}

public struct CapabilityIntersection: Sendable, Equatable {
    public var model: Set<RuntimeCapability>
    public var engine: Set<RuntimeCapability>
    public var platformVerified: Set<RuntimeCapability>

    public init(
        model: Set<RuntimeCapability>,
        engine: Set<RuntimeCapability>,
        platformVerified: Set<RuntimeCapability>
    ) {
        self.model = model
        self.engine = engine
        self.platformVerified = platformVerified
    }

    public var effective: Set<RuntimeCapability> {
        model.intersection(engine).intersection(platformVerified)
    }

    public func allows(_ capability: RuntimeCapability) -> Bool {
        effective.contains(capability)
    }
}
