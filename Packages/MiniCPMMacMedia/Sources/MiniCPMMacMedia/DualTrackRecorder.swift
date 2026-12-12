import Darwin
import Dispatch
import Foundation
import MiniCPMDuplexCore
import OSLog

public enum RecordingStorageError: LocalizedError, Sendable, Equatable {
    case invalidFilename
    case invalidPCM

    public var errorDescription: String? {
        switch self {
        case .invalidFilename: MediaL10n.string("录音文件路径无效，已拒绝访问。")
        case .invalidPCM: MediaL10n.string("录音 PCM 数据不完整或格式无效。")
        }
    }
}

/// Manages ordinary-session per-track audio files (I9) and physically bypasses all disk I/O
/// for temporary chats (I5), continuous ambient RAM-only listening, and all-off retention policies.
@MainActor
public final class DualTrackRecorder {
    private final class TrackWriter: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.minicpm.dual-track-recorder", qos: .utility)
        private var userFD: Int32 = -1
        private var modelFD: Int32 = -1
        private var systemFD: Int32 = -1

        func openTracks(userFD: Int32, modelFD: Int32, systemFD: Int32 = -1) {
            queue.sync {
                closeLocked()
                self.userFD = userFD
                self.modelFD = modelFD
                self.systemFD = systemFD
            }
        }

        func openSystemTrack(_ systemFD: Int32) {
            queue.sync {
                if self.systemFD >= 0 {
                    _ = close(self.systemFD)
                }
                self.systemFD = systemFD
            }
        }

        func writeUser(_ data: Data) {
            guard !data.isEmpty else { return }
            queue.async { Self.writeAll(data, to: self.userFD) }
        }

        func writeModel(_ data: Data) {
            guard !data.isEmpty else { return }
            queue.async { Self.writeAll(data, to: self.modelFD) }
        }

        func writeSystem(_ data: Data) {
            guard !data.isEmpty else { return }
            queue.async { Self.writeAll(data, to: self.systemFD) }
        }

        func flushAndClose() {
            queue.sync { closeLocked() }
        }

        private func closeLocked() {
            if userFD >= 0 {
                _ = close(userFD)
                userFD = -1
            }
            if modelFD >= 0 {
                _ = close(modelFD)
                modelFD = -1
            }
            if systemFD >= 0 {
                _ = close(systemFD)
                systemFD = -1
            }
        }

