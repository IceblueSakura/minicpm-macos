import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import Observation

/// Bridges `DuplexSessionStore`'s `MediaHost` 5-parameter `startAudioCapture` contract directly into
/// `MacAudioHost`'s `.ambientRAMOnly` / `.focusedCall` and 3-track `AudioTrackRetentionPolicy` APIs.
@MainActor
final class MacAudioHostAdapter: MediaHost {
    let audioHost: MacAudioHost

    init(audioHost: MacAudioHost) {
        self.audioHost = audioHost
    }

    var captureTruth: HardwareCaptureTruth { audioHost.captureTruth }
    var currentOutputRoute: AudioOutputRoute { audioHost.currentOutputRoute }

    var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)? {
        get { audioHost.onCaptureTruthChanged }
        set { audioHost.onCaptureTruthChanged = newValue }
    }

    var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)? {
        get { audioHost.onRouteTransition }
        set { audioHost.onRouteTransition = newValue }
    }

    var onWaveSample: (@MainActor (WaveLevelSample) -> Void)? {
        get { audioHost.onWaveSample }
        set { audioHost.onWaveSample = newValue }
    }

    var onCapturedAudioUnit: (@MainActor (Data) -> Void)? {
        get { audioHost.onCapturedAudioUnit }
        set { audioHost.onCapturedAudioUnit = newValue }
    }

    var onPlayedFramesAdvanced: (@MainActor (UInt64, UInt64, UInt64) -> Void)? {
        get { audioHost.onPlayedFramesAdvanced }
        set { audioHost.onPlayedFramesAdvanced = newValue }
    }

    var onDeskPresenceObservation: (@MainActor (DeskPresenceObservation) -> Void)? {
        get { audioHost.onDeskPresenceObservation }
        set { audioHost.onDeskPresenceObservation = newValue }
    }

    func startAudioCapture(isTemporary: Bool) throws {
        try audioHost.startAudioCapture(isTemporary: isTemporary)
    }

    func startAudioCapture(isTemporary: Bool, conversationID: UUID?, sessionID: UUID?) throws {
        try audioHost.startAudioCapture(isTemporary: isTemporary, conversationID: conversationID, sessionID: sessionID)
    }

    func startAudioCapture(
        isTemporary: Bool,
        conversationID: UUID?,
        sessionID: UUID?,
        ramOnly: Bool,
        audioRetention: AudioRetentionPolicy
    ) throws {
        let mode: AudioCaptureMode = ramOnly ? .ambientRAMOnly : .focusedCall
        let mappedRetention = Self.mapRetention(audioRetention)
        if !ramOnly {
            audioHost.trackRetentionPolicy = mappedRetention
        }
        try audioHost.startAudioCapture(
            isTemporary: isTemporary,
            conversationID: (isTemporary || ramOnly) ? nil : conversationID,
            sessionID: (isTemporary || ramOnly) ? nil : sessionID,
            mode: mode,
            retentionPolicy: ramOnly ? .disabled : mappedRetention
        )
    }

    func pauseAudioCapture() {
        audioHost.pauseAudioCapture()
    }

    func resumeAudioCapture() throws {
        try audioHost.resumeAudioCapture()
    }

    func stopAudioCapture() {
        audioHost.stopAudioCapture()
    }

    func setMicMuted(_ muted: Bool) {
        audioHost.setMicMuted(muted)
    }

    func enqueueModelPlayback(_ pcm24k: Data, unitSeq: UInt64, epoch: UInt64) {
        audioHost.enqueueModelPlayback(pcm24k, unitSeq: unitSeq, epoch: epoch)
    }

    func flushPlaybackImmediately() {
        audioHost.flushPlaybackImmediately()
    }

    func finalizeRecording() -> DualTrackRecordingRef? {
        audioHost.finalizeRecording()
    }

    func reclaimRecording(_ ref: DualTrackRecordingRef) {
        audioHost.reclaimRecording(ref)
    }

    func startCameraPresenceSensing(deviceUniqueID: String?) throws {
        try audioHost.startCameraPresenceSensing(deviceUniqueID: deviceUniqueID)
    }

    func stopCameraPresenceSensing() {
        audioHost.stopCameraPresenceSensing()
    }

    static func mapRetention(_ policy: AudioRetentionPolicy) -> AudioTrackRetentionPolicy {
        AudioTrackRetentionPolicy(
            userMic: policy.userMic,
            modelVoice: policy.modelVoice,
            systemAudio: policy.systemAudio
        )
    }
}

/// App-owned resources shared by the main window, Settings, MenuBar, and companion HUD.
@MainActor
@Observable
final class MacWorkspaceController {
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
    let audioHost: MacAudioHost
    let reminderSync: EventKitReminderSync
    private let player: DualTrackAudioPlayer?
    private let archiver: ConversationMediaArchiver?
    private let transcriber: OfflineSpeechTranscriber?
    @ObservationIgnored private var transcriptions: [TranscriptionKey: (token: UUID, task: Task<Void, Never>)] = [:]

