import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct MacMenuBarView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let prefs: AppPreferences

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
                Text(store.selectedModel.displayName).font(.headline)
                Spacer(minLength: 4)
                Text(modelStatus).font(.caption).foregroundStyle(.secondary)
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

            Divider()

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
            .padding(.horizontal, 12)
            Button("打开主对话窗") { openWindow(id: "main"); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("性能监测器 (⌥⌘P)") { openWindow(id: "performance-monitor"); NSApp.activate() }
                .padding(.horizontal, 12)
            Button("释放模型内存") { Task { try? await store.unloadModel() } }
                .disabled(!store.canModifyLoadedModel)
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
