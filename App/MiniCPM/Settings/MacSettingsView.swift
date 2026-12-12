import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct MacSettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general = "通用"
        case appearance = "外观"
        case voicePersona = "声音与人设"
        case liveSession = "实时与在场"
        case models = "模型与运行"
        case privacySecurity = "隐私与安全"
        case dataSync = "数据与同步"
        case about = "关于"

        var id: String { rawValue }

        var displayTitle: LocalizedStringResource {
            switch self {
            case .general: "通用"
            case .appearance: "外观"
            case .voicePersona: "声音与人设"
            case .liveSession: "实时与在场"
            case .models: "模型与运行"
            case .privacySecurity: "隐私与安全"
            case .dataSync: "数据与同步"
            case .about: "关于"
            }
        }

        var localizedTitle: String {
            switch self {
            case .general: AppLS("通用")
            case .appearance: AppLS("外观")
            case .voicePersona: AppLS("声音与人设")
            case .liveSession: AppLS("实时与在场")
            case .models: AppLS("模型与运行")
            case .privacySecurity: AppLS("隐私与安全")
            case .dataSync: AppLS("数据与同步")
            case .about: AppLS("关于")
            }
        }

        var symbolName: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .voicePersona: "person.wave.2"
            case .liveSession: "waveform"
            case .models: "cpu"
            case .privacySecurity: "checkmark.shield"
            case .dataSync: "externaldrive.badge.icloud"
            case .about: "info.circle"
            }
        }
    }

    @Environment(\.openWindow) private var openWindow
    @State private var actionErrorMessage: String?
    @State private var isPerformingVoiceAction = false

    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let companion: MacCompanionPanelController
    let lifecycleMonitor: MacSystemLifecycleMonitor
    let workspace: MacWorkspaceController
    @Bindable var settingsRouter: SettingsNavigationRouter

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(Page.allCases, selection: $settingsRouter.selectedPage) { item in
                Label(item.displayTitle, systemImage: item.symbolName)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .frame(minWidth: 200)
            .navigationSplitViewColumnWidth(min: 204, ideal: 218, max: 244)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(settingsRouter.selectedPage.localizedTitle)
        }
        .id(prefs.appLanguage)
        .frame(minWidth: 760, idealWidth: 824, maxWidth: 960, minHeight: 620, idealHeight: 660)
        .alert("操作未完成", isPresented: Binding(
            get: { actionErrorMessage != nil },
            set: { if !$0 { actionErrorMessage = nil } }
        ), presenting: actionErrorMessage) { _ in
            Button("好", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .onAppear { applyRequestedPageIfNeeded() }
        .onChange(of: settingsRouter.requestedPage) { _, _ in
            applyRequestedPageIfNeeded()
        }
        .onChange(of: store.isDeveloperMode) { _, next in
            prefs.saveDeveloperMode(next)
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
        .onChange(of: prefs.offlineMode) { _, next in
            store.offlineMode = next
        }
        .onChange(of: prefs.iCloudSyncEnabled) { _, next in
            store.backupOn = next
        }
        .onChange(of: prefs.proactivityLevel) { _, next in
            store.proactivityLevel = next
        }
        .onChange(of: prefs.autoYieldOnMeetingContention) { _, next in
            workspace.syncAutoYieldOnContention(next)
        }
        .onChange(of: prefs.audioRetentionPolicy) { _, next in
            workspace.syncAudioRetention(next)
        }
        .onChange(of: prefs.idleAutoUnloadPolicy) { _, next in
            store.idleAutoUnloadPolicy = next
        }
        .onChange(of: prefs.ambient24hTextRecall) { _, next in
            store.ambient24hTextRecall = next
        }
        .onChange(of: prefs.syncDurableToAppleReminders) { _, next in
            store.reminders.syncDurableToAppleReminders = next
        }
        .onChange(of: store.idleTimeoutSeconds) { _, next in
            if prefs.idleTimeoutSeconds != next { prefs.idleTimeoutSeconds = next }
        }
        .onChange(of: store.preset) { _, next in
            if prefs.preset != next {
                prefs.preset = next
            }
        }
        .onChange(of: store.params) { _, next in
            if prefs.tuningParams != next {
                prefs.tuningParams = next
            }
        }
    }

    private func applyRequestedPageIfNeeded() {
        if let target = settingsRouter.requestedPage {
            settingsRouter.selectedPage = target
            settingsRouter.requestedPage = nil
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch settingsRouter.selectedPage {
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
                onResetDefaultVoice: { runVoice { try await MacDesktopActions.resetDefaultVoice(store: store) } },
                onReportError: { actionErrorMessage = $0 }
            )
        case .liveSession:
            LiveSessionSettingsPage(
                prefs: prefs,
                store: store,
                companion: companion,
                workspace: workspace
            )
        case .models:
            ModelSettingsPage(
                prefs: prefs,
                store: store,
                savedModels: savedModels,
                onChooseModelDirectory: chooseModelDirectory,
                onLoadSavedModel: loadSavedModel,
                onReloadModel: reloadModel,
                onUnloadModel: unloadModel,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onReportError: { actionErrorMessage = $0 }
            )
        case .privacySecurity:
            PrivacyAndSecuritySettingsPage(
                prefs: prefs,
                store: store,
                workspace: workspace
            )
        case .dataSync:
            DataAndSyncSettingsPage(
                prefs: prefs,
                store: store,
                savedModels: savedModels,
                workspace: workspace,
                onDeleteConversation: { try workspace.deleteConversation($0, immediately: true) },
                onClearAmbientStream: { try workspace.clearAmbientStream() },
                onClearAllConversations: clearAllConversations,
                onResetAllSettings: resetAllSettings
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

    private func openPerformanceMonitor() {
        openWindow(id: "performance-monitor")
        NSApp.activate()
    }

    private func clearAllConversations() throws {
        try workspace.clearAllConversations(makeTemporary: prefs.defaultTemporary)
    }

    private func resetAllSettings() {
        guard !store.isLiveNonEnded, !store.isGeneratingTurn else { return }
        prefs.resetToDefaults()
        for profileID in savedModels.savedSpecialists.keys {
            (store.runtime as? any ModelImportRuntime)?.unregisterSpecialistWeights(forProfileID: profileID)
        }
        savedModels.clearAll()
        store.isDeveloperMode = prefs.savedDeveloperMode()
        store.idleTimeoutSeconds = prefs.idleTimeoutSeconds
        store.customSystemPrompt = prefs.effectiveLiveSystemPrompt
        store.offlineMode = prefs.offlineMode
        store.backupOn = prefs.iCloudSyncEnabled
        store.proactivityLevel = prefs.proactivityLevel
        workspace.syncAudioRetention(prefs.audioRetentionPolicy)
        workspace.syncAutoYieldOnContention(prefs.autoYieldOnMeetingContention)
        store.idleAutoUnloadPolicy = prefs.idleAutoUnloadPolicy
        store.ambient24hTextRecall = prefs.ambient24hTextRecall
        store.reminders.syncDurableToAppleReminders = prefs.syncDurableToAppleReminders
        store.setPresenceMode(.standby)
        store.restoreSavedTuning(preset: prefs.preset, params: prefs.tuningParams)
        companion.autoShowInBackground = prefs.autoShowCompanionInBackground
        lifecycleMonitor.preventDisplaySleep = prefs.preventDisplaySleepDuringLive
    }
}