        private static func writeAll(_ data: Data, to fd: Int32) {
            guard fd >= 0 else { return }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n > 0 {
                        written += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
            }
        }
    }

    private let baseDirectory: URL
    private let workspace: ConversationPersistenceStore
    private let writer = TrackWriter()
    private static let logger = Logger(subsystem: "com.openbmb.minicpm", category: "DualTrackRecorder")
    private var activeSessionID: UUID?
    private var activeConversationID: UUID?
    private var activeDirectory: URL?
    private var activeIsTemporary: Bool = true
    public private(set) var activeCaptureMode: AudioCaptureMode = .focusedCall
    public private(set) var activeRetentionPolicy: AudioTrackRetentionPolicy = .all
    private var hasCreatedActiveDirectory = false
    private var hasOpenedUserTrack = false
    private var hasOpenedModelTrack = false
    private var hasOpenedSystemTrack = false
    private var systemTrackOpenFailed = false
    private var accumulatedDuration: TimeInterval = 0
    private var segmentStartedAt: Date?

    /// True whenever disk I/O is physically bypassed (temporary chat I5, ambient RAM-only mode,
    /// or all per-track retention switches disabled).
    public var isDiskBypassed: Bool {
        activeIsTemporary || !activeCaptureMode.allowsDiskRecording || !activeRetentionPolicy.isAnyEnabled
    }

    public var hasActiveSession: Bool { !isDiskBypassed && activeSessionID != nil }

    public init(baseDirectory: URL, conversationsDirectory: URL? = nil) {
        self.baseDirectory = baseDirectory
        self.workspace = ConversationPersistenceStore(directory: conversationsDirectory)
    }

    /// Validates filenames strictly inside `baseDirectory` (Invariant I9 path traversal guard).
    public nonisolated static func validateRelativeFilename(_ name: String) throws {
        guard !name.isEmpty,
              name != ".",
              !name.hasPrefix("/"),
              !name.contains(".."),
              !name.contains("/"),
              !name.contains("\\"),
              !name.utf8.contains(0)
        else {
            throw RecordingStorageError.invalidFilename
        }
    }

    public func begin(
        isTemporary: Bool,
        conversationID: UUID? = nil,
        sessionID: UUID? = nil,
        captureMode: AudioCaptureMode = .focusedCall,
        retention: AudioTrackRetentionPolicy = .all
    ) throws {
        // Invariant I5 + Sidelamp ambient RAM-only boundary + all-off policy:
        // NEVER create directories or file handles on disk.
        if isTemporary || !captureMode.allowsDiskRecording || !retention.isAnyEnabled {
            discardUnfinalized()
            activeIsTemporary = isTemporary
            activeCaptureMode = captureMode
            activeRetentionPolicy = retention
            return
        }

        discardUnfinalized()
        let id = sessionID ?? UUID()
        let workspaceID = workspace.directory == nil ? nil : conversationID
        let directory: URL
        if let workspaceID {
            guard workspace.sessionsDirectory(for: workspaceID) != nil,
                  let session = workspace.sessionDirectory(conversationID: workspaceID, sessionID: id) else {
                throw RecordingStorageError.invalidFilename
            }
            directory = session
        } else {
            directory = baseDirectory
        }

        var createdDirectory = false
        var openedUser = false
        var openedModel = false
        if retention.userMic || retention.modelVoice {
            try createSessionDirectoryIfNeeded(directory: directory, workspaceID: workspaceID)
            createdDirectory = true

            let (userFile, modelFile) = Self.trackNames(id, inWorkspace: workspaceID != nil)
            let userURL = directory.appendingPathComponent(userFile)
            let modelURL = directory.appendingPathComponent(modelFile)

            var userFD: Int32 = -1
            var modelFD: Int32 = -1
            do {
                if retention.userMic {
                    userFD = try Self.createTrackFD(at: userURL)
                    openedUser = true
                }
                if retention.modelVoice {
                    modelFD = try Self.createTrackFD(at: modelURL)
                    openedModel = true
                }
                writer.openTracks(userFD: userFD, modelFD: modelFD, systemFD: -1)
            } catch {
                if userFD >= 0 {
                    _ = close(userFD)
                    _ = unlink(userURL.path)
                }
                if workspaceID != nil { _ = rmdir(directory.path) }
                throw error
            }
        }

        activeSessionID = id
        activeConversationID = workspaceID
        activeDirectory = directory
        activeIsTemporary = false
        activeCaptureMode = captureMode
        activeRetentionPolicy = retention
        hasCreatedActiveDirectory = createdDirectory
        hasOpenedUserTrack = openedUser
        hasOpenedModelTrack = openedModel
        hasOpenedSystemTrack = false
        systemTrackOpenFailed = false
        accumulatedDuration = 0
        segmentStartedAt = Date()
    }

    public func pause() {
        guard !isDiskBypassed, activeSessionID != nil, let segmentStartedAt else { return }
        accumulatedDuration += max(0, Date().timeIntervalSince(segmentStartedAt))
        self.segmentStartedAt = nil
    }

    public func resume() {
        guard !isDiskBypassed, activeSessionID != nil, segmentStartedAt == nil else { return }
        segmentStartedAt = Date()
    }

    public func appendUserPCM16k(_ data: Data) {
        guard !isDiskBypassed, activeSessionID != nil, activeRetentionPolicy.userMic, hasOpenedUserTrack else { return }
        writer.writeUser(data)
    }

    public func appendModelPCM24k(_ data: Data) {
        guard !isDiskBypassed, activeSessionID != nil, activeRetentionPolicy.modelVoice, hasOpenedModelTrack else { return }
        writer.writeModel(data)
    }

    /// Appends co-listened system audio PCM16k when `retention.systemAudio` is enabled on an
    /// active ordinary focused call. Lazily creates the system track file on first non-empty write
    /// and remains a physical no-op for temporary, ambient RAM-only, or disabled-track sessions.
    public func appendSystemPCM16k(_ data: Data) {
        guard !data.isEmpty, !isDiskBypassed, let id = activeSessionID, let directory = activeDirectory,
              activeRetentionPolicy.systemAudio, !systemTrackOpenFailed else { return }

        if !hasOpenedSystemTrack {
            let workspaceID = activeConversationID
            var createdDirNow = false
            do {
                if !hasCreatedActiveDirectory {
                    try createSessionDirectoryIfNeeded(directory: directory, workspaceID: workspaceID)
                    hasCreatedActiveDirectory = true
                    createdDirNow = true
                }
                let systemFile = Self.systemTrackName(id, inWorkspace: workspaceID != nil)
                let systemURL = directory.appendingPathComponent(systemFile)
                let systemFD = try Self.createTrackFD(at: systemURL)
                writer.openSystemTrack(systemFD)
                hasOpenedSystemTrack = true
            } catch {
                if createdDirNow, workspaceID != nil {
                    _ = rmdir(directory.path)
                    hasCreatedActiveDirectory = false
                }
                systemTrackOpenFailed = true
                Self.logger.error("Failed to open system audio track: \(error.localizedDescription, privacy: .private)")
                return
            }
        }
        writer.writeSystem(data)
    }

    public func finalize() -> DualTrackRecordingRef? {
        guard !isDiskBypassed, let id = activeSessionID, let directory = activeDirectory else { return nil }
        let anyTrackWritten = hasOpenedUserTrack || hasOpenedModelTrack || hasOpenedSystemTrack
        guard anyTrackWritten else {
            endAndDiscardHandles()
            return nil
        }

        let conversationID = activeConversationID
        let hasUserOrModel = hasOpenedUserTrack || hasOpenedModelTrack
        let total = accumulatedDuration + (segmentStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0)
        let (userFilename, modelFilename) = Self.trackNames(id, inWorkspace: conversationID != nil)
        endAndDiscardHandles()

        let peaks: [WaveLevelSample]?
        if hasUserOrModel {
            do {
                let source = try LocalMediaDirectory(directory)
                peaks = try PCM16Track.waveform(in: source, user: userFilename, model: modelFilename, barCount: 72)
            } catch {
                Self.logger.error("Failed to compute finalized recording waveform: \(error.localizedDescription, privacy: .private)")
                peaks = nil
            }
        } else {
            peaks = nil
        }

        let duration = max(1, Int(total.rounded()))
        let recording = DualTrackRecordingRef(
            id: id,
            userTrackFilename: userFilename,
            modelTrackFilename: modelFilename,
            durationSeconds: duration,
            conversationID: conversationID,
            waveformPeaks: peaks
        )
        if conversationID != nil {
            do { try workspace.saveFinalizedSession(recording) }
            catch { Self.logger.error("Failed to save recording metadata: \(error.localizedDescription, privacy: .private)") }
        }
        return recording
    }

    public func persistSessionTranscription(for recording: DualTrackRecordingRef, segments: [UserTranscriptSegment]) throws {
        try workspace.persistSessionTranscription(for: recording, segments: segments)
    }

    public func reclaim(_ ref: DualTrackRecordingRef) {
        // Workspace tracks are reclaimed as a unit by ConversationPersistenceStore.
        guard ref.conversationID == nil, Self.trackNames(ref.id) == (ref.userTrackFilename, ref.modelTrackFilename),
              ref.id != activeSessionID,
              (try? FileManager.default.attributesOfItem(atPath: baseDirectory.path)[.type] as? FileAttributeType) == .typeDirectory
        else { return }
        Self.unlinkTrack(ref.userTrackFilename, from: baseDirectory)
        Self.unlinkTrack(ref.modelTrackFilename, from: baseDirectory)
        Self.unlinkTrack(Self.systemTrackName(ref.id, inWorkspace: false), from: baseDirectory)
    }

    static func trackNames(_ id: UUID, inWorkspace: Bool = false) -> (String, String) {
        if inWorkspace { return ("user-16k.pcm", "model-24k.pcm") }
        let stem = "duplex-\(id.uuidString.lowercased())"
        return ("\(stem)-user-16k.pcm", "\(stem)-model-24k.pcm")
    }

    public nonisolated static func systemTrackName(_ id: UUID, inWorkspace: Bool = false) -> String {
        if inWorkspace { return "system-16k.pcm" }
        return "duplex-\(id.uuidString.lowercased())-system-16k.pcm"
    }

    private func createSessionDirectoryIfNeeded(directory: URL, workspaceID: UUID?) throws {
        if let workspaceID {
            guard let sessions = workspace.sessionsDirectory(for: workspaceID) else {
                throw RecordingStorageError.invalidFilename
            }
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private static func createTrackFD(at url: URL) throws -> Int32 {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return fd
    }

    private func discardUnfinalized() {
        let id = activeSessionID
        let workspaceID = activeConversationID
        let directory = activeDirectory
        let hadDirectory = hasCreatedActiveDirectory
        endAndDiscardHandles()
        guard let id, let directory, hadDirectory else { return }
        if let workspaceID, workspace.sessionDirectory(conversationID: workspaceID, sessionID: id) == nil { return }
        let (user, model) = Self.trackNames(id, inWorkspace: workspaceID != nil)
        let system = Self.systemTrackName(id, inWorkspace: workspaceID != nil)
        Self.unlinkTrack(user, from: directory)
        Self.unlinkTrack(model, from: directory)
        Self.unlinkTrack(system, from: directory)
        if workspaceID != nil { _ = rmdir(directory.path) }
    }

    private static func unlinkTrack(_ name: String, from directory: URL) {
        // Unlike removeItem, unlink cannot recurse if the expected file was replaced by a directory.
        _ = unlink(directory.appendingPathComponent(name).path)
    }

    private func endAndDiscardHandles() {
        writer.flushAndClose()
        activeSessionID = nil
        activeConversationID = nil
        activeDirectory = nil
        hasCreatedActiveDirectory = false
        hasOpenedUserTrack = false
        hasOpenedModelTrack = false
        hasOpenedSystemTrack = false
        systemTrackOpenFailed = false
        accumulatedDuration = 0
        segmentStartedAt = nil
    }

    isolated deinit { discardUnfinalized() }
}