    init(
        store: DuplexSessionStore,
        audioHost: MacAudioHost,
        reminderSync: EventKitReminderSync
    ) {
        self.store = store
        self.audioHost = audioHost
        self.reminderSync = reminderSync
        if let conversations = store.conversation.persistence.directory {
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
        }
        store.conversation.onDidDeleteConversation = { [weak self] id in
            guard let self else { return }
            self.cancelTranscriptions(for: id)
            self.reminderSync.reconcileLocalNotifications(items: self.store.reminders.items)
        }
        syncAudioRetention(store.audioRetention)
    }

    var progress: RecordingPlaybackProgress? { player?.currentProgress }

    /// Synchronizes 3-track focused-call audio retention settings to both `DuplexSessionStore` and `MacAudioHost`.
    func syncAudioRetention(_ policy: AudioRetentionPolicy) {
        if store.audioRetention != policy {
            store.audioRetention = policy
        }
        audioHost.trackRetentionPolicy = MacAudioHostAdapter.mapRetention(policy)
    }

    /// Synchronizes meeting/call audio contention auto-yield policy to `MacAudioHost`.
    func syncAutoYieldOnContention(_ enabled: Bool) {
        audioHost.autoYieldAmbientOnContention = enabled
        if !enabled && store.isYieldedForAudioContention {
            store.handleAudioContentionChanged(active: false, sourceName: nil)
        }
    }

    /// Unified 3-tier presence mode transition handler shared by MenuBar, Settings, and Companion HUD:
    /// - Cleanly ends an active `.ambientListening` live session when stepping out of `.continuousAmbient`.
    /// - Resumes `MacAudioHost` after contention yield when explicitly returning to `.continuousAmbient`.
    /// - Auto-starts RAM-only ambient listening when Omni live voice is loaded and ready.
    func selectPresenceMode(_ mode: PresenceMode, companion: MacCompanionPanelController? = nil) {
        if mode != .continuousAmbient, store.isLiveNonEnded, store.liveSessionKind == .ambientListening {
            Task {
                await store.endLiveSession()
                store.setPresenceMode(mode)
                companion?.noteExplicitPresenceModeChange(mode)
            }
            return
        }
        store.setPresenceMode(mode)
        companion?.noteExplicitPresenceModeChange(mode)
        if mode == .continuousAmbient {
            if audioHost.isYieldedForContention {
                _ = try? audioHost.resumeAfterContention()
            }
            if store.isModelLoaded,
               !store.isLiveNonEnded,
               !store.isGeneratingTurn,
               store.capabilities.allows(.liveVoice) {
                Task {
                    try? await store.startAmbientListeningSession()
                }
            }
        }
    }

    /// 1-click return to `.continuousAmbient` after an operational step-down or contention yield,
    /// resuming `MacAudioHost`'s hardware capture graph if it had yielded for audio contention.
    func confirmReturnToContinuousAmbient() throws {
        try store.confirmReturnToContinuousAmbient()
        if audioHost.isYieldedForContention {
            _ = try audioHost.resumeAfterContention()
        }
    }

    /// Reads original image attachment bytes strictly in memory for turn-based Vision/OCR specialists.
    func loadAttachmentImageData(_ asset: MediaAssetRef) -> Data? {
        if let tempData = store.temporaryMedia[asset.id] {
            return tempData
        }
        guard !store.isTemporary, let archiver else { return nil }
        return try? archiver.readMediaData(asset, conversationID: store.activeConversationID)
    }

