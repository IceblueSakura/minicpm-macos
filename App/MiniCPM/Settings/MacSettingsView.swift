import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct MacSettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general = "通用"
        case appearance = "外观与主题"
        case voicePersona = "声音与人设"
        case liveSession = "实时会话"
        case models = "模型"
        case privacyData = "隐私与数据"
        case advanced = "高级"
        case about = "关于"

        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .voicePersona: "person.wave.2"
            case .liveSession: "waveform"
            case .models: "cpu"
            case .privacyData: "checkmark.shield"
            case .advanced: "slider.horizontal.3"
            case .about: "info.circle"
            }
        }
    }

    @Environment(\.openWindow) private var openWindow
    @State private var page: Page = .general
    @State private var actionErrorMessage: String?
    @State private var isPerformingVoiceAction = false

    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let companion: MacCompanionPanelController
    let lifecycleMonitor: MacSystemLifecycleMonitor

    var body: some View {
        HStack(spacing: 0) {
            List(Page.allCases, selection: $page) { item in
                Label(item.rawValue, systemImage: item.symbolName)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .frame(width: 192)

            Divider()

            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(page.rawValue)
        .frame(minWidth: 720, idealWidth: 780, maxWidth: 920, minHeight: 620, idealHeight: 650)
        .alert("操作未完成", isPresented: Binding(
            get: { actionErrorMessage != nil },
            set: { if !$0 { actionErrorMessage = nil } }
        ), presenting: actionErrorMessage) { _ in
            Button("好", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .onChange(of: store.showsTechInfo) { _, next in
            prefs.saveShowsTechInfo(next)
        }
        .onChange(of: prefs.autoShowCompanionInBackground) { _, next in
            companion.autoShowInBackground = next
        }
        .onChange(of: prefs.preventDisplaySleepDuringLive) { _, next in
            lifecycleMonitor.preventDisplaySleep = next
        }
        .onChange(of: prefs.effectiveLiveSystemPrompt) { _, next in
            store.customSystemPrompt = next
        }
        .onChange(of: store.idleTimeoutSeconds) { _, next in
            if prefs.idleTimeoutSeconds != next { prefs.idleTimeoutSeconds = next }
        }
        .onChange(of: store.preset) { _, next in
            if !(store.runtime is SimulationRuntime), prefs.preset != next {
                prefs.preset = next
            }
        }
        .onChange(of: store.params) { _, next in
            if !(store.runtime is SimulationRuntime), prefs.tuningParams != next {
                prefs.tuningParams = next
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch page {
        case .general:
            GeneralSettingsPage(prefs: prefs, store: store)
        case .appearance:
            AppearanceSettingsPage(prefs: prefs)
        case .voicePersona:
            VoiceAndPersonaSettingsPage(
                prefs: prefs,
                store: store,
                isPerformingVoiceAction: isPerformingVoiceAction,
                onChooseVoiceFile: { runVoice { try await MacDesktopActions.pickVoiceFile(store: store) } },
                onResetDefaultVoice: { runVoice { try await MacDesktopActions.resetDefaultVoice(store: store) } }
            )
        case .liveSession:
            LiveSessionSettingsPage(
                prefs: prefs,
                store: store,
                companion: companion,
                lifecycleMonitor: lifecycleMonitor,
                onToggleCompanion: toggleCompanion
            )
        case .models:
            ModelSettingsPage(
                store: store,
                savedModels: savedModels,
                onChooseModelDirectory: chooseModelDirectory,
                onLoadSavedModel: loadSavedModel,
                onReloadModel: reloadModel,
                onUnloadModel: unloadModel,
                onReportError: { actionErrorMessage = $0 }
            )
        case .privacyData:
            PrivacyAndDataSettingsPage(
                prefs: prefs,
                store: store,
                onClearAllConversations: clearAllConversations,
                onResetAllSettings: resetAllSettings
            )
        case .advanced:
            AdvancedSettingsPage(
                store: store,
                onReloadModel: reloadModel,
                onOpenPerformanceMonitor: openPerformanceMonitor
            )
        case .about:
            AboutSettingsPage()
        }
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

    private func chooseModelDirectory() {
        Task {
            if let message = await MacDesktopActions.pickModelDirectory(store: store, savedStore: savedModels) {
                actionErrorMessage = message
            }
        }
    }

    private func loadSavedModel() {
        Task {
            if let message = await MacDesktopActions.loadSavedDirectory(store: store, savedStore: savedModels) {
                actionErrorMessage = message
            }
        }
    }

    private func reloadModel() {
        Task {
            if let message = await MacDesktopActions.reloadCurrentDirectory(store: store, savedStore: savedModels) {
                actionErrorMessage = message
            }
        }
    }

    private func unloadModel() {
        Task {
            do {
                try await store.unloadModel()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    private func toggleCompanion() {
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
        companion.toggle()
    }

    private func openPerformanceMonitor() {
        openWindow(id: "performance-monitor")
        NSApp.activate()
    }

    private func clearAllConversations() {
        do {
            try store.clearAllConversations(
                makeTemporary: prefs.defaultTemporary,
                defaultScene: prefs.defaultScene
            )
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    private func resetAllSettings() {
        prefs.resetToDefaults()
        savedModels.clear()
        store.showsTechInfo = prefs.savedShowsTechInfo()
        store.idleTimeoutSeconds = prefs.idleTimeoutSeconds
        store.customSystemPrompt = prefs.effectiveLiveSystemPrompt
        store.scene = prefs.defaultScene
        if !(store.runtime is SimulationRuntime) {
            store.restoreSavedTuning(preset: prefs.preset, params: prefs.tuningParams)
        }
        companion.autoShowInBackground = prefs.autoShowCompanionInBackground
        lifecycleMonitor.preventDisplaySleep = prefs.preventDisplaySleepDuringLive
    }
}
