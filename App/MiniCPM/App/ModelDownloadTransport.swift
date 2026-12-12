import CryptoKit
import Foundation
import MiniCPMDuplexCore

/// Managed download manifests. Real download sources are not chosen yet, so the built-in manifests carry
/// no sources (the UI shows downloads as not yet open); DEBUG builds can point `-model-catalog <file.json>`
/// at a local mock manifest list to exercise the downloader end to end.
enum ModelDownloadCatalog {
    static func manifests(launch: LaunchArguments) -> [ModelDownloadManifest] {
        #if DEBUG
        if let path = launch.flagValue("-model-catalog"),
           let data = try? Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)),
           let manifests = try? JSONDecoder().decode([ModelDownloadManifest].self, from: data) {
            return manifests
        }
        #endif
        return builtIn
    }

    /// Sizes follow the catalog estimates until the published file lists are pinned with the sources.
    static let builtIn: [ModelDownloadManifest] = ModelCatalog.all.filter { $0.availabilityNote == nil }.map { profile in
        var files = [ModelDownloadFile(path: "\(profile.id).gguf", bytes: Int64(profile.estimatedWeightBytes))]
        if profile.estimatedVisionEncoderBytes > 0 {
            files.append(ModelDownloadFile(path: "mmproj-\(profile.id).gguf", bytes: Int64(profile.estimatedVisionEncoderBytes)))
        }
        return ModelDownloadManifest(profileID: profile.id, files: files, sources: [])
    }
}

