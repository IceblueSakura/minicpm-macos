import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import PDFKit
import SwiftUI

struct MacMainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.minicpmTheme) private var theme
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var displayMode: WorkspaceDisplayMode = .conversation
    @State private var showsModelSwitcher = false
    @State private var showsPrivacyPopover = false
    @State private var showsOnboarding = false
    @State private var showsPermissionPreview = false
    @State private var actionErrorMessage: String?

    let launch: LaunchArguments
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let companion: MacCompanionPanelController
    @Bindable var workspace: MacWorkspaceController
    let settingsRouter: SettingsNavigationRouter
    @Bindable var showcase: ReviewShowcaseState

    private var hasFlowHistory: Bool { !store.timeline.isEmpty || !store.recordings.isEmpty }

    private var privacyTitle: String {
        if prefs.offlineMode { return "离线模式 · 仅本机处理" }
        if prefs.iCloudSyncEnabled { return "本机处理 · 同步到你的 iCloud" }
        return "只在这台设备上处理"
    }

    private var privacyDetail: String {
        if prefs.offlineMode {
            return "离线模式已开启，已硬阻断全部外部网络请求；所有推理、语音与本机能力照常可用。"
        }
        if prefs.iCloudSyncEnabled {
            let scopeLabel = prefs.iCloudSyncScope == "withMedia" ? "正文、偏好、人设及归档媒体音频" : "正文、偏好与场景人设"
            return "所有推理与理解仍 100% 在这台 Mac 完成；你已开启 iCloud 私有同步（范围：\(scopeLabel)），存在你自己的 iCloud，开发者看不到。"
        }
        return "所有推理、语音、视觉与上下文均在这台 Mac 本机完成，内容不会离开设备。"
    }

    var body: some View {
        let isSim = workspace.isSimulation

        ZStack {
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
                    onDeleteConversation: deleteConversation,
                    mediaBridge: workspace.mediaBridge
                )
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
                    onToggleCompanionHUD: toggleCompanion,
                    onOpenModelLibrary: { openSettingsPage(.models) },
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
                    modelSwitcherDirectories: modelSwitcherDirectories,
                    showsContextRing: prefs.showsContextRing,
                    showsLoadHairline: prefs.showsLoadHairline,
                    retainUserMicAudio: prefs.retainUserMicAudio,
                    retainModelVoiceAudio: prefs.retainModelVoiceAudio,
                    retainSystemCoListenAudio: prefs.retainSystemCoListenAudio,
                    showcase: showcase
                )
            }
            .accessibilityHidden(prefs.isAppLocked)
            .allowsHitTesting(!prefs.isAppLocked)

            if prefs.isAppLocked {
                AppLockOverlayView {
                    prefs.isAppLocked = false
                }
            }
        }
        .frame(minWidth: 820, minHeight: 540)
        .background(MainWindowVisibilityObserver { visible in
            companion.setMainWindowVisible(visible)
        })
        // Single native macOS 26 Toolbar (zero duplicate New/Temp/Redaction buttons; no secondary quietBar).
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 10) {
                    ModelInlinePill(store: store) {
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
                if isSim {
                    reviewShowcaseMenu
                }

                Button {
                    showsPrivacyPopover.toggle()
                } label: {
                    Label(privacyTitle, systemImage: prefs.offlineMode ? "wifi.slash" : "checkmark.shield")
                        .labelStyle(.iconOnly)
                }
                .help(privacyTitle)
                .popover(isPresented: $showsPrivacyPopover, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(privacyTitle, systemImage: prefs.offlineMode ? "wifi.slash" : "checkmark.shield.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(prefs.offlineMode ? theme.amber : theme.jade)
                        Text(privacyDetail)
                            .font(.caption)
                            .foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("隐私脱敏") {
                                showsPrivacyPopover = false
                                openLocalRedactionWindow()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("隐私设置") {
                                showsPrivacyPopover = false
                                openSettingsPage(.privacySecurity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(14)
                    .frame(width: 300)
                }

                Button(companion.isVisible ? "隐藏伴侣" : "桌面伴侣", systemImage: "macwindow.on.rectangle", action: toggleCompanion)
                    .help("桌面伴侣 (⇧⌘L)")

                Button(action: openPerformanceMonitor) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "chart.xyaxis.line")
                        if store.currentPressure != .nominal {
                            Circle()
                                .fill(store.currentPressure == .critical ? theme.cinnabar : theme.amber)
                                .frame(width: 6, height: 6)
                                .offset(x: 2, y: -2)
                        }
                    }
                }
                .help("诊断与性能 (⌥⌘P)")
                .accessibilityLabel("诊断与性能")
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
                hasSimulatedICloudBackup: isSim,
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
        .sheet(isPresented: $showsPermissionPreview) {
            PermissionPrePromptSheet()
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
            if !prefs.isAppLocked, launch.contains("-onboarding") || (!isSim && !prefs.hasCompletedOnboarding) {
                showsOnboarding = true
            }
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

    /// Shown ONLY under `-sim` to give team reviewers 1-click access to all journeys, states, and themes.
    private var reviewShowcaseMenu: some View {
        Menu {
            Section("评审演示场景") {
                Toggle("展示 6 类对话流差异化卡片", isOn: $showcase.showsDifferentiatedCards)
                Toggle("输入框上下文占用小圆环（Codex）", isOn: $prefs.showsContextRing)
                Toggle("输入框底部负载色线（Flyme）", isOn: $prefs.showsLoadHairline)
                Button("预览首次欢迎引导流") { showsOnboarding = true }
                Button("预览应用隐私锁（I8）") { prefs.isAppLocked = true }
                Button("预览权限前置白话说明") { showsPermissionPreview = true }
                Button("打开独立脱敏轻浮窗") { openLocalRedactionWindow() }
            }
            Section("11 级全序状态横幅演示") {
                ForEach(ReviewShowcaseState.BannerDemo.allCases) { item in
                    Button {
                        showcase.activeBannerDemo = item
                    } label: {
                        HStack {
                            Text(item.title)
                            if showcase.activeBannerDemo == item { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            Section("外观快速切换") {
                Picker("表面", selection: $prefs.surfaceID) {
                    ForEach(SurfaceCatalog.all) { s in Text(s.name).tag(s.id) }
                }
                Picker("模型强调色", selection: $prefs.accentID) {
                    ForEach(ModelAccentCatalog.all) { a in Text(a.name).tag(a.id) }
                }
                Picker("深浅外观", selection: $prefs.appearance) {
                    ForEach(AppAppearance.allCases) { mode in Text(mode.label).tag(mode) }
                }
            }
        } label: {
            Label("评审剧本", systemImage: "sparkles.rectangle.stack")
        }
        .help("仅 -sim 演示模式可见：一键演示全部产品旅程、11 级横幅与外观组合")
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
            onOpenModelLibrary: { openSettingsPage(.models) },
            onChooseModelDirectory: {
                Task {
                    if let message = await MacDesktopActions.pickModelDirectory(store: store, savedStore: savedModels) {
                        actionErrorMessage = message
                    }
                }
            },
            onQuickScreenshot: {
                Task {
                    do { try await workspace.captureCompanionFrame() }
                    catch is CancellationError {}
                    catch { actionErrorMessage = error.localizedDescription }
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
