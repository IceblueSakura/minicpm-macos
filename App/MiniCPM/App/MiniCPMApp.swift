import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import Observation
import SwiftUI

struct LaunchArguments {
    let arguments: [String]

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.arguments = arguments
    }

    func flagValue(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    func contains(_ flag: String) -> Bool {
        arguments.contains(flag)
    }
}

@MainActor
@Observable
final class AppPreferences {
    private enum Keys {
        static let themeID = "minicpm.prefs.themeID"
        static let appearance = "minicpm.prefs.appearance"
        static let accentPreference = "minicpm.prefs.accentPreference"
        static let keepInMenuBar = "minicpm.prefs.keepInMenuBar"
        static let replyFont = "minicpm.prefs.replyFont"
        static let showsTechInfo = "minicpm.prefs.showsTechInfo"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var themeFromLaunch = false
    @ObservationIgnored private var appearanceFromLaunch = false
    @ObservationIgnored private var accentFromLaunch = false

    var themeID: String {
        didSet {
            if !themeFromLaunch { defaults.set(themeID, forKey: Keys.themeID) }
        }
    }
    var appearance: AppAppearance {
        didSet {
            if !appearanceFromLaunch { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
        }
    }
    var accentPreference: AccentPreference {
        didSet {
            if !accentFromLaunch { defaults.set(accentPreference.rawValue, forKey: Keys.accentPreference) }
        }
    }
    var keepInMenuBar: Bool {
        didSet { defaults.set(keepInMenuBar, forKey: Keys.keepInMenuBar) }
    }
    var replyFont: ReplyFont {
        didSet { defaults.set(replyFont.rawValue, forKey: Keys.replyFont) }
    }

    init(launch: LaunchArguments = LaunchArguments(), defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedTheme = defaults.string(forKey: Keys.themeID).map { ThemeCatalog.resolve($0).id } ?? ThemeCatalog.defaultID
        let savedAppearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .system
        let savedAccent = defaults.string(forKey: Keys.accentPreference).flatMap(AccentPreference.init(rawValue:)) ?? .system
        let savedKeep = defaults.object(forKey: Keys.keepInMenuBar) as? Bool ?? true
        let savedFont = defaults.string(forKey: Keys.replyFont).flatMap(ReplyFont.init(rawValue:)) ?? .system

        if let t = launch.flagValue("-theme") {
            themeFromLaunch = true
            self.themeID = ThemeCatalog.resolve(t).id
        } else {
            self.themeID = savedTheme
        }
        if let a = launch.flagValue("-appearance").flatMap(AppAppearance.init(rawValue:)) {
            appearanceFromLaunch = true
            self.appearance = a
        } else {
            self.appearance = savedAppearance
        }
        if let acc = launch.flagValue("-accent").flatMap(AccentPreference.init(rawValue:)) {
            accentFromLaunch = true
            self.accentPreference = acc
        } else {
            self.accentPreference = savedAccent
        }
        self.keepInMenuBar = savedKeep
        self.replyFont = savedFont
    }

    func savedShowsTechInfo() -> Bool {
        defaults.object(forKey: Keys.showsTechInfo) as? Bool ?? true
    }

    func saveShowsTechInfo(_ value: Bool) {
        defaults.set(value, forKey: Keys.showsTechInfo)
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
    private let launch = LaunchArguments()
    @State private var prefs: AppPreferences
    @State private var store: DuplexSessionStore
    @State private var savedModels = SavedModelDirectoryStore()
    @State private var companion = MacCompanionPanelController()
    @State private var lifecycleMonitor = MacSystemLifecycleMonitor()
    @State private var showsMenuBarItem = true

    init() {
        let launch = LaunchArguments()
        let initialPrefs = AppPreferences(launch: launch)
        _prefs = State(initialValue: initialPrefs)

        if launch.contains("-sim") || launch.contains("-fake") {
            let sim = SimulationRuntime()
            if let name = launch.flagValue("-model") {
                sim.selectedModel = ModelCatalog.all.first { $0.id == name } ?? Self.simulationModelAlias(name)
            }
            let createdStore = DuplexSessionStore(
                runtime: sim,
                mediaHost: FakeMediaHost(),
                simulatedMemoryCapGiB: launch.contains("-cap16") ? 16 : nil
            )
            createdStore.showsTechInfo = initialPrefs.savedShowsTechInfo()
            sim.seedShowcaseHistory(into: createdStore)
            _store = State(initialValue: createdStore)
            return
        }

        let adapter = OmniDuplexAdapter()
        let mediaHost = MacAudioHost(recordingsDirectory: MacDesktopActions.recordingsDirectory())
        let createdStore = DuplexSessionStore(
            runtime: adapter,
            mediaHost: mediaHost,
            platformVerified: [.liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .voiceCloning, .localDirectoryImport],
            conversationsDirectory: MacDesktopActions.conversationsDirectory()
        )
        createdStore.showsTechInfo = initialPrefs.savedShowsTechInfo()
        adapter.onSystemPressureChanged = { [weak createdStore] level in
            Task { await createdStore?.applySystemPressure(level) }
        }
        _store = State(initialValue: createdStore)
    }

    private static func simulationModelAlias(_ name: String) -> ModelProfile {
        switch name.lowercased() {
        case "omni": ModelCatalog.omni45
        case "text", "15b": ModelCatalog.text15B
        case "vision1b", "1b": ModelCatalog.vision1B
        case "vision35b", "35b": ModelCatalog.vision35B
        default: ModelCatalog.omni45
        }
    }

    var body: some Scene {
        Window("MiniCPM", id: "main") {
            MacMainWindowView(launch: launch, prefs: prefs, store: store, savedModels: savedModels, companion: companion)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
                .onChange(of: prefs.keepInMenuBar, initial: true) { _, keeps in
                    showsMenuBarItem = keeps
                    MiniCPMAppDelegate.keepsRunningInMenuBar = keeps
                }
                .onChange(of: prefs.themeID, initial: true) { _, _ in syncCompanionTheme() }
                .onChange(of: prefs.appearance, initial: true) { _, _ in syncCompanionTheme() }
                .onChange(of: prefs.accentPreference, initial: true) { _, _ in syncCompanionTheme() }
                .onChange(of: store.showsTechInfo) { _, next in
                    prefs.saveShowsTechInfo(next)
                }
                .onChange(of: store.lifecycle, initial: true) { _, next in
                    lifecycleMonitor.startObserving(store: store)
                    lifecycleMonitor.syncSleepAssertion(isActive: next == .active)
                }
        }
        .defaultSize(width: 1200, height: 780)
        .defaultLaunchBehavior(.presented)
        .commands { MiniCPMCommands(companion: companion, store: store, prefs: prefs) }

        Window("性能监测", id: "performance-monitor") {
            PerformanceMonitorView(store: store)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
        }
        .defaultSize(width: 780, height: 760)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            MacSettingsView(prefs: prefs, store: store)
                .minicpmTheme(themeID: prefs.themeID, appearance: prefs.appearance, accentPreference: prefs.accentPreference)
        }

        MenuBarExtra("MiniCPM", systemImage: "waveform", isInserted: $showsMenuBarItem) {
            MacMenuBarView(store: store, companion: companion, prefs: prefs)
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
        CommandGroup(after: .newItem) {
            Button("新建对话") {
                try? store.createNewConversation()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(store.isGeneratingTurn)
        }

        CommandGroup(before: .sidebar) {
            Button(companion.isVisible ? "隐藏桌面伴侣" : "显示桌面伴侣") {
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
                            }
                        }
                    }
                )
                companion.toggle()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])

            Button("性能监测") {
                openWindow(id: "performance-monitor")
                NSApp.activate()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
        }
    }
}
