import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import Observation
import SwiftUI

struct MacMainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @SceneStorage("mac.showsInspector") private var showsInspector = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var actionErrorMessage: String?
    @State private var isPerformingVoiceAction = false
    @State private var audioPlayer: DualTrackAudioPlayer?
    @State private var simulatedReplay = SimulatedReplayController()
    @State private var cachedReplay: (id: UUID, samples: [WaveBarSample])?
    let launch: LaunchArguments
    let prefs: AppPreferences
    let store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let companion: MacCompanionPanelController

    var body: some View {
        let isSim = store.runtime is SimulationRuntime
        let progress = isSim ? simulatedReplay.progress : audioPlayer?.currentProgress
        let samples = (cachedReplay?.id == store.lastRecording?.id ? cachedReplay?.samples : nil) ?? []

        NavigationSplitView(columnVisibility: $columnVisibility) {
            ConversationSidebarView(
                store: store,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onOpenSettings: {
                    openSettings()
                    NSApp.activate()
                },
                onDeleteConversation: deleteConversation
            )
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
        } detail: {
            LiveWorkspaceView(
                store: store,
                onChooseModelDirectory: {
                    Task {
                        if let message = await MacDesktopActions.pickModelDirectory(store: store, savedStore: savedModels) {
                            actionErrorMessage = message
                        }
                    }
                },
                onToggleCompanionHUD: toggleCompanion,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onCaptureHDScreenFrame: {
                    try await MacDesktopActions.captureHDScreenFrame(isSimulation: isSim)
                },
                onChooseHDImageFrame: {
                    try await MacDesktopActions.chooseHDImageFrame()
                },
                replyFont: prefs.replyFont,
                savedModelFolderName: isSim ? nil : savedModels.savedInfo?.folderName,
                onLoadSavedModel: {
                    Task {
                        if let message = await MacDesktopActions.loadSavedDirectory(store: store, savedStore: savedModels) {
                            actionErrorMessage = message
                        }
                    }
                },
                onReloadModel: {
                    Task {
                        if let message = await MacDesktopActions.reloadCurrentDirectory(store: store, savedStore: savedModels) {
                            actionErrorMessage = message
                        }
                    }
                },
                replayProgress: progress,
                replaySamples: samples,
                onToggleReplay: toggleReplay,
                onStopReplay: stopReplay
            )
        }
        .frame(minWidth: 780, minHeight: 520)
        .background(MainWindowVisibilityObserver { visible in
            companion.setMainWindowVisible(visible)
        })
        .inspector(isPresented: $showsInspector) {
            DuplexInspectorView(
                store: store,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onChooseVoiceFile: { runVoice { try await MacDesktopActions.pickVoiceFile(store: store) } },
                onResetDefaultVoice: { runVoice { try await MacDesktopActions.resetDefaultVoice(store: store) } },
                onReloadModel: {
                    Task {
                        if let message = await MacDesktopActions.reloadCurrentDirectory(store: store, savedStore: savedModels) {
                            actionErrorMessage = message
                        }
                    }
                }
            )
            .inspectorColumnWidth(min: 260, ideal: 296, max: 360)
        }
        .toolbar {
            ToolbarItemGroup {
                Button("新建对话", systemImage: "square.and.pencil") {
                    try? store.createNewConversation(
                        isTemporary: prefs.defaultTemporary && !store.isLiveNonEnded,
                        scene: prefs.defaultScene
                    )
                }
                .disabled(store.isGeneratingTurn)
                .help("新建对话 (⌘N)")

                Button("临时对话", systemImage: "eye.slash") {
                    if !store.isLiveNonEnded { store.isTemporary.toggle() }
                }
                .symbolVariant(store.isTemporary ? .fill : .none)
                .disabled(store.isLiveNonEnded)

                Button(companion.isVisible ? "隐藏伴侣" : "桌面伴侣", systemImage: "macwindow.on.rectangle", action: toggleCompanion)
                    .help("显示或隐藏非抢焦桌面伴侣浮条 (⇧⌘L)")

                Button("运行详情", systemImage: "sidebar.right") { showsInspector.toggle() }
                    .keyboardShortcut("i")
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { actionErrorMessage != nil },
            set: { if !$0 { actionErrorMessage = nil } }
        ), presenting: actionErrorMessage) { _ in
            Button("好", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .onChange(of: store.isLiveNonEnded) { _, _ in
            companion.syncAutoPresence()
        }
        .onChange(of: store.lastRecording) { _, next in
            refreshReplaySamples(for: next)
        }
        .task {
            if audioPlayer == nil, !(store.runtime is SimulationRuntime) {
                audioPlayer = DualTrackAudioPlayer(recordingsDirectory: MacDesktopActions.recordingsDirectory())
            }
            refreshReplaySamples(for: store.lastRecording)
            configureCompanion()
            if launch.contains("-inspector") { showsInspector = true }
            if launch.contains("-perf") { openPerformanceMonitor() }
            if let mode = launch.flagValue("-companion") {
                if mode == "collapsed" { companion.show(expanded: false, summonedByUser: true) }
                if mode == "expanded" { companion.show(expanded: true, summonedByUser: true) }
            }
            if store.runtime is SimulationRuntime, store.bundleState == .unloaded {
                let request = MacDesktopActions.simulationLoadRequest(directory: URL(fileURLWithPath: "/tmp/minicpm-sim"),
                                                                      store: store)
                try? await store.loadModel(request)
            }
        }
    }

    private func toggleReplay(_ ref: DualTrackRecordingRef) {
        if store.runtime is SimulationRuntime {
            simulatedReplay.toggle(ref)
            return
        }
        guard let player = audioPlayer else { return }
        do {
            try player.togglePlayPause(ref)
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    private func stopReplay() {
        simulatedReplay.stop()
        audioPlayer?.stop()
    }

    private func refreshReplaySamples(for ref: DualTrackRecordingRef?) {
        guard let ref else {
            cachedReplay = nil
            stopReplay()
            return
        }
        if store.runtime is SimulationRuntime {
            let bars = (0..<72).map { index in
                let you = Double((index * 7 + 3) % 11) / 14.0
                let model = Double((index * 5 + 1) % 13) / 15.0
                return WaveBarSample(you: you, model: model, overlap: you > 0.45 && model > 0.45)
            }
            cachedReplay = (ref.id, bars)
            return
        }
        guard let player = audioPlayer else { return }
        let bars = player.waveformSamples(for: ref, barCount: 72).map {
            WaveBarSample(you: $0.you, model: $0.model, overlap: $0.overlap, frameTick: $0.frameTick)
        }
        cachedReplay = (ref.id, bars)
    }

    private func openPerformanceMonitor() {
        openWindow(id: "performance-monitor")
        NSApp.activate()
    }

    private func configureCompanion() {
        companion.configure(
            store: store,
            themeID: prefs.themeID,
            appearance: prefs.appearance,
            accentPreference: prefs.accentPreference,
            onOpenMainWindow: {
                openWindow(id: "main")
                NSApp.activate()
            },
            onQuickScreenshot: {
                Task {
                    do {
                        let jpeg = try await MacDesktopActions.captureHDScreenFrame(
                            isSimulation: store.runtime is SimulationRuntime
                        )
                        try await store.sendHDVisionFrame(jpeg, maxSliceNums: 4, note: nil)
                    } catch is CancellationError {
                    } catch {
                        actionErrorMessage = error.localizedDescription
                    }
                }
            }
        )
    }

    private func deleteConversation(_ id: UUID) {
        if store.activeConversationID == id {
            stopReplay()
        }
        do {
            try store.deleteConversation(id)
        } catch {
            actionErrorMessage = error.localizedDescription
            return
        }
        guard let deletedID = store.pendingDeletionConversation?.summary.id else { return }
        Task { [store] in
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            if store.pendingDeletionConversation?.summary.id == deletedID {
                store.commitConversationDeletion()
            }
        }
    }

    private func toggleCompanion() {
        configureCompanion()
        companion.toggle()
    }

    private func runVoice(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isPerformingVoiceAction else { return }
        isPerformingVoiceAction = true
        Task {
            defer { isPerformingVoiceAction = false }
            do {
                try await operation()
            } catch is CancellationError {
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }
}

@MainActor
@Observable
private final class SimulatedReplayController {
    private(set) var progress: RecordingPlaybackProgress?
    @ObservationIgnored private var timerTask: Task<Void, Never>?

    func toggle(_ ref: DualTrackRecordingRef) {
        if let current = progress, current.recordingID == ref.id {
            if current.isPlaying {
                pause()
            } else {
                resume(current)
            }
            return
        }
        let fresh = RecordingPlaybackProgress(recordingID: ref.id, isPlaying: true, elapsedSeconds: 0, durationSeconds: Double(max(1, ref.durationSeconds)))
        progress = fresh
        runTimer()
    }

    func pause() {
        timerTask?.cancel()
        timerTask = nil
        if let current = progress {
            progress = RecordingPlaybackProgress(recordingID: current.recordingID, isPlaying: false,
                                                 elapsedSeconds: current.elapsedSeconds, durationSeconds: current.durationSeconds)
        }
    }

    private func resume(_ current: RecordingPlaybackProgress) {
        progress = RecordingPlaybackProgress(recordingID: current.recordingID, isPlaying: true,
                                             elapsedSeconds: current.elapsedSeconds, durationSeconds: current.durationSeconds)
        runTimer()
    }

    func stop() {
        timerTask?.cancel()
        timerTask = nil
        progress = nil
    }

    private func runTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, let current = self.progress, current.isPlaying else { return }
                let next = current.elapsedSeconds + 0.1
                if next >= current.durationSeconds {
                    self.stop()
                    return
                }
                self.progress = RecordingPlaybackProgress(recordingID: current.recordingID, isPlaying: true,
                                                          elapsedSeconds: next, durationSeconds: current.durationSeconds)
            }
        }
    }
}

private struct MainWindowVisibilityObserver: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onChange = onChange
    }

    final class ObserverView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            clearObservers()
            guard let window else {
                Task { @MainActor in onChange?(false) }
                return
            }
            observedWindow = window
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification
            ]
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] notification in
                    let isVisible = notification.name != NSWindow.didMiniaturizeNotification &&
                        notification.name != NSWindow.willCloseNotification
                    Task { @MainActor in self?.onChange?(isVisible) }
                })
            }
            let visibleNow = window.isVisible && !window.isMiniaturized
            Task { @MainActor in onChange?(visibleNow) }
        }

        private func clearObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }

        isolated deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}
