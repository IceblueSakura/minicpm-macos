import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct MacMainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @SceneStorage("mac.showsInspector") private var showsInspector = false
    @State private var actionErrorMessage: String?
    @State private var isPerformingVoiceAction = false
    let launch: LaunchArguments
    let prefs: AppPreferences
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController

    var body: some View {
        LiveWorkspaceView(
            store: store,
            onChooseModelDirectory: {
                Task {
                    if let message = await MacDesktopActions.pickModelDirectory(store: store) {
                        actionErrorMessage = message
                    }
                }
            },
            onToggleCompanionHUD: toggleCompanion,
            onOpenPerformanceMonitor: openPerformanceMonitor,
            onCaptureHDScreenFrame: {
                try await MacDesktopActions.captureHDScreenFrame(isSimulation: store.runtime is SimulationRuntime)
            },
            onChooseHDImageFrame: {
                try await MacDesktopActions.chooseHDImageFrame()
            }
        )
        .frame(minWidth: 680, minHeight: 520)
        .inspector(isPresented: $showsInspector) {
            DuplexInspectorView(
                store: store,
                onOpenPerformanceMonitor: openPerformanceMonitor,
                onChooseVoiceFile: { runVoice { try await MacDesktopActions.pickVoiceFile(store: store) } },
                onResetDefaultVoice: { runVoice { try await MacDesktopActions.resetDefaultVoice(store: store) } }
            )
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
        .alert("操作未完成", isPresented: Binding(
            get: { actionErrorMessage != nil },
            set: { if !$0 { actionErrorMessage = nil } }
        ), presenting: actionErrorMessage) { _ in
            Button("好", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .task {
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
