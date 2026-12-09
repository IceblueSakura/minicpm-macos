import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// First-run Onboarding sheet matching `docs/product/information-architecture.md` & `privacy-and-compliance.md`.
/// Never requests system permissions upfront; explains on-device guarantees and recommends models by UMA budget.
public struct WelcomeOnboardingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.minicpmMetrics) private var metrics

    private let store: DuplexSessionStore
    /// Demo-only previews (simulated iCloud restore, disk-tight warning); never shown to real users.
    private let isDemo: Bool
    private let onChooseModelDirectory: () -> Void
    private let onComplete: () -> Void

    @State private var step = 0
    @State private var restoredFromICloud = false
    @State private var selectedStarterID: String = ModelCatalog.omni45.id
    @State private var diskTightWarning = false

    public init(
        store: DuplexSessionStore,
        isDemo: Bool = false,
        onChooseModelDirectory: @escaping () -> Void,
        onComplete: @escaping () -> Void
    ) {
        self.store = store
        self.isDemo = isDemo
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onComplete = onComplete
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if step == 0 {
                promiseStep
            } else {
                modelStep
            }
            SidebandHairline()
            footer
        }
        .padding(24)
        .frame(idealWidth: metrics.dialogIdealWidth)
        .presentationSizing(.fitted)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
    }

    private var promiseStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                BrandMark().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("欢迎使用 Sideband")
                        .font(.title2.weight(.semibold))
                    Text("你的 Mac 桌面智能伴侣")
                        .font(.callout)
                        .foregroundStyle(theme.ink2)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                promiseRow(
                    icon: "lock.shield",
                    title: "内容只在这台 Mac 上处理",
                    detail: "语音、画面、屏幕内容和个人文件都在这台设备上处理，不会上传到外部服务器。"
                )
                promiseRow(
                    icon: "wifi.slash",
                    title: "断网也能照常使用",
                    detail: "模型就绪后，对话、实时语音和看屏都不依赖网络；开启离线模式可完全阻断联网。"
                )
                promiseRow(
                    icon: "slider.horizontal.3",
                    title: "一切去向由你掌控",
                    detail: "正在采集什么、参考了什么、是否同步到你的 iCloud，全部清晰可见，随时可撤。"
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sidebandCard(cornerRadius: 12)

            if isDemo {
                HStack(spacing: 10) {
                    Image(systemName: "icloud.and.arrow.down")
                        .foregroundStyle(theme.jade)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(restoredFromICloud ? "已选择从 iCloud 恢复记录" : "检测到你的 iCloud 同步记录")
                            .font(.callout.weight(.medium))
                        Text("存在你自己的 iCloud，开发者看不到；模型文件与自定义音色只留在这台 Mac 上。")
                            .font(.caption)
                            .foregroundStyle(theme.ink2)
                    }
                    Spacer(minLength: 8)
                    Button(restoredFromICloud ? "已选择恢复" : "恢复记录") {
                        restoredFromICloud.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(12)
                .sidebandCard(fill: theme.jadeSoft.opacity(0.65), borderColor: theme.jade.opacity(0.35))
            }

            Text("你在和 AI 模型对话，它可能出错，重要信息请核实。")
                .font(.caption)
                .foregroundStyle(theme.ink3)
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("选择模型")
                    .font(.title3.weight(.semibold))
                Text("已根据这台 Mac（\(store.hardwareProfile.compactDescription(includesUnifiedMemoryLabel: true))）评估可运行的模型。系统权限会在首次使用时再说明并请求。")
                    .font(.caption)
                    .foregroundStyle(theme.ink2)
            }

            VStack(spacing: 8) {
                ForEach(store.availableModels.prefix(4)) { model in
                    let fit = store.memoryFit(for: model)
                    let selected = selectedStarterID == model.id
                    Button {
                        selectedStarterID = model.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: model.family.symbolName)
                                .foregroundStyle(selected ? theme.jade : theme.ink2)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(model.displayName)
                                        .font(.callout.weight(.medium))
                                    Text(model.family.roleTitle)
                                        .font(.caption2)
                                        .foregroundStyle(theme.ink2)
                                }
                                Text(fit.summaryText)
                                    .font(.caption)
                                    .foregroundStyle(theme.ink2)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            MemoryFitBadge(fit: fit)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? theme.jade : theme.ink3)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .sidebandCard(
                            fill: selected ? theme.jadeSoft.opacity(0.6) : theme.raised,
                            borderColor: selected ? theme.jade.opacity(0.55) : theme.line
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if diskTightWarning {
                HStack(spacing: 8) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(theme.amber)
                    Text("磁盘可用空间不足（示例：还差 3.2 GB）。可改选更小规格，或先清理空间后导入。")
                        .font(.caption)
                        .foregroundStyle(theme.ink)
                    Spacer()
                }
                .padding(10)
                .sidebandCard(fill: theme.amberSoft, borderColor: theme.amber.opacity(0.4))
            }

            HStack(spacing: 10) {
                Button("导入模型文件夹…") {
                    onChooseModelDirectory()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if isDemo {
                    Button(diskTightWarning ? "隐藏空间不足提示" : "预览空间不足提示") {
                        diskTightWarning.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("隐私政策 · 使用条款")
                .font(.caption)
                .foregroundStyle(theme.ink3)
            Spacer()
            if step == 0 {
                Button("下一步：选择模型") { step = 1 }
                    .minicpmProminentPill()
                    .controlSize(.regular)
            } else {
                Button("上一步") { step = 0 }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                Button("先进入界面") {
                    onComplete()
                    dismiss()
                }
                .minicpmProminentPill()
                .controlSize(.regular)
            }
        }
    }

    private func promiseRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(theme.jade)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Invariant I8 full-window privacy lock overlay: masks content and hides underlying accessibility tree.
public struct AppLockOverlayView: View {
    @Environment(\.minicpmTheme) private var theme
    private let onUnlock: () -> Void

    public init(onUnlock: @escaping () -> Void) {
        self.onUnlock = onUnlock
    }

    public var body: some View {
        VStack(spacing: 16) {
            BrandMark().frame(width: 48, height: 48)
            Text("Sideband 已锁定")
                .font(.title2.weight(.semibold))
            Text("对话内容和附件已隐藏，隐私脱敏对照表也已清空。")
                .font(.callout)
                .foregroundStyle(theme.ink2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            HStack(spacing: 10) {
                Button {
                    onUnlock()
                } label: {
                    Label("使用触控 ID / Apple Watch 解锁", systemImage: "touchid")
                }
                .minicpmProminentPill()
                .controlSize(.large)

                Button("密码解锁") {
                    onUnlock()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.top, 4)

            Text("锁定期间已暂停正在进行的回复。")
                .font(.caption)
                .foregroundStyle(theme.ink3)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.usesThemePaper ? theme.surface : Color(nsColor: .windowBackgroundColor))
        .foregroundStyle(theme.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sideband 已锁定")
    }
}

/// Pre-permission plain-language explanation modal shown before invoking macOS TCC dialogs.
public struct PermissionPrePromptSheet: View {
    public enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
        case accessibility = "辅助功能"
        case screenRecording = "屏幕录制"
        case photos = "照片图库"
        case calendarReminders = "日历与提醒事项"

        public var id: String { rawValue }

        var icon: String {
            switch self {
            case .accessibility: "macwindow.on.rectangle"
            case .screenRecording: "rectangle.inset.filled.and.person.filled"
            case .photos: "photo.on.rectangle.angled"
            case .calendarReminders: "calendar"
            }
        }

        var explanation: String {
            switch self {
            case .accessibility:
                "开启后，它可以在你需要时读取当前窗口的文字，并自动跳过密码框。内容只在这台 Mac 上处理。"
            case .screenRecording:
                "开启后，它可以查看你指定的窗口或屏幕区域，采集中界面会持续亮起红点提示。"
            case .photos:
                "开启后，它可以帮你找图、分拣截屏或从连拍中选出最清晰的一张。照片不会离开这台 Mac，清理仅移入“最近删除”。"
            case .calendarReminders:
                "开启后，它可以帮你查看日程或起草待办，任何改动前都会先让你确认。"
            }
        }

        var settingsAnchor: String {
            switch self {
            case .accessibility: "Privacy_Accessibility"
            case .screenRecording: "Privacy_ScreenCapture"
            case .photos: "Privacy_Photos"
            case .calendarReminders: "Privacy_Calendars"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.minicpmMetrics) private var metrics
    @State private var kind: PermissionKind

    public init(kind: PermissionKind = .accessibility) {
        _kind = State(initialValue: kind)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: kind.icon)
                    .font(.title3)
                    .foregroundStyle(theme.jade)
                VStack(alignment: .leading, spacing: 2) {
                    Text("首次使用前说明 · \(kind.rawValue)")
                        .font(.headline)
                    Text("只在这台 Mac 上处理，暂不开启不影响其他功能")
                        .font(.caption)
                        .foregroundStyle(theme.ink2)
                }
                Spacer()
            }

            Picker("权限类型", selection: $kind) {
                ForEach(PermissionKind.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(kind.explanation)
                .font(.callout)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sidebandCard()

            HStack(spacing: 10) {
                Spacer()
                Button("暂不开启") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .keyboardShortcut(.cancelAction)
                Button("前往系统设置授权") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.settingsAnchor)") {
                        NSWorkspace.shared.open(url)
                    }
                    dismiss()
                }
                .minicpmProminentPill()
                .controlSize(.regular)
            }
        }
        .padding(20)
        .frame(idealWidth: metrics.dialogIdealWidth)
        .presentationSizing(.fitted)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
    }
}
