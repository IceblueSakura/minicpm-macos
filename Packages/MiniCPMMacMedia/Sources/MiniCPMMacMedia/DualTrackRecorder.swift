import Darwin
import Dispatch
import Foundation
import MiniCPMDuplexCore

public enum RecordingStorageError: LocalizedError, Sendable, Equatable {
    case invalidFilename

    public var errorDescription: String? {
        switch self {
        case .invalidFilename: "录音文件路径无效，已拒绝访问。"
        }
    }
}

/// Manages ordinary-session dual-track audio files (I9) and physically bypasses all disk I/O for temporary chats (I5).
@MainActor
public final class DualTrackRecorder {
    private final class TrackWriter: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.minicpm.dual-track-recorder", qos: .utility)
        private var userFD: Int32 = -1
        private var modelFD: Int32 = -1

        func openTracks(userFD: Int32, modelFD: Int32) {
            queue.sync {
                closeLocked()
                self.userFD = userFD
                self.modelFD = modelFD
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
    private let writer = TrackWriter()
    private var activeSessionID: UUID?
    private var activeIsTemporary: Bool = true
    private var accumulatedDuration: TimeInterval = 0
    private var segmentStartedAt: Date?

    public var hasActiveSession: Bool { !activeIsTemporary && activeSessionID != nil }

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
        let userFD = try Self.createTrackFD(at: userURL)
        let modelFD: Int32
        do {
            modelFD = try Self.createTrackFD(at: modelURL)
        } catch {
            _ = close(userFD)
            try? FileManager.default.removeItem(at: userURL)
            throw error
        }
        writer.openTracks(userFD: userFD, modelFD: modelFD)
        activeSessionID = id
        activeIsTemporary = false
        accumulatedDuration = 0
        segmentStartedAt = Date()
    }

    public func pause() {
        guard !activeIsTemporary, activeSessionID != nil, let segmentStartedAt else { return }
        accumulatedDuration += max(0, Date().timeIntervalSince(segmentStartedAt))
        self.segmentStartedAt = nil
    }

    public func resume() {
        guard !activeIsTemporary, activeSessionID != nil, segmentStartedAt == nil else { return }
        segmentStartedAt = Date()
    }

    public func appendUserPCM16k(_ data: Data) {
        guard !activeIsTemporary, activeSessionID != nil else { return }
        writer.writeUser(data)
    }

    public func appendModelPCM24k(_ data: Data) {
        guard !activeIsTemporary, activeSessionID != nil else { return }
        writer.writeModel(data)
    }

    public func finalize() -> DualTrackRecordingRef? {
        guard !activeIsTemporary, let id = activeSessionID else { return nil }
        let total = accumulatedDuration + (segmentStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0)
        defer { endAndDiscardHandles() }
        let (userFilename, modelFilename) = Self.trackNames(id)
        let duration = max(1, Int(total.rounded()))
        return DualTrackRecordingRef(
            id: id,
            userTrackFilename: userFilename,
            modelTrackFilename: modelFilename,
            durationSeconds: duration
        )
    }

    public func reclaim(_ ref: DualTrackRecordingRef) {
        guard Self.trackNames(ref.id) == (ref.userTrackFilename, ref.modelTrackFilename),
              ref.id != activeSessionID
        else { return }
        unlinkTrack(ref.userTrackFilename)
        unlinkTrack(ref.modelTrackFilename)
    }

    private static func trackNames(_ id: UUID) -> (String, String) {
        let stem = "duplex-\(id.uuidString.lowercased())"
        return ("\(stem)-user-16k.pcm", "\(stem)-model-24k.pcm")
    }

    private static func createTrackFD(at url: URL) throws -> Int32 {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return fd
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
        writer.flushAndClose()
        activeSessionID = nil
        accumulatedDuration = 0
        segmentStartedAt = nil
    }

    isolated deinit { discardUnfinalized() }
}
