import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import Observation

/// App-owned resources shared by the main window, Settings, and companion commands.
@MainActor
@Observable
final class MacWorkspaceController {
    struct SimulatedPDF: Identifiable {
        let id: UUID
        let title: String
        let data: Data
    }

    private struct LiveTarget: Equatable {
        let conversationID: UUID
        let sessionID: UUID
        let isTemporary: Bool
    }

    private struct TranscriptionKey: Hashable {
        let conversationID: UUID
        let sessionID: UUID
    }

    private let store: DuplexSessionStore
    private let player: DualTrackAudioPlayer?
    private let archiver: ConversationMediaArchiver?
    private let transcriber: OfflineSpeechTranscriber?
    let isSimulation: Bool
    private let simulatedReplay = SimulatedReplayController()
    @ObservationIgnored private var simulatedAssets: [UUID: [UUID: SimulatedWorkspaceMedia]] = [:]
    @ObservationIgnored private var transcriptions: [TranscriptionKey: (token: UUID, task: Task<Void, Never>)] = [:]
    var simulatedPDF: SimulatedPDF?

    init(store: DuplexSessionStore) {
        self.store = store
        isSimulation = store.runtime is SimulationRuntime
        if !isSimulation, let conversations = store.conversation.persistence.directory {
            let recordings = MacDesktopActions.recordingsDirectory()
            player = DualTrackAudioPlayer(recordingsDirectory: recordings, conversationsDirectory: conversations)
            archiver = ConversationMediaArchiver(conversationsDirectory: conversations)
            transcriber = OfflineSpeechTranscriber(recordingsDirectory: recordings, conversationsDirectory: conversations)
        } else {
            player = nil
            archiver = nil
            transcriber = nil
        }
        store.onWillStartLiveSession = { [weak self] in self?.stopReplay() }
        store.conversation.onWillChangeActiveConversation = { [weak self] in
            self?.stopReplay()
            self?.simulatedPDF = nil
        }
        store.conversation.onDidDeleteConversation = { [weak self] id in
            self?.cancelTranscriptions(for: id)
            self?.simulatedAssets.removeValue(forKey: id)
        }
    }

    func seedSimulation(_ simulation: SimulationRuntime) throws {
        let chart = try SimulatedWorkspaceMedia.image(snapshot: false)
        let snapshot = try SimulatedWorkspaceMedia.image(snapshot: true)
        let pdf = try SimulatedWorkspaceMedia.pdf()
        if let id = simulation.seedShowcaseConversation(into: store, image: chart.asset, pdf: pdf.asset, snapshot: snapshot.asset) {
            simulatedAssets[id] = [chart.asset.id: chart, pdf.asset.id: pdf, snapshot.asset.id: snapshot]
        }
    }

    var progress: RecordingPlaybackProgress? { isSimulation ? simulatedReplay.progress : player?.currentProgress }

    var mediaBridge: WorkspaceMediaBridge {
        WorkspaceMediaBridge(loadThumbnail: { id, asset in try self.loadMedia(asset, for: id, thumbnail: true) },
                             loadOriginal: { id, asset in try self.loadMedia(asset, for: id, thumbnail: false) },
                             archive: archiveDraft, prepareTemporaryImage: Self.prepareInMemory,
                             removeArchivedAsset: { id, asset in try self.removeMedia(asset, for: id) },
                             openPDF: openPDF, prepareLiveJPEG: MacDesktopActions.prepareLiveJPEG,
                             sendLiveFrame: { jpeg, source, note, id, session in
                                 guard let target = self.liveTarget, target.conversationID == id, target.sessionID == session else {
                                     throw CancellationError()
                                 }
                                 try await self.sendFrame(jpeg, source: source, note: note, to: target)
                             }, allowsExport: !isSimulation, hasWorkspace: hasWorkspace, revealWorkspace: revealWorkspace)
    }