    /// Reconciles local `UNUserNotificationCenter` pending/cancelled reminder requests with `store.reminders`.
    func syncReminderNotifications() {
        reminderSync.reconcileLocalNotifications(items: store.reminders.items)
    }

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
                             }, allowsExport: true, hasWorkspace: hasWorkspace, revealWorkspace: revealWorkspace)
    }

    func replayBridge(report: @escaping @MainActor (String) -> Void) -> WorkspaceReplayBridge {
        WorkspaceReplayBridge(toggleReplay: { ref in
            self.runReplay(ref, report: report) {
                try self.player?.togglePlayPause(ref)
            }
        }, seekReplay: { ref, seconds, play in
            self.runReplay(ref, report: report) {
                try self.player?.seek(to: seconds, for: ref, startPlaying: play)
            }
        }, stopReplay: stopReplay, waveformSamples: waveformSamples, transcribeRecording: startTranscription)
    }

    func stopReplay() {
        player?.stop()
    }

    private func runReplay(_ ref: DualTrackRecordingRef, report: (String) -> Void, action: () throws -> Void) {
        guard !store.isLiveNonEnded, !store.isTemporary, store.recordings.contains(where: { $0.id == ref.id }) else { return }
        do { try action() } catch { report(error.localizedDescription) }
    }

    private func waveformSamples(for ref: DualTrackRecordingRef) async -> [WaveBarSample] {
        let peaks: [WaveLevelSample]
        if let cached = ref.waveformPeaks, !cached.isEmpty { peaks = cached }
        else { peaks = await player?.loadWaveformSamples(for: ref) ?? [] }
        return peaks.map { WaveBarSample(you: $0.you, model: $0.model, overlap: $0.overlap, frameTick: $0.frameTick) }
    }

    private func loadMedia(_ asset: MediaAssetRef, for id: UUID, thumbnail: Bool) throws -> Data? {
        guard store.activeConversationID == id, !store.isTemporary else { throw CancellationError() }
        guard let archiver else { return nil }
        return thumbnail ? try archiver.readThumbnailData(asset, conversationID: id) : try archiver.readMediaData(asset, conversationID: id)
    }

    private func archiveDraft(conversationID: UUID, source: WorkspaceAttachmentSource) throws -> MediaAssetRef {
        guard store.activeConversationID == conversationID, !store.isTemporary, !store.isLiveNonEnded else { throw CancellationError() }
        return try archive(conversationID: conversationID, source: source)
    }

    private func archive(conversationID: UUID, source: WorkspaceAttachmentSource) throws -> MediaAssetRef {
        guard let archiver else { throw WorkspaceError.mediaUnavailable }
        switch source {
        case .image(let bytes, let name): return try archiver.archiveImage(bytes, originalFilename: name, conversationID: conversationID)
        case .file(let url): return try archiver.archiveFile(at: url, conversationID: conversationID)
        }
    }

    private func removeMedia(_ asset: MediaAssetRef, for id: UUID) throws {
        try archiver?.removeArchivedAsset(asset, conversationID: id)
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
        guard asset.kind == .document, store.activeConversationID == id, !store.isTemporary, let archiver else {
            throw WorkspaceError.mediaUnavailable
        }
        let url = try archiver.mediaFileURL(asset, conversationID: id)
        guard NSWorkspace.shared.open(url) else { throw WorkspaceError.openFailed }
    }

    private func workspaceURL(_ id: UUID) -> URL? {
        guard store.allConversations.contains(where: { $0.id == id }),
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

    /// Captures a screen frame from the HUD:
    /// - Active live session: feeds the running call directly (avoiding cross-session `L4` preemption).
    /// - Non-live ordinary mode: routes cleanly into the pinned Today / Ambient Stream (`store.ambientStream`)
    ///   instead of creating a throwaway topic chat.
    /// - Temporary mode (`I5`): keeps media strictly in memory inside the temporary chat.
    @discardableResult
    func captureFromHUD() async throws -> Bool {
        guard !store.isAppLocked, !store.isScreenLocked else { throw StoreActionRejection.appLocked }
        if store.isLiveNonEnded {
            guard let target = liveTarget else { throw StoreActionRejection.invalidState }
            let jpeg = try await MacDesktopActions.captureHDScreenFrame()
            try await sendFrame(jpeg, source: .image(jpeg, filename: "桌面截图.jpg"), note: nil, to: target)
            return false
        }
        guard !store.isGeneratingTurn else { throw StoreActionRejection.invalidState }
        let jpeg = try await MacDesktopActions.captureHDScreenFrame()
        let source = WorkspaceAttachmentSource.image(jpeg, filename: "桌面截图.jpg")
        let attachment: TurnAttachment
        if store.isTemporary {
            let prepared = try await Self.prepareInMemory(source)
            store.temporaryMedia[prepared.asset.id] = prepared.data
            attachment = TurnAttachment(filename: prepared.asset.originalFilename, kind: .image,
                                        byteCount: prepared.asset.byteCount, asset: prepared.asset)
        } else {
            if !store.isViewingAmbientStream {
                try store.selectAmbientStream()
            }
            let asset = try archiveDraft(conversationID: store.ambientStreamID, source: source)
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
            guard target.conversationID == store.ambientStreamID || hasWorkspace(target.conversationID) else {
                throw WorkspaceError.mediaUnavailable
            }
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
        let task = Task { [weak self, transcriber] in
            let result: Result<[UserTranscriptSegment], any Error>
            do {
                if let transcriber {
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
        guard store.allConversations.contains(where: { $0.id == key.conversationID }) else { return }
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
        syncReminderNotifications()
    }

    func clearAmbientStream() throws {
        if store.isViewingAmbientStream { stopReplay() }
        cancelTranscriptions(for: store.ambientStreamID)
        try store.clearAmbientStream()
    }

    func clearAllConversations(makeTemporary: Bool) throws {
        try store.clearAllConversations(makeTemporary: makeTemporary)
        for job in transcriptions.values { job.task.cancel() }
        transcriptions.removeAll()
        audioHost.clearAmbientBuffer()
        syncReminderNotifications()
    }

    private enum WorkspaceError: LocalizedError {
        case mediaUnavailable, openFailed
        var errorDescription: String? {
            switch self {
            case .mediaUnavailable: AppLS("当前对话的附件无法读取。")
            case .openFailed: AppLS("无法打开此文件或工作区。")
            }
        }
    }
}
