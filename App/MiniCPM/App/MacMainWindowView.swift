import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import PDFKit
import SwiftUI

struct MacMainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var actionErrorMessage: String?
    @State private var isPerformingVoiceAction = false
    let launch: LaunchArguments
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let companion: MacCompanionPanelController
    @Bindable var workspace: MacWorkspaceController
    let settingsRouter: SettingsNavigationRouter

    var body: some View {
        let isSim = workspace.isSimulation

        NavigationSplitView(columnVisibility: $columnVisibility) {
            ConversationSidebarView(
                store: store,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onOpenSettings: {
                    settingsRouter.requestedPage = .general
                    openSettings()
                    NSApp.activate()
                },
                onNewConversation: { isTemporary in
                    try? store.createNewConversation(
                        isTemporary: (isTemporary || prefs.defaultTemporary) && !store.isLiveNonEnded
                    )
                },
                onDeleteConversation: deleteConversation,
                mediaBridge: workspace.mediaBridge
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
                onOpenModelLibrary: { openSettingsPage(.models) },
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onOpenPrivacySettings: { openSettingsPage(.privacySecurity) },
                onOpenLocalRedaction: openLocalRedactionWindow,
                onCaptureHDScreenFrame: {
                    try await MacDesktopActions.captureHDScreenFrame(isSimulation: isSim)
                },
                onChooseHDImageFrame: {
                    try await MacDesktopActions.chooseHDImageFrame()
                },
                replyFont: prefs.replyFont,
                customReplyFontFamily: prefs.customReplyFontName.isEmpty ? nil : prefs.customReplyFontName,
                isDeepThinking: $prefs.defaultDeepThinking,
                activePersonaTitle: prefs.activePersonaTitle,
                availablePersonaTitles: prefs.personaPresets.map(\.title),
                onSelectPersona: { title in prefs.applyPersonaByTitle(title) },
                iCloudSyncEnabled: prefs.iCloudSyncEnabled,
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
                replayProgress: workspace.progress,
                mediaBridge: workspace.mediaBridge,
                replayBridge: workspace.replayBridge { actionErrorMessage = $0 },
                modelSwitcherDirectories: modelSwitcherDirectories
            )
        }
        .frame(minWidth: 780, minHeight: 520)
        .background(MainWindowVisibilityObserver { visible in
            companion.setMainWindowVisible(visible)
        })
        .toolbar {
            ToolbarItemGroup {
                Button("新建对话", systemImage: "square.and.pencil") {
                    try? store.createNewConversation(
                        isTemporary: prefs.defaultTemporary && !store.isLiveNonEnded
                    )
                }
                .disabled(store.isGeneratingTurn)
                .help("新建对话 (⌘N)")

                Button("临时对话", systemImage: "eye.slash") {
                    if !store.isLiveNonEnded { store.isTemporary.toggle() }
                }
                .symbolVariant(store.isTemporary ? .fill : .none)
                .disabled(store.isLiveNonEnded)
                .help("切换无痕临时对话（零落盘、隔离个人偏好）")

                Button(companion.isVisible ? "隐藏伴侣" : "桌面伴侣", systemImage: "macwindow.on.rectangle", action: toggleCompanion)
                    .help("显示或隐藏非抢焦桌面伴侣浮条 (⇧⌘L)")

                Button("本地脱敏", systemImage: "checkmark.shield", action: openLocalRedactionWindow)
                    .help("打开本地隐私脱敏安检门")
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
        .onChange(of: store.activeConversationID) { workspace.reconcileActiveTranscriptionState() }
        .sheet(item: $workspace.simulatedPDF) { preview in
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(preview.title).font(.headline)
                    Spacer()
                    Button("关闭") { workspace.simulatedPDF = nil }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
                SimulatedPDFView(data: preview.data)
            }
            .frame(minWidth: 520, minHeight: 400)
        }
        .task {
            workspace.reconcileActiveTranscriptionState()
            configureCompanion()
            if launch.contains("-perf") { openPerformanceMonitor() }
            if let mode = launch.flagValue("-companion") {
                if mode == "collapsed" { companion.show(expanded: false, summonedByUser: true) }
                if mode == "expanded" { companion.show(expanded: true, summonedByUser: true) }
            }
            if store.runtime is SimulationRuntime, store.bundleState == .unloaded {
                let request = MacDesktopActions.simulationLoadRequest(directory: URL(fileURLWithPath: "/tmp/minicpm-sim"),
                                                                      store: store)
                try? await store.loadModel(request)
            } else if prefs.claimModelAutoloadOnLaunch(store: store, hasSavedDirectory: savedModels.savedInfo != nil) {
                if let message = await MacDesktopActions.loadSavedDirectory(store: store, savedStore: savedModels) {
                    actionErrorMessage = message
                }
            }
        }
    }

    private var modelSwitcherDirectories: ModelSwitcherDirectoryAccess {
        ModelSwitcherDirectoryAccess(readFiles: {
            guard !workspace.isSimulation else { return [:] }
            var files: [String: ModelWeightFiles] = [:]
            for profile in store.availableModels where MacDesktopActions.managedModelDirectory(for: profile) != nil {
                files[profile.id] = .downloaded
            }
            if let saved = savedModels.savedInfo {
                files[ModelCatalog.omni45.id] = .remembered(folderName: saved.folderName, revision: savedModels.associationRevision)
            }
            return files
        }, load: { profile, source in
            switch source {
            case .remembered(let folder, let revision):
                guard profile.id == ModelCatalog.omni45.id, store.place == .local, !store.isModelLoaded,
                      savedModels.associationRevision == revision, savedModels.savedInfo?.folderName == folder else {
                    return "记住的模型目录已变更，请重新选择。"
                }
                return await MacDesktopActions.loadSavedDirectory(store: store, savedStore: savedModels)
            case .downloaded:
                return await MacDesktopActions.loadManagedModel(profile, store: store)
            }
        })
    }

    private func openSettingsPage(_ page: MacSettingsView.Page) {
        settingsRouter.requestedPage = page
        openSettings()
        NSApp.activate()
    }

    private func openPerformanceMonitor() {
        openWindow(id: "performance-monitor")
        NSApp.activate()
    }

    private func openLocalRedactionWindow() {
        openWindow(id: "local-redaction")
        NSApp.activate()
    }

    private func configureCompanion() {
        companion.configure(
            store: store,
            prefs: prefs,
            onOpenMainWindow: {
                openWindow(id: "main")
                NSApp.activate()
            },
            onOpenLocalRedaction: openLocalRedactionWindow,
            onQuickScreenshot: {
                Task {
                    do {
                        try await workspace.captureCompanionFrame()
                    } catch is CancellationError {
                    } catch {
                        actionErrorMessage = error.localizedDescription
                    }
                }
            }
        )
    }

    private func deleteConversation(_ id: UUID) {
        do {
            try workspace.deleteConversation(id)
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    private func toggleCompanion() {
        configureCompanion()
        companion.toggle()
    }
}

private struct SimulatedPDFView: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = PDFDocument(data: data)
        view.autoScales = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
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
