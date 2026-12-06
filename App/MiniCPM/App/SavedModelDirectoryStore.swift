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

/// Persists app-scope security-scoped bookmarks for the last validated local model folder (A3).
/// Cross-relaunch handoff to the inherited-sandbox Helper must be verified on signed builds [待实测].
@MainActor
@Observable
final class SavedModelDirectoryStore {
    private enum Keys {
        static let bookmark = "minicpm.savedModelDirectory.bookmark"
        static let folderName = "minicpm.savedModelDirectory.folderName"
        static let modelFilename = "minicpm.savedModelDirectory.modelFilename"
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
        do {
            return try directoryURL.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            return try directoryURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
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
        guard url.startAccessingSecurityScopedResource() else {
            clear()
            throw SavedModelDirectoryError.staleBookmark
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
        try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    func clear() {
        defaults?.removeObject(forKey: Keys.bookmark)
        defaults?.removeObject(forKey: Keys.folderName)
        defaults?.removeObject(forKey: Keys.modelFilename)
        savedInfo = nil
        associationRevision &+= 1
    }
}