/// URLSession transport for managed downloads. Partial files live in `Models/.partial/<id>/` and move to
/// `Models/<id>/` once verified; both are excluded from Time Machine when created.
nonisolated final class URLSessionModelDownloadTransport: ModelDownloadTransport {
    private let modelsRoot: URL
    private let session: URLSession

    init(modelsRoot: URL) {
        self.modelsRoot = modelsRoot
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration)
    }

    private var partialRoot: URL { modelsRoot.appendingPathComponent(".partial", isDirectory: true) }

    private func partialDirectory(for manifest: ModelDownloadManifest) -> URL {
        partialRoot.appendingPathComponent(manifest.profileID, isDirectory: true)
    }

    func partialBytes(for manifest: ModelDownloadManifest) async -> Int64 {
        let directory = partialDirectory(for: manifest)
        return manifest.files.reduce(0) { sum, file in
            guard let url = Self.resolve(file.path, in: directory) else { return sum }
            return sum + min(Self.fileSize(url), file.bytes)
        }
    }

    func availableDiskBytes() async -> Int64? {
        var probe = modelsRoot
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    func download(
        _ manifest: ModelDownloadManifest,
        progress: @escaping @Sendable (Int64) -> Void,
        record: @escaping @Sendable (NetworkTransferRecord) -> Void
    ) async throws {
        try Self.makeExcludedDirectory(modelsRoot)
        try Self.makeExcludedDirectory(partialRoot)
        try Self.makeExcludedDirectory(partialDirectory(for: manifest))
        var lastFailure: Error?
        for source in manifest.sources {
            try Task.checkCancellation()
            guard await probe(source, manifest: manifest, record: record) else { continue }
            do {
                try await fetchAll(from: source, manifest: manifest, progress: progress, record: record)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Carry the bytes received so far to the next source.
                lastFailure = error
            }
        }
        if let lastFailure {
            throw ModelDownloadTransportError.interrupted(lastFailure.localizedDescription)
        }
        throw ModelDownloadTransportError.noSource
    }

    @concurrent
    func verify(_ manifest: ModelDownloadManifest) async throws -> Bool {
        let directory = partialDirectory(for: manifest)
        for file in manifest.files {
            guard let url = Self.resolve(file.path, in: directory), Self.fileSize(url) == file.bytes else { return false }
            guard let expected = file.sha256?.lowercased() else { continue }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: chunk)
            }
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { return false }
        }
        return true
    }

    func install(_ manifest: ModelDownloadManifest) async throws {
        let destination = modelsRoot.appendingPathComponent(manifest.profileID, isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: partialDirectory(for: manifest), to: destination)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var installed = destination
        try installed.setResourceValues(values)
    }

    func removePartial(_ manifest: ModelDownloadManifest) async {
        try? FileManager.default.removeItem(at: partialDirectory(for: manifest))
    }

    // MARK: Probing and fetching

    /// A source qualifies only when every file answers with its expected length (an error or captive page fails).
    private func probe(_ source: URL, manifest: ModelDownloadManifest,
                       record: @escaping @Sendable (NetworkTransferRecord) -> Void) async -> Bool {
        for file in manifest.files {
            var request = URLRequest(url: source.appendingPathComponent(file.path))
            request.httpMethod = "HEAD"
            let response = try? await session.data(for: request).1
            // `I7`: only a request that reached the source (it answered) is logged; a refused connection is not.
            if response != nil {
                record(NetworkTransferRecord(purpose: .sourceProbe, host: source.host() ?? source.absoluteString,
                                             file: file.path, bytes: 0))
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength == file.bytes else { return false }
        }
        return true
    }

    private func fetchAll(from source: URL, manifest: ModelDownloadManifest,
                          progress: @escaping @Sendable (Int64) -> Void,
                          record: @escaping @Sendable (NetworkTransferRecord) -> Void) async throws {
        let directory = partialDirectory(for: manifest)
        var completed: Int64 = 0
        for file in manifest.files {
            guard let destination = Self.resolve(file.path, in: directory) else {
                throw ModelDownloadTransportError.interrupted(AppLS("清单中的文件路径无效。"))
            }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            var existing = Self.fileSize(destination)
            if existing > file.bytes {
                try FileManager.default.removeItem(at: destination)
                existing = 0
            }
            if existing < file.bytes {
                let baseline = completed
                let stream = FileStream(destination: destination, existing: existing) { written in
                    progress(baseline + written)
                }
                var request = URLRequest(url: source.appendingPathComponent(file.path))
                if existing > 0 { request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range") }
                defer {
                    if stream.didRespond {
                        record(NetworkTransferRecord(purpose: .modelDownload, host: source.host() ?? source.absoluteString,
                                                     file: file.path, bytes: stream.transferred))
                    }
                }
                try await stream.run(request, on: session)
                guard Self.fileSize(destination) == file.bytes else {
                    throw ModelDownloadTransportError.interrupted(AppLS("\(file.path) 长度与清单不一致。"))
                }
            }
            completed += file.bytes
            progress(completed)
        }
    }

    // MARK: Files

    private static func resolve(_ relativePath: String, in directory: URL) -> URL? {
        let components = relativePath.split(separator: "/")
        guard !relativePath.hasPrefix("/"), !components.isEmpty,
              !components.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        return directory.appendingPathComponent(relativePath)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func makeExcludedDirectory(_ url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var directory = url
        try directory.setResourceValues(values)
    }
}

/// Streams one ranged GET into a file: appends on `206`, restarts the file on a plain `200`.
private nonisolated final class FileStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let lock = NSLock()
    private var existing: Int64
    private var handle: FileHandle?
    private var _transferred: Int64 = 0
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?
    private let onWritten: @Sendable (Int64) -> Void

    init(destination: URL, existing: Int64, onWritten: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.existing = existing
        self.onWritten = onWritten
    }

    private var _didRespond = false

    var transferred: Int64 { lock.withLock { _transferred } }
    /// The source answered, so the request counts as sent (`I7`).
    var didRespond: Bool { lock.withLock { _didRespond } }

    func run(_ request: URLRequest, on session: URLSession) async throws {
        let task = session.dataTask(with: request)
        task.delegate = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async
        -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else { return .cancel }
        lock.withLock { _didRespond = true }
        do {
            switch http.statusCode {
            case 206:
                break
            case 200:
                lock.withLock { existing = 0 }
                try? FileManager.default.removeItem(at: destination)
            default:
                lock.withLock { failure = ModelDownloadTransportError.interrupted(AppLS("来源返回状态 \(http.statusCode)。")) }
                return .cancel
            }
            if !FileManager.default.fileExists(atPath: destination.path) {
                FileManager.default.createFile(atPath: destination.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: destination)
            try handle.seekToEnd()
            lock.withLock { self.handle = handle }
            return .allow
        } catch {
            lock.withLock { failure = error }
            return .cancel
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let written: Int64? = lock.withLock {
            guard let handle else { return nil }
            do {
                try handle.write(contentsOf: data)
                _transferred += Int64(data.count)
                return existing + _transferred
            } catch {
                failure = error
                return nil
            }
        }
        if let written { onWritten(written) } else { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, failure): (CheckedContinuation<Void, Error>?, Error?) = lock.withLock {
            try? handle?.close()
            handle = nil
            defer { self.continuation = nil }
            return (self.continuation, self.failure)
        }
        if let failure {
            continuation?.resume(throwing: failure)
        } else if let error = error as? URLError, error.code == .cancelled {
            continuation?.resume(throwing: CancellationError())
        } else if let error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
    }
}
