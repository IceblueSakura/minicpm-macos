import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct MacMenuBarView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let prefs: AppPreferences
    let workspace: MacWorkspaceController

    private var modelStatus: String {
        if store.isActivelyCapturing { return "实时通话中" }
        if store.isModelLoaded { return "已就绪" }
        return "未加载"
    }

    private func memorySize(_ bytes: UInt64) -> String {
        let mib = Double(bytes) / (1024 * 1024)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return mib >= 1024 ? "\((mib / 1024).formatted(format)) GiB" : "\(mib.formatted(format)) MiB"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
                .padding(.horizontal, 8)
                .padding(.vertical, 6)

            Divider().padding(.vertical, 4)

            row(
                LocalizedStringKey(companion.isVisible ? "隐藏伴侣浮条" : "显示伴侣浮条"),
                systemImage: "capsule",
                shortcut: "⇧⌘L"
            ) {
                companion.configure(
                    store: store,
                    prefs: prefs,
                    workspace: workspace,
                    openMainWindow: {
                        openWindow(id: "main")
                        NSApp.activate()
                    }
                )
                companion.toggle()
            }

            row("打开主对话窗", systemImage: "macwindow") {
                openWindow(id: "main")
                NSApp.activate()
            }

            row("新建对话", systemImage: "square.and.pencil", shortcut: "⌘N") {
                try? store.createNewConversation(isTemporary: prefs.defaultTemporary && !store.isLiveNonEnded)
                openWindow(id: "main")
                NSApp.activate()
            }
            .disabled(store.isGeneratingTurn)

            row("新建临时对话", systemImage: "eye.slash") {
                try? store.createNewConversation(isTemporary: true)
                openWindow(id: "main")
                NSApp.activate()
            }
            .disabled(store.isGeneratingTurn || store.isLiveNonEnded)

            row("隐私脱敏", systemImage: "checkmark.shield") {
                openWindow(id: "local-redaction")
                NSApp.activate()
            }

            let load = InstrumentText.loadSummary(in: store)
            row("诊断与性能", shortcut: "⌥⌘P", action: {
                openWindow(id: "performance-monitor")
                NSApp.activate()
            }) {
                LoadGaugeSymbol(fraction: load.fraction, severity: load.severity)
            }

            row("释放内存", systemImage: "memorychip") {
                Task { try? await store.unloadModel() }
            }
            .disabled(!store.canModifyLoadedModel)

            Divider().padding(.vertical, 4)

            row("设置…", systemImage: "gearshape") {
                openSettings()
                NSApp.activate()
            }

            row("退出 Sideband", systemImage: "power") {
                NSApp.terminate(nil)
            }
        }
        .padding(6)
        .fixedSize()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                BrandMark().frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sideband").font(.headline)
                    if store.showsTechInfo {
                        Text(store.selectedModel.displayName).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                HStack(spacing: 4) {
                    if store.isActivelyCapturing {
                        StatusDot(theme.cinnabar)
                    }
                    Text(modelStatus).font(.caption).foregroundStyle(.secondary)
                }
            }

            let footprint = store.footprint
            // Memory readings are technical small print; the plain header stays a quiet readiness line.
            if store.showsTechInfo, footprint.appBytes != nil || footprint.helperBytes != nil {
                HStack(spacing: 8) {
                    if let bytes = footprint.appBytes {
                        Text("App \(memorySize(bytes))")
                    }
                    if let bytes = footprint.helperBytes {
                        Text("Helper \(memorySize(bytes))")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private func row(
        _ title: LocalizedStringKey,
        systemImage: String,
        shortcut: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        row(title, shortcut: shortcut, action: action) {
            Image(systemName: systemImage)
        }
    }

    private func row<Icon: View>(
        _ title: LocalizedStringKey,
        shortcut: String? = nil,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                MenuRowLabel(title: title, icon: icon())
                Spacer(minLength: 16)
                if let shortcut {
                    Text(verbatim: shortcut).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(MenuRowButtonStyle())
    }
}

/// Aligns row titles on one leading edge regardless of icon widths, like native menus.
private struct MenuRowLabel<Icon: View>: View {
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 18
    let title: LocalizedStringKey
    let icon: Icon

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: iconColumn)
            Text(title)
        }
    }
}

private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuRowBody(configuration: configuration)
    }
}

private struct MenuRowBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .foregroundStyle(isEnabled ? HierarchicalShapeStyle.primary : .tertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.fill.tertiary)
                    .opacity(isEnabled && (isHovered || configuration.isPressed) ? 1 : 0)
            }
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}
