import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MiniCPMDuplexCore
import MiniCPMMacMedia
import UniformTypeIdentifiers

enum MacDesktopActions {
    private enum ActionError: LocalizedError {
        case invalidImage, invalidVoiceFile, temporaryVoiceCache

        var errorDescription: String? {
            switch self {
            case .invalidImage: "无法读取或转换这张图片。"
            case .invalidVoiceFile: "无法读取参考音色，请选择可读取的 WAV 文件。"
            case .temporaryVoiceCache: "临时对话禁止写入本地音色缓存，请先关闭临时对话模式。"
            }
        }
    }

    @MainActor
    static func captureHDScreenFrame(isSimulation: Bool) async throws -> Data {
        guard isSimulation else {
            return try await ScreenFrameCapture.captureDisplayJPEG()
        }
        return try SimulatedWorkspaceMedia.drawJPEG(snapshot: true)
    }

    @MainActor
    static func chooseHDImageFrame() async throws -> Data {
        let url = try await chooseFile(title: "选取高清图片", allowedContentTypes: [.png, .jpeg])
        defer { url.stopAccessingSecurityScopedResource() }
        try Task.checkCancellation()
        return try await loadHDImage(url)
    }

    @concurrent
    private static func loadHDImage(_ url: URL) async throws -> Data {
        let (_, data) = try ConversationMediaArchiver.prepareInMemoryAttachment(at: url)
        return try await prepareLiveJPEG(data)
    }

