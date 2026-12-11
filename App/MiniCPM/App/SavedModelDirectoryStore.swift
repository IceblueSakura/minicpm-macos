import Foundation
import Observation

struct SavedModelDirectoryInfo: Sendable, Equatable {
    let folderName: String
    let modelFilename: String
}

enum SavedModelDirectoryError: LocalizedError {
    case missingSavedDirectory
    case staleBookmark

    var errorDescription: String? {
        switch self {
        case .missingSavedDirectory: "尚未保存上次使用的模型目录，请重新选择模型文件夹。"
        case .staleBookmark: "上次保存的模型目录权限已失效，请重新选择模型文件夹。"
        }
    }
}

/// Persists bookmarks for the last validated local model folder (A3).
/// Non-sandbox Hardened Runtime builds store plain bookmarks (with fallback resolution for legacy
/// security-scoped bookmarks), while sandboxed builds retain read-only app-scope bookmarks.
@MainActor
@Observable
final class SavedModelDirectoryStore {
    private enum Keys {
        static let bookmark = "minicpm.savedModelDirectory.bookmark"
        static let folderName = "minicpm.savedModelDirectory.folderName"
        static let modelFilename = "minicpm.savedModelDirectory.modelFilename"
    }

    private static var isAppSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    private let defaults: UserDefaults?
    private(set) var savedInfo: SavedModelDirectoryInfo?
    private(set) var associationRevision: UInt64 = 0

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if defaults?.data(forKey: Keys.bookmark) != nil,
           let folder = defaults?.string(forKey: Keys.folderName),
           let filename = defaults?.string(forKey: Keys.modelFilename) {
            savedInfo = SavedModelDirectoryInfo(folderName: folder, modelFilename: filename)
        }
    }

    func createBookmarkData(for directoryURL: URL) throws -> Data {
        if Self.isAppSandboxed {
            do {
                return try directoryURL.bookmarkData(
                    options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                // Fall back to a plain bookmark if security-scoped creation is unavailable.
            }
        }
        return try directoryURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func save(bookmarkData: Data, directoryURL: URL, modelFilename: String) {
        let folderName = directoryURL.lastPathComponent
        defaults?.set(bookmarkData, forKey: Keys.bookmark)
        defaults?.set(folderName, forKey: Keys.folderName)
        defaults?.set(modelFilename, forKey: Keys.modelFilename)
        savedInfo = SavedModelDirectoryInfo(folderName: folderName, modelFilename: modelFilename)
        associationRevision &+= 1
    }

    func resolveDirectoryURL() throws -> URL {
        guard let data = defaults?.data(forKey: Keys.bookmark) else {
            throw SavedModelDirectoryError.missingSavedDirectory
        }
        var stale = false
        let url: URL
        do {
            url = try resolve(data, stale: &stale)
        } catch {
            clear()
            throw SavedModelDirectoryError.staleBookmark
        }
        let startedScope = url.startAccessingSecurityScopedResource()
        if Self.isAppSandboxed {
            guard startedScope else {
                clear()
                throw SavedModelDirectoryError.staleBookmark
            }
        } else {
            let isReadableDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && FileManager.default.isReadableFile(atPath: url.path)
            guard isReadableDirectory else {
                if startedScope { url.stopAccessingSecurityScopedResource() }
                clear()
                throw SavedModelDirectoryError.staleBookmark
            }
        }
        if stale, let filename = savedInfo?.modelFilename, let refreshed = try? createBookmarkData(for: url) {
            save(bookmarkData: refreshed, directoryURL: url, modelFilename: filename)
        }
        return url
    }

    /// Inventory failures must not refresh or clear the saved import association.
    func inventoryDirectoryURL() throws -> URL {
        guard let data = defaults?.data(forKey: Keys.bookmark) else { throw SavedModelDirectoryError.missingSavedDirectory }
        var stale = false
        let url = try resolve(data, stale: &stale)
        guard !stale else { throw SavedModelDirectoryError.staleBookmark }
        return url
    }

    private func resolve(_ data: Data, stale: inout Bool) throws -> URL {
        let primaryOptions: URL.BookmarkResolutionOptions = Self.isAppSandboxed
            ? [.withSecurityScope, .withoutUI, .withoutMounting]
            : [.withoutUI, .withoutMounting]
        let fallbackOptions: URL.BookmarkResolutionOptions = Self.isAppSandboxed
            ? [.withoutUI, .withoutMounting]
            : [.withSecurityScope, .withoutUI, .withoutMounting]
        do {
            return try URL(resolvingBookmarkData: data, options: primaryOptions,
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            return try URL(resolvingBookmarkData: data, options: fallbackOptions,
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        }
    }

    func clear() {
        defaults?.removeObject(forKey: Keys.bookmark)
        defaults?.removeObject(forKey: Keys.folderName)
        defaults?.removeObject(forKey: Keys.modelFilename)
        savedInfo = nil
        associationRevision &+= 1
    }
}
