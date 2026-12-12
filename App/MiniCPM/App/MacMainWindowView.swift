import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct MacMainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.companionHotKey) private var hotKeys
    @Environment(\.modelDownloads) private var downloads
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var displayMode: WorkspaceDisplayMode = .conversation
    @State private var showsModelSwitcher = false
    @State private var showsOnboarding = false
    @State private var actionErrorMessage: String?

    let launch: LaunchArguments
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let companion: MacCompanionPanelController
    @Bindable var workspace: MacWorkspaceController
    let settingsRouter: SettingsNavigationRouter

    private var hasFlowHistory: Bool { !store.timeline.isEmpty || !store.recordings.isEmpty }

    /// The window title follows the open conversation: 今日, 临时对话 or the topic title.
    private var windowTitle: String {
        if store.isViewingAmbientStream { return AppLS("今日") }
        if store.isTemporary { return AppLS("临时对话") }
        let raw = store.conversations.first { $0.id == store.activeConversationID }?.title
        if raw == "新对话" { return AppLS("新对话") }
        if raw == "实时对话" { return AppLS("实时对话") }
        return raw ?? "Sidelamp"
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ConversationSidebarView(
                store: store,
                pinnedIDs: $prefs.pinnedConversationIDs,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onOpenModelLibrary: { openSettingsPage(.models) },
                onOpenSettings: { openSettingsPage(.general) },
                onNewConversation: { isTemporary in
                    try? store.createNewConversation(
                        isTemporary: (isTemporary || prefs.defaultTemporary) && !store.isLiveNonEnded
                    )
                },
                onToggleTemporary: {
                    try? store.toggleTemporaryConversation()
                },
                onDeleteConversation: deleteConversation,
                mediaBridge: workspace.mediaBridge,
                installedModels: modelSwitcherDirectories
            )
            .id(prefs.appLanguage)
            .navigationSplitViewColumnWidth(min: 208, ideal: 236, max: 280)
        } detail: {
            LiveWorkspaceView(
                store: store,
                displayMode: $displayMode,
                showsModelSwitcher: $showsModelSwitcher,
                onChooseModelDirectory: {
                    Task {
                        if let message = await MacDesktopActions.pickModelDirectory(store: store, savedStore: savedModels) {
                            actionErrorMessage = message
                        }
                    }
                },
                onOpenModelLibrary: { openSettingsPage(.models) },
                onCaptureHDScreenFrame: {
                    try await MacDesktopActions.captureHDScreenFrame()
                },
                onChooseHDImageFrame: {
                    try await MacDesktopActions.chooseHDImageFrame()
                },
                replyFont: prefs.replyFont,
                customReplyFontFamily: prefs.customReplyFontName.isEmpty ? nil : prefs.customReplyFontName,
                defaultDeepThinking: prefs.defaultDeepThinking,
                liveListenMode: $prefs.liveListenMode,
                activePersonaTitle: prefs.activePersonaTitle,
                availablePersonaTitles: prefs.personaPresets.map(\.title),
                onSelectPersona: { title in prefs.applyPersonaByTitle(title) },
                savedModelFolderName: savedModels.savedInfo?.folderName,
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
                modelSwitcherDirectories: modelSwitcherDirectories,
                showsContextRing: prefs.showsContextRing
            )
            .id(prefs.appLanguage)
        }
        .frame(minWidth: 820, minHeight: 540)
        .navigationTitle(windowTitle)
        .focusedSceneValue(\.showsModelSwitcher, $showsModelSwitcher)
        .background(MainWindowVisibilityObserver { visible in
            companion.setMainWindowVisible(visible)
        })
        // Single native macOS 26 Toolbar (zero duplicate New/Temp/Redaction buttons; no secondary quietBar).
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 10) {
                    ModelReadinessDot(store: store, installedModels: modelSwitcherDirectories) {
                        guard !store.isLiveNonEnded else { return }
                        showsModelSwitcher = true
                    }
                    if hasFlowHistory {
                        Picker("工作区视图", selection: $displayMode) {
                            Text("对话").tag(WorkspaceDisplayMode.conversation)
                            Text("流图").tag(WorkspaceDisplayMode.flow)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button(companion.isVisible ? AppLS("隐藏伴侣浮条") : AppLS("显示伴侣浮条"), systemImage: "capsule", action: toggleCompanion)
                    .help("伴侣浮条 (\(hotKeys?.combo.displayString ?? HotKeyCombo.companionDefault.displayString))")

                // The button icon is the always-on load gauge (no separate hairline or badge).
                let load = InstrumentText.loadSummary(in: store)
                Button(action: openPerformanceMonitor) {
                    LoadGaugeSymbol(fraction: load.fraction, severity: load.severity)
                }
                .help("\(load.help(isDeveloperMode: store.isDeveloperMode)) · 诊断与性能 (⌥⌘P)")
                .accessibilityLabel("诊断与性能")
                .accessibilityValue(load.plainStatus)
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
        .sheet(isPresented: $showsOnboarding) {
            WelcomeOnboardingSheet(
                store: store,
                directoryAccess: modelSwitcherDirectories,
                onChooseModelDirectory: {
                    Task {
                        if let message = await MacDesktopActions.pickModelDirectory(store: store, savedStore: savedModels) {
                            actionErrorMessage = message
                        }
                    }
                },
                onComplete: {
                    prefs.hasCompletedOnboarding = true
                    showsOnboarding = false
                }
            )
        }
        .onChange(of: store.isLiveNonEnded) { _, _ in
            companion.syncAutoPresence()
        }
        .onChange(of: store.presenceMode) { _, _ in
            companion.syncAutoPresence()
        }
        .onChange(of: store.activeConversationID) { workspace.reconcileActiveTranscriptionState() }
        .task {
            workspace.reconcileActiveTranscriptionState()
            configureCompanion()
            workspace.reminderSync.attach(store: store, onOpenMainWindow: {
                openWindow(id: "main")
                NSApp.activate()
            })
            if launch.contains("-onboarding") || !prefs.hasCompletedOnboarding {
                showsOnboarding = true
            }
            if launch.contains("-perf") { openPerformanceMonitor() }
            if let mode = launch.flagValue("-companion") {
                if mode == "collapsed" { companion.show(expanded: false, summonedByUser: true) }
                if mode == "expanded" { companion.show(expanded: true, summonedByUser: true) }
            }
            if prefs.claimModelAutoloadOnLaunch(store: store, hasSavedDirectory: savedModels.savedInfo != nil) {
                if let message = await MacDesktopActions.loadSavedDirectory(store: store, savedStore: savedModels) {
                    actionErrorMessage = message
                }
            }
        }
    }

    private var modelSwitcherDirectories: ModelSwitcherDirectoryAccess {
        ModelSwitcherDirectoryAccess(readFiles: {
            var files: [String: ModelWeightFiles] = [:]
            for profile in store.availableModels {
                if MacDesktopActions.managedModelDirectory(for: profile) != nil
                    || downloads?.hasInMemoryInstalledModel(profile.id) == true {
                    files[profile.id] = .downloaded
                }
            }
            if let saved = savedModels.savedInfo {
                files[ModelCatalog.omni45.id] = .remembered(folderName: saved.folderName, revision: savedModels.associationRevision)
            }
            for (profileID, info) in savedModels.savedSpecialists {
                files[profileID] = .remembered(folderName: info.folderName, revision: savedModels.associationRevision)
            }
            return files
        }, load: { profile, source in
            switch source {
            case .remembered(let folder, let revision):
                guard !store.residentModelIDs.contains(profile.id),
                      savedModels.associationRevision == revision else {
                    return AppLS("记住的模型目录已变更，请重新选择。")
                }
                if profile.id == ModelCatalog.omni45.id {
                    guard savedModels.savedInfo?.folderName == folder else {
                        return AppLS("记住的模型目录已变更，请重新选择。")
                    }
                    return await MacDesktopActions.loadSavedDirectory(store: store, savedStore: savedModels)
                }
                guard savedModels.savedSpecialists[profile.id]?.folderName == folder else {
                    return AppLS("记住的模型目录已变更，请重新选择。")
                }
                return await MacDesktopActions.loadSavedSpecialist(profile, store: store, savedStore: savedModels)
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

    private func configureCompanion() {
        companion.configure(
            store: store,
            prefs: prefs,
            workspace: workspace,
            openMainWindow: {
                openWindow(id: "main")
                NSApp.activate()
            },
            onError: { actionErrorMessage = $0 }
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
