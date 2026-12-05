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
    var themeID: String = ThemeCatalog.defaultID
    var appearance: AppAppearance = .system
    var accentPreference: AccentPreference = .system
    var keepInMenuBar: Bool = true

    init(launch: LaunchArguments = LaunchArguments()) {
        if let t = launch.flagValue("-theme") { themeID = ThemeCatalog.resolve(t).id }
        if let a = launch.flagValue("-appearance").flatMap(AppAppearance.init(rawValue:)) { appearance = a }
        if let acc = launch.flagValue("-accent").flatMap(AccentPreference.init(rawValue:)) { accentPreference = acc }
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
    @State private var companion = MacCompanionPanelController()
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
            sim.seedShowcaseHistory(into: createdStore)
            _store = State(initialValue: createdStore)
            return
        }

        let adapter = OmniDuplexAdapter()
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let recordingsDir = appSupport.appendingPathComponent("MiniCPM/Recordings", isDirectory: true)
        let mediaHost = MacAudioHost(recordingsDirectory: recordingsDir)
        let createdStore = DuplexSessionStore(
            runtime: adapter,
            mediaHost: mediaHost,
            platformVerified: [.liveVoice, .visionStillFrame, .screenSharing, .duplexTextInject, .voiceCloning, .localDirectoryImport]
        )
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
            MacMainWindowView(launch: launch, prefs: prefs, store: store, companion: companion)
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
                    accentPreference: prefs.accentPreference,
                    onOpenMainWindow: {
                        openWindow(id: "main")
                        NSApp.activate()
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
