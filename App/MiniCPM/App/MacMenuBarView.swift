import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct MacMenuBarView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let prefs: AppPreferences
    let settingsRouter: SettingsNavigationRouter

    private var modelStatus: String {
        if store.isActivelyCapturing { return "对话采集中" }
        if store.isModelLoaded { return "已就绪" }
        return "未加载"
    }

    private func memorySize(_ bytes: UInt64) -> String {
        let mib = Double(bytes) / (1024 * 1024)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return mib >= 1024 ? "\((mib / 1024).formatted(format)) GiB" : "\(mib.formatted(format)) MiB"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                BrandMark().frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sideband").font(.headline)
                    Text(store.selectedModel.displayName).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    if store.isActivelyCapturing {
                        Circle().fill(theme.cinnabar).frame(width: 6, height: 6)
                    }
                    Text(modelStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)

            let footprint = store.footprint
            if footprint.appBytes != nil || footprint.helperBytes != nil {
                HStack(spacing: 8) {
                    if let bytes = footprint.appBytes {
                        Text("\(store.showsTechInfo ? "App" : "界面") \(memorySize(bytes))")
                    }
                    if let bytes = footprint.helperBytes {
                        let base = store.showsTechInfo ? "Helper" : "引擎"
                        let label = store.runtime is SimulationRuntime ? "模拟\(base)" : base
                        Text("\(label) \(memorySize(bytes))")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
            }

            if store.isModelLoaded, prefs.idleAutoUnloadMinutes > 0 {
                Text("闲置 \(prefs.idleAutoUnloadMinutes) 分钟自动释放内存")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
            }

            Divider()

            Button(companion.isVisible ? "隐藏桌面伴侣" : "显示桌面伴侣 (⇧⌘L)") {
                companion.configure(
                    store: store,
                    prefs: prefs,
                    onOpenMainWindow: {
                        openWindow(id: "main")
                        NSApp.activate()
                    },
                    onOpenLocalRedaction: {
                        openWindow(id: "local-redaction")
                        NSApp.activate()
                    },
                    onOpenModelLibrary: {
                        settingsRouter.requestedPage = .models
                        openSettings()
                        NSApp.activate()
                    },
                    onOpenPerformanceMonitor: {
                        openWindow(id: "performance-monitor")
                        NSApp.activate()
                    }
                )
                companion.toggle()
            }
            .padding(.horizontal, 12)

            Button("打开主对话窗") { openWindow(id: "main"); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("新建对话 (⌘N)") {
                try? store.createNewConversation(isTemporary: prefs.defaultTemporary && !store.isLiveNonEnded)
                openWindow(id: "main"); NSApp.activate()
            }
            .disabled(store.isGeneratingTurn)
            .padding(.horizontal, 12)

            Button("新建临时对话") {
                try? store.createNewConversation(isTemporary: true)
                openWindow(id: "main"); NSApp.activate()
            }
            .disabled(store.isGeneratingTurn || store.isLiveNonEnded)
            .padding(.horizontal, 12)

            Button("隐私脱敏") { openWindow(id: "local-redaction"); NSApp.activate() }
                .padding(.horizontal, 12)

            Button("诊断与性能 (⌥⌘P)") { openWindow(id: "performance-monitor"); NSApp.activate() }
                .padding(.horizontal, 12)

            Button("释放内存") { Task { try? await store.unloadModel() } }
                .disabled(!store.canModifyLoadedModel)
                .padding(.horizontal, 12)

            Divider()

            Button("设置…") { openSettings(); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("退出 Sideband") { NSApp.terminate(nil) }
                .padding(.horizontal, 12)
        }
        .padding(.vertical, 10)
        .frame(width: 276)
    }
}
