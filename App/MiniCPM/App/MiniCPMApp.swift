import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import Observation
import SwiftUI

@MainActor
@Observable
final class AppPreferences {
    var themeID: String = ThemeCatalog.defaultID
    var appearance: AppAppearance = .system
    var accentPreference: AccentPreference = .system
    var keepInMenuBar: Bool = true
    var replyFont: ReplyFont = .system

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        func arg(_ flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), arguments.indices.contains(i + 1) else { return nil }
            return arguments[i + 1]
        }
        if let t = arg("-theme") { themeID = ThemeCatalog.resolve(t).id }
        if let a = arg("-appearance").flatMap(AppAppearance.init(rawValue:)) { appearance = a }
        if let acc = arg("-accent").flatMap(AccentPreference.init(rawValue:)) { accentPreference = acc }
    }
}

final class MiniCPMAppDelegate: NSObject, NSApplicationDelegate {
    static var keepsRunningInMenuBar = true
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Self.keepsRunningInMenuBar
    }
}

@main
struct MiniCPMApp: App {
    @NSApplicationDelegateAdaptor(MiniCPMAppDelegate.self) private var delegate
    @State private var prefs = AppPreferences()
    @State private var store: DuplexSessionStore
    @State private var companion = MacCompanionPanelController()
    @State private var showsMenuBarItem = true

    init() {
        let args = ProcessInfo.processInfo.arguments
        let useFake = args.contains("-fake")
        let runtime: any AssistantRuntime = useFake ? FakeAssistantRuntime() : OmniDuplexAdapter()
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let recordingsDir = appSupport.appendingPathComponent("MiniCPM/Recordings", isDirectory: true)
        let mediaHost: any MediaHost = useFake ? FakeMediaHost() : MacAudioHost(recordingsDirectory: recordingsDir)

        _store = State(
            initialValue: DuplexSessionStore(
                runtime: runtime,
                mediaHost: mediaHost,
                modelCapabilities: useFake
                    ? [.liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .localDirectoryImport]
                    : [.liveVoice, .localDirectoryImport],
                platformVerified: useFake
                    ? [.liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .localDirectoryImport]
                    : [.liveVoice, .localDirectoryImport]
            )
        )
    }

    var body: some Scene {
        Window("MiniCPM", id: "main") {
            MacMainWindowView(prefs: prefs, store: store, companion: companion)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
                .onChange(of: prefs.keepInMenuBar, initial: true) { _, keeps in
                    showsMenuBarItem = keeps
                    MiniCPMAppDelegate.keepsRunningInMenuBar = keeps
                }
                .onChange(of: prefs.themeID, initial: true) { _, _ in syncCompanionTheme() }
                .onChange(of: prefs.appearance, initial: true) { _, _ in syncCompanionTheme() }
                .onChange(of: prefs.accentPreference, initial: true) { _, _ in syncCompanionTheme() }
        }
        .defaultSize(width: 1200, height: 780)
        .commands { MiniCPMCommands(companion: companion, store: store, prefs: prefs) }

        Settings {
            MacSettingsView(prefs: prefs, store: store)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
        }

        MenuBarExtra("MiniCPM", systemImage: "waveform", isInserted: $showsMenuBarItem) {
            MacMenuBarView(store: store, companion: companion)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
        }
        .menuBarExtraStyle(.window)
    }

    private func syncCompanionTheme() {
        companion.updateTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
    }
}

private struct MiniCPMCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let companion: MacCompanionPanelController
    let store: DuplexSessionStore
    let prefs: AppPreferences

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button(companion.isVisible ? "隐藏桌面伴侣" : "显示桌面伴侣") {
                companion.configure(
                    store: store,
                    themeID: prefs.themeID,
                    appearance: prefs.appearance,
                    accentPreference: prefs.accentPreference
                ) {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                companion.toggle()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
        }
    }
}