    func replayBridge(report: @escaping @MainActor (String) -> Void) -> WorkspaceReplayBridge {
        WorkspaceReplayBridge(toggleReplay: { ref in
            self.runReplay(ref, report: report) {
                if self.isSimulation { self.simulatedReplay.toggle(ref) }
                else { try self.player?.togglePlayPause(ref) }
            }
        }, seekReplay: { ref, seconds, play in
            self.runReplay(ref, report: report) {
                if self.isSimulation { self.simulatedReplay.seek(to: seconds, for: ref, startPlaying: play) }
                else { try self.player?.seek(to: seconds, for: ref, startPlaying: play) }
            }
        }, stopReplay: stopReplay, waveformSamples: waveformSamples, transcribeRecording: startTranscription)
    }

    func stopReplay() {
        simulatedReplay.stop()
        player?.stop()
    }

    private func runReplay(_ ref: DualTrackRecordingRef, report: (String) -> Void, action: () throws -> Void) {
        guard !store.isLiveNonEnded, !store.isTemporary, store.recordings.contains(where: { $0.id == ref.id }) else { return }
        do { try action() } catch { report(error.localizedDescription) }
    }

    private func waveformSamples(for ref: DualTrackRecordingRef) async -> [WaveBarSample] {
        let peaks: [WaveLevelSample]
        if let cached = ref.waveformPeaks, !cached.isEmpty { peaks = cached }
        else if isSimulation { peaks = SimulationRuntime.showcaseWaveform }
        else { peaks = await player?.loadWaveformSamples(for: ref) ?? [] }
        return peaks.map { WaveBarSample(you: $0.you, model: $0.model, overlap: $0.overlap, frameTick: $0.frameTick) }
    }

    private func loadMedia(_ asset: MediaAssetRef, for id: UUID, thumbnail: Bool) throws -> Data? {
        guard store.activeConversationID == id, !store.isTemporary else { throw CancellationError() }
        if isSimulation {
            let media = simulatedAssets[id]?[asset.id]
            return thumbnail ? media?.thumbnail ?? media?.original : media?.original
        }
        guard let archiver else { return nil }
        return thumbnail ? try archiver.readThumbnailData(asset, conversationID: id) : try archiver.readMediaData(asset, conversationID: id)
    }

    private func archiveDraft(conversationID: UUID, source: WorkspaceAttachmentSource) throws -> MediaAssetRef {
        guard store.activeConversationID == conversationID, !store.isTemporary, !store.isLiveNonEnded else { throw CancellationError() }
        return try archive(conversationID: conversationID, source: source)
    }

    private func archive(conversationID: UUID, source: WorkspaceAttachmentSource) throws -> MediaAssetRef {
        if isSimulation {
            let media = SimulatedWorkspaceMedia(try Self.inMemoryMedia(source))
            simulatedAssets[conversationID, default: [:]][media.asset.id] = media
            return media.asset
        }
        guard let archiver else { throw WorkspaceError.mediaUnavailable }
        switch source {
        case .image(let bytes, let name): return try archiver.archiveImage(bytes, originalFilename: name, conversationID: conversationID)
        case .file(let url): return try archiver.archiveFile(at: url, conversationID: conversationID)
        }
    }

    private func removeMedia(_ asset: MediaAssetRef, for id: UUID) throws {
        if isSimulation { simulatedAssets[id]?.removeValue(forKey: asset.id) }
        else { try archiver?.removeArchivedAsset(asset, conversationID: id) }
    }

    @concurrent
    private static func prepareInMemory(_ source: WorkspaceAttachmentSource) async throws -> (asset: MediaAssetRef, data: Data) {
        try Task.checkCancellation()
        return try inMemoryMedia(source)
    }

    private nonisolated static func inMemoryMedia(_ source: WorkspaceAttachmentSource) throws -> (asset: MediaAssetRef, data: Data) {
        switch source {
        case .image(let bytes, let name): return try ConversationMediaArchiver.prepareTemporaryImage(bytes, originalFilename: name)
        case .file(let url): return try ConversationMediaArchiver.prepareInMemoryAttachment(at: url)
        }
    }