    @concurrent
    static func prepareLiveJPEG(_ data: Data) async throws -> Data {
        try Task.checkCancellation()
        guard data.count <= 64 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true else {
            throw ActionError.invalidImage
        }
        if type == UTType.jpeg.identifier as CFString, data.count <= 4 * 1024 * 1024 {
            return data
        }
        // Match the capture encoder's long edge without decoding an oversized image at full resolution.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw ActionError.invalidImage
        }
        return try ScreenFrameCapture.encodeBoundedJPEG(image)
    }

    @MainActor
    private static func chooseFile(title: String, allowedContentTypes: [UTType]) async throws -> URL {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = allowedContentTypes
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { throw CancellationError() }
        return url
    }

    @MainActor
    static func pickVoiceFile(store: DuplexSessionStore) async throws {
        guard store.canModifyLoadedModel else { throw StoreActionRejection.invalidState }
        let isSimulation = store.runtime is SimulationRuntime
        guard isSimulation || !store.isTemporary else { throw ActionError.temporaryVoiceCache }
        let url = try await chooseFile(title: "选择参考音色 WAV", allowedContentTypes: [.wav])
        defer { url.stopAccessingSecurityScopedResource() }
        let displayName = url.deletingPathExtension().lastPathComponent
        let referenceURL: URL
        if isSimulation {
            referenceURL = url
        } else {
            guard !store.isTemporary else { throw ActionError.temporaryVoiceCache }
            referenceURL = try cacheVoiceFile(url, named: displayName)
        }
        try await store.setVoiceProfile(VoiceProfileRequest(displayName: displayName, referenceAudioURL: referenceURL))
    }

    @MainActor
    static func resetDefaultVoice(store: DuplexSessionStore) async throws {
        let url: URL
        if store.runtime is SimulationRuntime {
            url = URL(fileURLWithPath: "/tmp/minicpm-sim/default_ref_audio.wav")
        } else {
            guard let bundled = Bundle.main.url(forResource: "default_ref_audio", withExtension: "wav") else {
                throw OmniDuplexAdapter.AdapterError.missingReferenceAudio
            }
            url = bundled
        }
        try await store.setVoiceProfile(VoiceProfileRequest(displayName: "默认参考音色", referenceAudioURL: url))
    }

    private static func cacheVoiceFile(_ url: URL, named displayName: String) throws -> URL {
        let source = url.resolvingSymlinksInPath()
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ActionError.invalidVoiceFile
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let sanitized = displayName.components(separatedBy: allowed.inverted).joined(separator: "_")
        let name = String(sanitized.unicodeScalars.prefix(60)).trimmingCharacters(in: .whitespaces)
        let manager = FileManager.default
        let directory = voiceCacheDirectory()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = "\(name.isEmpty ? "voice" : name).wav"
        let destination = directory.appendingPathComponent(filename)
        // Stage the copy on the same volume before making it visible to the inherited sandbox helper.
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: directory, create: true)
        defer { try? manager.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(filename)
        try manager.copyItem(at: source, to: staged)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staged, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: staged, to: destination)
        }
        return destination
    }

    @MainActor
    static func pickModelDirectory(store: DuplexSessionStore, savedStore: SavedModelDirectoryStore? = nil) async -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择本地模型目录"
        panel.prompt = "导入"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let directory = panel.url else { return nil }
        if store.runtime is OmniDuplexAdapter {
            let validation: OmniModelDirectoryValidation
            do {
                validation = try OmniDuplexAdapter.validateOmniDirectory(directory)
            } catch {
                directory.stopAccessingSecurityScopedResource()
                return error.localizedDescription
            }
            let appBookmark = try? savedStore?.createBookmarkData(for: directory)
            do {
                try await store.loadModel(BundleLoadRequest(
                    directoryURL: directory,
                    modelFilename: validation.modelFilename,
                    params: store.params,
                    enableVision: false
                ))
                if let appBookmark {
                    savedStore?.save(bookmarkData: appBookmark, directoryURL: directory, modelFilename: validation.modelFilename)
                }
                return nil
            } catch {
                // If Store rejected before entering adapter, release security scope cleanly.
                if error is StoreActionRejection {
                    directory.stopAccessingSecurityScopedResource()
                }
                return error.localizedDescription
            }
        } else if store.runtime is SimulationRuntime {
            defer { directory.stopAccessingSecurityScopedResource() }
            do {
                try await store.loadModel(simulationLoadRequest(directory: directory, store: store))
                return nil
            } catch {
                return error.localizedDescription
            }
        } else {
            directory.stopAccessingSecurityScopedResource()
            return "当前推理引擎不支持导入本地模型。"
        }
    }

    @MainActor
    static func loadSavedDirectory(store: DuplexSessionStore, savedStore: SavedModelDirectoryStore) async -> String? {
        if store.runtime is SimulationRuntime {
            do {
                try await store.loadModel(simulationLoadRequest(directory: URL(fileURLWithPath: "/tmp/minicpm-sim"), store: store))
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        guard store.runtime is OmniDuplexAdapter else {
            return "当前推理引擎不支持载入已保存目录。"
        }
        let directory: URL
        do {
            directory = try savedStore.resolveDirectoryURL()
        } catch {
            return error.localizedDescription
        }
        let validation: OmniModelDirectoryValidation
        do {
            validation = try OmniDuplexAdapter.validateOmniDirectory(directory)
        } catch {
            directory.stopAccessingSecurityScopedResource()
            savedStore.clear()
            return error.localizedDescription
        }
        do {
            try await store.loadModel(BundleLoadRequest(
                directoryURL: directory,
                modelFilename: validation.modelFilename,
                params: store.params,
                enableVision: false
            ))
            return nil
        } catch {
            if error is StoreActionRejection {
                directory.stopAccessingSecurityScopedResource()
            }
            return error.localizedDescription
        }
    }

    @MainActor
    static func reloadCurrentDirectory(store: DuplexSessionStore, savedStore: SavedModelDirectoryStore) async -> String? {
        if store.runtime is SimulationRuntime {
            do {
                if store.isModelLoaded { try await store.unloadModel() }
                try await store.loadModel(simulationLoadRequest(directory: URL(fileURLWithPath: "/tmp/minicpm-sim"), store: store))
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        guard savedStore.savedInfo != nil else {
            return await pickModelDirectory(store: store, savedStore: savedStore)
        }
        do {
            if store.isModelLoaded { try await store.unloadModel() }
        } catch {
            return error.localizedDescription
        }
        return await loadSavedDirectory(store: store, savedStore: savedStore)
    }

    static func appSupportDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("MiniCPM", isDirectory: true)
    }

    static func conversationsDirectory() -> URL { appSupportDirectory().appendingPathComponent("Conversations", isDirectory: true) }
    static func managedModelsDirectory() -> URL { appSupportDirectory().appendingPathComponent("Models", isDirectory: true) }

    /// Managed folders are keyed by the catalog ID. Merely checking readiness never creates them.
    static func managedModelDirectory(for profile: ModelProfile) -> URL? {
        guard (try? DualTrackRecorder.validateRelativeFilename(profile.id)) != nil else { return nil }
        let root = managedModelsDirectory()
        let folder = root.appendingPathComponent(profile.id, isDirectory: true)
        guard [appSupportDirectory(), root, folder].allSatisfy({ url in
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
        }) else { return nil }
        return folder
    }

    @MainActor
    static func loadManagedModel(_ profile: ModelProfile, store: DuplexSessionStore) async -> String? {
        guard store.runtime is OmniDuplexAdapter, store.place == .local, profile.id == ModelCatalog.omni45.id,
              store.selectedModel.id == profile.id, !store.isModelLoaded else { return "当前推理槽位无法载入此托管模型。" }
        guard let directory = managedModelDirectory(for: profile) else { return "找不到已下载的模型目录，请重新选择本机目录。" }
        do {
            let validated = try OmniDuplexAdapter.validateOmniDirectory(directory)
            try await store.loadModel(.init(directoryURL: directory, modelFilename: validated.modelFilename,
                                            params: store.params, enableVision: false))
            return nil
        } catch { return error.localizedDescription }
    }
    static func voiceCacheDirectory() -> URL { appSupportDirectory().appendingPathComponent("VoiceCache", isDirectory: true) }
    static func recordingsDirectory() -> URL { appSupportDirectory().appendingPathComponent("Recordings", isDirectory: true) }

    @MainActor
    static func simulationLoadRequest(directory: URL, store: DuplexSessionStore) -> BundleLoadRequest {
        BundleLoadRequest(
            directoryURL: directory,
            modelFilename: store.selectedModel.id,
            params: store.params,
            enableVision: store.selectedModel.capabilities.contains(.visionStillFrame)
        )
    }
}