private struct MacMainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @SceneStorage("mac.showsInspector") private var showsInspector = true
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore
    let companion: MacCompanionPanelController

    var body: some View {
        LiveWorkspaceView(
            store: store,
            onChooseModelDirectory: { Task { await pickModelDirectory() } },
            onToggleCompanionHUD: toggleCompanion
        )
        .frame(minWidth: 680, minHeight: 520)
        .inspector(isPresented: $showsInspector) {
            DuplexInspectorView(store: store)
                .inspectorColumnWidth(min: 260, ideal: 296, max: 360)
        }
        .toolbar {
            ToolbarItemGroup {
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
        .task {
            companion.configure(
                store: store,
                themeID: prefs.themeID,
                appearance: prefs.appearance,
                accentPreference: prefs.accentPreference
            ) {
                openWindow(id: "main")
                NSApp.activate()
            }
            let args = ProcessInfo.processInfo.arguments
            if let idx = args.firstIndex(of: "-companion"), args.indices.contains(idx + 1) {
                if args[idx + 1] == "collapsed" { companion.show(expanded: false, summonedByUser: true) }
                if args[idx + 1] == "expanded" { companion.show(expanded: true, summonedByUser: true) }
            }
        }
    }

    private func toggleCompanion() {
        companion.configure(
            store: store,
            themeID: prefs.themeID,
            appearance: prefs.appearance,
            accentPreference: prefs.accentPreference
        ) {
            openWindow(id: "main")
            NSApp.activate()
        }
        companion.toggle()
    }

    private func pickModelDirectory() async {
        let panel = NSOpenPanel()
        panel.title = "选择本地模型目录"
        panel.prompt = "导入"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let directory = panel.url else { return }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let ggufs = files.filter { $0.pathExtension == "gguf" && $0.lastPathComponent.hasPrefix("MiniCPM-o-4_5-") }
        guard ggufs.count == 1, let mainModel = ggufs.first else {
            directory.stopAccessingSecurityScopedResource()
            return
        }
        let req = BundleLoadRequest(directoryURL: directory, modelFilename: mainModel.lastPathComponent, params: store.params)
        try? await store.loadModel(req)
    }
}

private struct MacMenuBarView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController

    private var canUnload: Bool {
        if case .loaded = store.bundleState, !store.isLiveNonEnded { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                BrandMark().frame(width: 20, height: 20)
                Text("MiniCPM").font(.headline)
                Spacer()
                Text(store.isActivelyCapturing ? "采集中" : "就绪").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)

            Divider()

            Button(companion.isVisible ? "隐藏桌面伴侣" : "显示桌面伴侣") { companion.toggle() }
                .padding(.horizontal, 12)
            Button("打开主对话窗") { openWindow(id: "main"); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("释放模型内存") { Task { try? await store.unloadModel() } }
                .disabled(!canUnload)
                .padding(.horizontal, 12)

            Divider()

            Button("设置…") { openSettings(); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("退出 MiniCPM") { NSApp.terminate(nil) }
                .padding(.horizontal, 12)
        }
        .padding(.vertical, 10)
        .frame(width: 260)
    }
}

private struct MacSettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case appearance = "外观与主题"
        case general = "通用"
        var id: String { rawValue }
    }

    @State private var page: Page = .appearance
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $page) { item in
                Text(item.rawValue).tag(item)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Form {
                switch page {
                case .appearance:
                    Section("外观") {
                        Picker("外观", selection: $prefs.appearance) {
                            ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Picker("界面强调色", selection: $prefs.accentPreference) {
                            Text("跟随系统").tag(AccentPreference.system)
                            Text("跟随主题").tag(AccentPreference.theme)
                        }
                    }
                    Section("主题（纸与器）") {
                        ThemeSwatchGrid(selection: $prefs.themeID)
                    }
                case .general:
                    Section("桌面常驻与信息披露") {
                        Toggle("在菜单栏保留图标", isOn: $prefs.keepInMenuBar)
                        Toggle("显示技术信息", isOn: $store.showsTechInfo)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 680, height: 460)
    }
}
