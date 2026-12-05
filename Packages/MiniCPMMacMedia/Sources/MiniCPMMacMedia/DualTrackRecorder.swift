import Darwin
import Foundation
import MiniCPMDuplexCore

public enum RecordingStorageError: Error, Sendable, Equatable {
    case invalidFilename
}

/// Manages ordinary-session dual-track audio files (I9) and physically bypasses all disk I/O for temporary chats (I5).
@MainActor
public final class DualTrackRecorder {
    private let baseDirectory: URL
    private var activeSessionID: UUID?
    private var activeIsTemporary: Bool = true
    private var userHandle: FileHandle?
    private var modelHandle: FileHandle?
    private var startedAt: Date?

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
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

    public func begin(isTemporary: Bool) throws {
        // Invariant I5: temporary sessions NEVER create directories or file handles.
        if isTemporary {
            activeIsTemporary = true
            return
        }

        discardUnfinalized()
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let id = UUID()
        let (userFile, modelFile) = Self.trackNames(id)
        let userURL = baseDirectory.appendingPathComponent(userFile)
        let modelURL = baseDirectory.appendingPathComponent(modelFile)
        let user = try Self.createTrack(at: userURL)
        do {
            modelHandle = try Self.createTrack(at: modelURL)
        } catch {
            try? user.close()
            try? FileManager.default.removeItem(at: userURL)
            throw error
        }
        userHandle = user
        activeSessionID = id
        activeIsTemporary = false
        startedAt = Date()
    }

    public func appendUserPCM16k(_ data: Data) {
        guard !activeIsTemporary, let userHandle else { return }
        try? userHandle.write(contentsOf: data)
    }

    public func appendModelPCM24k(_ data: Data) {
        guard !activeIsTemporary, let modelHandle else { return }
        try? modelHandle.write(contentsOf: data)
    }

    public func finalize() -> DualTrackRecordingRef? {
        guard !activeIsTemporary, let id = activeSessionID else { return nil }
        defer { endAndDiscardHandles() }
        let (userFilename, modelFilename) = Self.trackNames(id)
        let duration = max(1, Int(Date().timeIntervalSince(startedAt ?? Date()).rounded()))
        return DualTrackRecordingRef(
            id: id,
            userTrackFilename: userFilename,
            modelTrackFilename: modelFilename,
            durationSeconds: duration
        )
    }

    public func reclaim(_ ref: DualTrackRecordingRef) {
        guard (try? Self.validateRelativeFilename(ref.userTrackFilename)) != nil,
              (try? Self.validateRelativeFilename(ref.modelTrackFilename)) != nil,
              Self.trackNames(ref.id) == (ref.userTrackFilename, ref.modelTrackFilename),
              ref.id != activeSessionID
        else { return }
        unlinkTrack(ref.userTrackFilename)
        unlinkTrack(ref.modelTrackFilename)
    }

    private static func trackNames(_ id: UUID) -> (String, String) {
        let stem = "duplex-\(id.uuidString.lowercased())"
        return ("\(stem)-user-16k.pcm", "\(stem)-model-24k.pcm")
    }

    private static func createTrack(at url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func discardUnfinalized() {
        let id = activeSessionID
        endAndDiscardHandles()
        if let id {
            let (user, model) = Self.trackNames(id)
            unlinkTrack(user)
            unlinkTrack(model)
        }
    }

    private func unlinkTrack(_ name: String) {
        // Unlike removeItem, unlink cannot recurse if the expected file was replaced by a directory.
        _ = unlink(baseDirectory.appendingPathComponent(name).path)
    }

    private func endAndDiscardHandles() {
        try? userHandle?.close()
        try? modelHandle?.close()
        userHandle = nil
        modelHandle = nil
        activeSessionID = nil
        startedAt = nil
    }

    isolated deinit { discardUnfinalized() }
}