    private func openPDF(_ id: UUID, _ asset: MediaAssetRef) throws {
        guard asset.kind == .document, store.activeConversationID == id, !store.isTemporary else { throw WorkspaceError.mediaUnavailable }
        if isSimulation, let bytes = simulatedAssets[id]?[asset.id]?.original {
            simulatedPDF = .init(id: asset.id, title: asset.originalFilename, data: bytes)
        } else if let archiver {
            let url = try archiver.mediaFileURL(asset, conversationID: id)
            guard NSWorkspace.shared.open(url) else { throw WorkspaceError.openFailed }
        } else { throw WorkspaceError.mediaUnavailable }
    }

    private func workspaceURL(_ id: UUID) -> URL? {
        guard !isSimulation, store.conversations.contains(where: { $0.id == id }),
              let url = store.conversation.persistence.workspaceDirectory(for: id),
              (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory else { return nil }
        return url
    }

    private func hasWorkspace(_ id: UUID) -> Bool { workspaceURL(id) != nil }

    private func revealWorkspace(_ id: UUID) throws {
        guard let url = workspaceURL(id), NSWorkspace.shared.open(url) else { throw WorkspaceError.openFailed }
    }

    private var liveTarget: LiveTarget? {
        guard store.lifecycle == .active, let id = store.liveConversationID, let session = store.activeLiveSessionUUID else { return nil }
        if store.liveSessionIsTemporary, store.activeConversationID != id { return nil }
        return LiveTarget(conversationID: id, sessionID: session, isTemporary: store.liveSessionIsTemporary)
    }

    /// Captures a screen frame from the HUD: feeds the active live session directly when running,
    /// or attaches it into the current main-window conversation draft without cross-session preemption.
    @discardableResult
    func captureFromHUD() async throws -> Bool {
        if store.isLiveNonEnded {
            guard let target = liveTarget else { throw StoreActionRejection.invalidState }
            let jpeg = try await MacDesktopActions.captureHDScreenFrame(isSimulation: isSimulation)
            try await sendFrame(jpeg, source: .image(jpeg, filename: "桌面截图.jpg"), note: nil, to: target)
            return false
        }
        guard !store.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        if store.conversations.isEmpty {
            try store.createNewConversation()
        }
        let jpeg = try await MacDesktopActions.captureHDScreenFrame(isSimulation: isSimulation)
        let source = WorkspaceAttachmentSource.image(jpeg, filename: "桌面截图.jpg")
        let attachment: TurnAttachment
        if store.isTemporary {
            let prepared = try await Self.prepareInMemory(source)
            store.temporaryMedia[prepared.asset.id] = prepared.data
            attachment = TurnAttachment(filename: prepared.asset.originalFilename, kind: .image,
                                        byteCount: prepared.asset.byteCount, asset: prepared.asset)
        } else {
            let asset = try archiveDraft(conversationID: store.activeConversationID, source: source)
            attachment = TurnAttachment(filename: asset.originalFilename, kind: .image,
                                        byteCount: asset.byteCount, asset: asset)
        }
        store.attachDraftItemOrPrompt(attachment)
        return true
    }

    private func sendFrame(_ jpeg: Data, source: WorkspaceAttachmentSource, note: String?, to target: LiveTarget) async throws {
        try Task.checkCancellation()
        guard liveTarget == target else { throw CancellationError() }
        let asset: MediaAssetRef
        if target.isTemporary {
            let prepared = try await Self.prepareInMemory(source)
            try Task.checkCancellation()
            guard liveTarget == target else { throw CancellationError() }
            asset = prepared.asset
            store.temporaryMedia[asset.id] = prepared.data
        } else {
            guard isSimulation || hasWorkspace(target.conversationID) else { throw WorkspaceError.mediaUnavailable }
            asset = try archive(conversationID: target.conversationID, source: source)
        }
        do {
            try await store.sendHDVisionFrame(jpeg, note: note, snapshotAsset: asset)
        } catch {
            if !store.conversation.containsLiveSnapshot(conversationID: target.conversationID, assetID: asset.id) {
                if target.isTemporary { store.temporaryMedia[asset.id] = nil }
                else { try removeMedia(asset, for: target.conversationID) }
            }
            throw error
        }
    }

    // MARK: - Background transcription and deletion

    private func startTranscription(conversationID: UUID, ref: DualTrackRecordingRef) {
        let key = TranscriptionKey(conversationID: conversationID, sessionID: ref.liveSessionID)
        guard !store.isLiveNonEnded, !store.isTemporary, store.activeConversationID == conversationID,
              store.recordings.contains(where: { $0.liveSessionID == key.sessionID }), transcriptions[key] == nil else { return }
        let token = UUID()
        store.setTranscriptionState(conversationID: conversationID, sessionID: key.sessionID, state: .transcribing)
        let task = Task { [weak self, transcriber, isSimulation] in
            let result: Result<[UserTranscriptSegment], any Error>
            do {
                if isSimulation {
                    try await Task.sleep(for: .milliseconds(550))
                    let end = Double(max(1, ref.durationSeconds))
                    result = .success([
                        .init(startSeconds: end * 0.04, endSeconds: end * 0.16, text: "帮我复盘周四的流量和完成量。"),
                        .init(startSeconds: end * 0.42, endSeconds: end * 0.62, text: "这组入口变化最大，先按设备类型拆开看看。")
                    ])
                } else if let transcriber {
                    result = .success(try await transcriber.transcribe(ref))
                } else { throw WorkspaceError.mediaUnavailable }
            } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            self?.finishTranscription(key, token: token, result: result)
        }
        transcriptions[key] = (token, task)
    }

    private func finishTranscription(_ key: TranscriptionKey, token: UUID, result: Result<[UserTranscriptSegment], any Error>) {
        guard transcriptions[key]?.token == token else { return }
        transcriptions.removeValue(forKey: key)
        guard store.conversations.contains(where: { $0.id == key.conversationID }) else { return }
        switch result {
        case .success(let segments):
            store.applyUserTranscription(conversationID: key.conversationID, sessionID: key.sessionID, segments: segments)
        case .failure(let error):
            store.setTranscriptionState(conversationID: key.conversationID, sessionID: key.sessionID,
                                        state: .unavailable(reason: error.localizedDescription))
        }
    }

    func reconcileActiveTranscriptionState() {
        let id = store.activeConversationID
        for ref in store.recordings where ref.transcriptionState == .transcribing {
            if transcriptions[.init(conversationID: id, sessionID: ref.liveSessionID)] == nil {
                store.setTranscriptionState(conversationID: id, sessionID: ref.liveSessionID, state: .idle)
            }
        }
    }

    private func cancelTranscriptions(for id: UUID, resetForUndo: Bool = false) {
        for key in transcriptions.keys.filter({ $0.conversationID == id }) {
            transcriptions.removeValue(forKey: key)?.task.cancel()
            if resetForUndo { store.setTranscriptionState(conversationID: id, sessionID: key.sessionID, state: .idle) }
        }
    }

    func deleteConversation(_ id: UUID, immediately: Bool = false) throws {
        guard store.liveConversationID != id else { throw StoreActionRejection.liveSessionBlocksGlobalSwitch }
        guard store.activeConversationID != id || !store.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        if store.activeConversationID == id { stopReplay() }
        if immediately {
            try store.deleteConversationImmediately(id)
        } else {
            // Reset before Core snapshots the pending conversation; undo must not restore a dead spinner.
            cancelTranscriptions(for: id, resetForUndo: true)
            try store.deleteConversation(id)
        }
    }

    func clearAllConversations(makeTemporary: Bool) throws {
        try store.clearAllConversations(makeTemporary: makeTemporary)
        for job in transcriptions.values { job.task.cancel() }
        transcriptions.removeAll()
        simulatedAssets.removeAll()
    }

    private enum WorkspaceError: LocalizedError {
        case mediaUnavailable, openFailed
        var errorDescription: String? {
            switch self {
            case .mediaUnavailable: "当前对话的附件无法读取。"
            case .openFailed: "无法打开此文件或工作区。"
            }
        }
    }
}
