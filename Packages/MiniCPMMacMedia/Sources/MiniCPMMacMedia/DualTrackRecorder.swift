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
    private var userFilename: String?
    private var modelFilename: String?
    private var startedAt: Date?

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    /// Validates filenames strictly inside `baseDirectory` (Invariant I9 path traversal guard).
    public static func validateRelativeFilename(_ name: String) throws {
        guard !name.isEmpty,
              !name.hasPrefix("/"),
              !name.contains(".."),
              !name.contains("/"),
              !name.contains("\\")
        else {
            throw RecordingStorageError.invalidFilename
        }
    }

    public func begin(isTemporary: Bool) throws {
        endAndDiscardHandles()
        activeIsTemporary = isTemporary
        activeSessionID = UUID()
        startedAt = Date()

        // Invariant I5: temporary sessions NEVER create directories or file handles.
        guard !isTemporary else { return }

        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let id = activeSessionID!.uuidString.lowercased()
        let userFile = "duplex-\(id)-user-16k.pcm"
        let modelFile = "duplex-\(id)-model-24k.pcm"
        try Self.validateRelativeFilename(userFile)
        try Self.validateRelativeFilename(modelFile)

        let userURL = baseDirectory.appendingPathComponent(userFile)
        let modelURL = baseDirectory.appendingPathComponent(modelFile)
        FileManager.default.createFile(atPath: userURL.path, contents: nil)
        FileManager.default.createFile(atPath: modelURL.path, contents: nil)

        userHandle = try FileHandle(forWritingTo: userURL)
        modelHandle = try FileHandle(forWritingTo: modelURL)
        userFilename = userFile
        modelFilename = modelFile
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
        defer { endAndDiscardHandles() }
        guard !activeIsTemporary, let id = activeSessionID, let userFilename, let modelFilename else {
            return nil
        }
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
              (try? Self.validateRelativeFilename(ref.modelTrackFilename)) != nil
        else { return }
        try? FileManager.default.removeItem(at: baseDirectory.appendingPathComponent(ref.userTrackFilename))
        try? FileManager.default.removeItem(at: baseDirectory.appendingPathComponent(ref.modelTrackFilename))
    }

    private func endAndDiscardHandles() {
        try? userHandle?.close()
        try? modelHandle?.close()
        userHandle = nil
        modelHandle = nil
        userFilename = nil
        modelFilename = nil
        activeSessionID = nil
        startedAt = nil
    }
}
