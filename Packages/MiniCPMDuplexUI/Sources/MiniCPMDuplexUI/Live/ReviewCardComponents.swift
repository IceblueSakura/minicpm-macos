import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import Observation
import SwiftUI

/// Drives interactive team-review showcase cards & all 11 banner states in `-sim` without polluting production logic.
@MainActor
@Observable
public final class ReviewShowcaseState {
    public enum BannerDemo: Int, CaseIterable, Identifiable, Sendable {
        case none = 0
        case permissionDenied = 1
        case offlineBlocked = 2
        case engineUnresponsive = 3
        case modelDownloading = 4
        case swapFailed = 5
        case crashedLoading = 6
        case preparing = 7
        case switchingModel = 8
        case otherLiveOccupied = 9
        case unexpectedLiveEnded = 10
        case crashReportOptIn = 11

        public var id: Int { rawValue }

        public var title: String {
            switch self {
            case .none: "关闭横幅演示"
            case .permissionDenied: "#1 系统权限未开启"
            case .offlineBlocked: "#2 离线模式拦截联网"
            case .engineUnresponsive: "#3 模型无响应"
            case .modelDownloading: "#4 模型下载与校验中"
            case .swapFailed: "#5 内存不足换模型失败"
            case .crashedLoading: "#6 上次载入异常退出"
            case .preparing: "#7 正在准备模型"
            case .switchingModel: "#8 正在切换模型"
            case .otherLiveOccupied: "#9 其他对话正在实时通话"
            case .unexpectedLiveEnded: "#10 上次实时通话意外结束"
            case .crashReportOptIn: "#11 崩溃报告发送确认"
            }
        }
    }

    public var showsDifferentiatedCards: Bool
    public var activeBannerDemo: BannerDemo = .none
    public var showsLiveViewfinderPreview: Bool = false
    public var simulatesSensitiveMask: Bool = false
    public var showsLiveHandoffSuggestion: Bool = false
    public var rememberedPreference: String? = "日常讨论优先给结论，使用简体中文"
    public var rememberedPreferenceForgotten: Bool = false
    public var webSearchState: WebSearchState = .pending
    public var selectedProposalKind: ProposalKind = .photosTriage
    public var proposalAppliedUndoable: Bool = false
    public var quotedText: String? = nil

    public enum WebSearchState: Equatable {
        case pending, allowed, fallbackLocal, offlineBlocked
    }

    public enum ProposalKind: String, CaseIterable, Identifiable {
        case photosTriage = "相册整理"
        case folderArchive = "文件夹归档"
        case calendarDraft = "日程与邮件草稿"
        public var id: String { rawValue }
    }

    /// Review/demo build (`-sim`): demo-only affordances are reachable only when this is true.
    public let isDemo: Bool

    public init(enabled: Bool = false) {
        self.isDemo = enabled
        self.showsDifferentiatedCards = enabled
    }
}

/// Carrier 1 (Borderless Hairline Stream): collapsible ActionTrace steps without card-in-card borders.
public struct ActionTraceGroupView: View {
    @Environment(\.minicpmTheme) private var theme
    let summary: String
    let steps: [(icon: String, label: String, detail: String)]
    @State private var expanded = false

    public init(summary: String, steps: [(icon: String, label: String, detail: String)]) {
        self.summary = summary
        self.steps = steps
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.ink3)
                        .frame(width: 10)
                    Image(systemName: "checklist")
                        .font(.caption)
                        .foregroundStyle(theme.jade)
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(theme.ink2)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: step.icon)
                                .font(.caption2)
                                .foregroundStyle(theme.ink3)
                                .frame(width: 14)
                            Text(step.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(theme.ink)
                            Text(step.detail)
                                .font(.caption)
                                .foregroundStyle(theme.ink2)
                        }
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(theme.line2)
                        .frame(width: 2)
                        .padding(.leading, 4)
                }
            }
        }
    }
}

/// Carrier 2 (Soft Tinted Capsule Strip): inline Global User Preference notice with Edit & timeless Undo.
public struct PreferenceInlineStrip: View {
    @Environment(\.minicpmTheme) private var theme
    @Binding var preferenceText: String?
    @Binding var isForgotten: Bool
    @State private var isEditing = false
    @State private var draft = ""

    public init(preferenceText: Binding<String?>, isForgotten: Binding<Bool>) {
        _preferenceText = preferenceText
        _isForgotten = isForgotten
    }

    public var body: some View {
        if isForgotten {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(theme.ink3)
                Text("已删除，不再记住")
                    .font(.caption)
                    .foregroundStyle(theme.ink3)
                Spacer()
                Button("恢复示例") {
                    preferenceText = "日常讨论优先给结论，使用简体中文"
                    isForgotten = false
                }
                .minicpmTextAction(theme.jade)
                .font(.caption2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.sunken, in: .capsule)
        } else if let text = preferenceText {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .font(.caption2)
                        .foregroundStyle(theme.jade)
                    if isEditing {
                        TextField("编辑个人偏好…", text: $draft)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .onSubmit(commitEdit)
                    } else {
                        Text("已记住：\(text)")
                            .font(.caption)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if isEditing {
                        Button("保存", action: commitEdit)
                            .minicpmTextAction(theme.jade)
                            .font(.caption)
                        Button("取消") { isEditing = false }
                            .minicpmTextAction(theme.ink2)
                            .font(.caption)
                    } else {
                        Button("编辑") {
                            draft = text
                            isEditing = true
                        }
                        .minicpmTextAction(theme.jade)
                        .font(.caption)
                        Button("撤销") {
                            preferenceText = nil
                            isForgotten = true
                        }
                        .minicpmTextAction(theme.ink2)
                        .font(.caption)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(theme.jadeSoft, in: .capsule)
            }
        }
    }

    private func commitEdit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { preferenceText = trimmed }
        isEditing = false
    }
}

/// Carrier 2 (Soft Tinted Capsule Strip): OCR low-confidence amber verification callout for scanned documents/reports.
public struct OCRConfidenceCallout: View {
    @Environment(\.minicpmTheme) private var theme

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.viewfinder")
                    .font(.caption)
                    .foregroundStyle(theme.jade)
                Text("MiniCPM-OCR · 已提取体检单与表格")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.ink)
                Spacer()
                Text("2 处需核对")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(theme.amber)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(theme.amberSoft, in: .capsule)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    Text("项目").foregroundStyle(theme.ink2)
                    Text("识别结果").foregroundStyle(theme.ink2)
                    Text("参考范围").foregroundStyle(theme.ink2)
                }
                .font(.caption2.weight(.medium))
                SidebandHairline().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text("空腹血糖")
                    amberHighlight("6.4 mmol/L", hint: "原图反光，建议对照原图确认小数点")
                    Text("3.9–6.1").foregroundStyle(theme.ink2)
                }
                GridRow {
                    Text("总胆固醇")
                    Text("5.3 mmol/L")
                    Text("< 5.2").foregroundStyle(theme.ink2)
                }
                GridRow {
                    Text("检验日期印章")
                    amberHighlight("2026-11-28", hint: "印章压字，建议核对日期")
                    Text("手写/印章区").foregroundStyle(theme.ink2)
                }
            }
            .font(.caption.monospacedDigit())

            Text("标黄的 2 处把握较低，建议对照原图核对。仅帮助理解，不能替代医生。")
                .font(.caption2)
                .foregroundStyle(theme.ink3)
        }
        .padding(12)
        .sidebandCard()
    }

    private func amberHighlight(_ value: String, hint: String) -> some View {
        Text(value)
            .fontWeight(.semibold)
            .foregroundStyle(theme.amber)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(theme.amberSoft, in: .rect(cornerRadius: 4, style: .continuous))
            .help(hint)
    }
}

/// Carrier 2 (Soft Tinted Capsule Strip): Non-blocking turn-boundary specialist handoff bar above LiveControlsBar.
public struct LiveHandoffSuggestionBar: View {
    @Environment(\.minicpmTheme) private var theme
    let targetModelName: String
    let reason: String
    let onHandoff: () -> Void
    let onDismiss: () -> Void

    public init(targetModelName: String, reason: String, onHandoff: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.targetModelName = targetModelName
        self.reason = reason
        self.onHandoff = onHandoff
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption)
                .foregroundStyle(theme.jade)
            Text("这段内容适合\(reason)，要结束当前通话并转交吗？")
                .font(.caption)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .help("将交给 \(targetModelName) 处理")
            Spacer(minLength: 6)
            Button("继续聊", action: onDismiss)
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button("转交处理", action: onHandoff)
                .minicpmProminentPill()
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .sidebandCard(cornerRadius: 12, fill: theme.raised, borderColor: theme.jade.opacity(0.35))
    }
}

/// Carrier 3 (Single-Border Confirmation Card): High-risk personal action proposal + native Batch Review Sheet.
public struct PersonalActionProposalCard: View {
    @Environment(\.minicpmTheme) private var theme
    @Binding var selectedKind: ReviewShowcaseState.ProposalKind
    @Binding var appliedUndoable: Bool
    @State private var showsBatchSheet = false
    @State private var statusMessage: String?

    public init(selectedKind: Binding<ReviewShowcaseState.ProposalKind>, appliedUndoable: Binding<Bool>) {
        _selectedKind = selectedKind
        _appliedUndoable = appliedUndoable
    }

    private var summaryTitle: String {
        switch selectedKind {
        case .photosTriage: "建议将 18 张票据截图归入「票据」相簿，并将 3 张重复/闭眼连拍移入“最近删除”"
        case .folderArchive: "建议重命名并归档「下载」中的 12 个文件，不覆盖同名文件，执行后可撤回"
        case .calendarDraft: "已起草「周四项目复盘」日程与会后邮件草稿，确认后在对应应用中打开，绝不自动发送"
        }
    }

    private var previewItems: [(badge: String, text: String)] {
        switch selectedKind {
        case .photosTriage:
            [("归入票据", "IMG_4821.PNG · 电子发票 ¥1,280.00"),
             ("连拍择优", "保留 IMG_4903（清晰），将 2 张闭眼移入最近删除"),
             ("过期截屏", "IMG_4790.PNG · 快递取件码（已过期 14 天）")]
        case .folderArchive:
            [("归档", "invoice_03.pdf → 财务票据/2026-12-差旅发票.pdf"),
             ("归档", "report_v2_final.pdf → 工作文档/2026-12-体检对照.pdf"),
             ("清理", "installer_old.dmg → 移入系统废纸篓")]
        case .calendarDraft:
            [("日历", "本周四 14:30–15:15 · Sideband UI 评审"),
             ("邮件草稿", "收件人：团队列表 · 仅在邮件应用打开草稿，不自动发信")]
        }
    }

    private var primaryActionTitle: String {
        switch selectedKind {
        case .photosTriage, .folderArchive: "确认整理"
        case .calendarDraft: "打开草稿与确认"
        }
    }

    private var itemCount: Int {
        switch selectedKind {
        case .photosTriage: 21
        case .folderArchive: 12
        case .calendarDraft: 2
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(theme.amber)
                Text("待你确认 · 整理建议")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.amber)
                Spacer()
                Picker("提案示例", selection: $selectedKind) {
                    ForEach(ReviewShowcaseState.ProposalKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .fixedSize()
            }

            Text(summaryTitle)
                .font(.callout.weight(.medium))
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(previewItems.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        Text(row.badge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.jade)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.jadeSoft, in: .capsule)
                        Text(row.text)
                            .font(.caption)
                            .foregroundStyle(theme.ink2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            if let message = statusMessage {
                HStack(spacing: 8) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(theme.jade)
                    Spacer()
                    if appliedUndoable {
                        Button("撤回上一步") {
                            appliedUndoable = false
                            statusMessage = "已撤回这次整理。"
                        }
                        .minicpmTextAction(theme.ink2)
                        .font(.caption)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("查看全部 \(itemCount) 项与微调") {
                    showsBatchSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("取消") {
                    appliedUndoable = false
                    statusMessage = "已取消，未做任何改动。"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(primaryActionTitle) {
                    appliedUndoable = true
                    statusMessage = selectedKind == .calendarDraft
                        ? "已在邮件中打开草稿，不会自动发送。"
                        : "已整理完成，清理项仅移入废纸篓或最近删除，可随时撤回。"
                }
                .minicpmProminentPill()
                .controlSize(.small)
            }
        }
        .padding(12)
        .sidebandCard(borderColor: theme.amber.opacity(0.45))
        .sheet(isPresented: $showsBatchSheet) {
            BatchProposalReviewSheet(kind: selectedKind) { count in
                appliedUndoable = true
                statusMessage = "已按你的勾选整理 \(count) 项，可随时撤回。"
            }
        }
    }
}

/// Native sheet for item-by-item batch review & micro-adjustment (`查看全部 N 项与微调`).
public struct BatchProposalReviewSheet: View {
    private struct Item: Identifiable {
        let id = UUID()
        var included: Bool
        let category: String
        let beforeText: String
        let afterText: String
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.minicpmMetrics) private var metrics
    let kind: ReviewShowcaseState.ProposalKind
    let onApply: (Int) -> Void

    @State private var items: [Item]

    public init(kind: ReviewShowcaseState.ProposalKind, onApply: @escaping (Int) -> Void) {
        self.kind = kind
        self.onApply = onApply
        switch kind {
        case .photosTriage:
            _items = State(initialValue: [
                Item(included: true, category: "归入「票据」", beforeText: "IMG_4821.PNG · 差旅电子发票", afterText: "相簿：票据"),
                Item(included: true, category: "归入「票据」", beforeText: "IMG_4835.PNG · 体检收费单", afterText: "相簿：票据"),
                Item(included: true, category: "连拍择优", beforeText: "IMG_4901/4902（闭眼/虚焦）", afterText: "保留 IMG_4903，其余移入最近删除"),
                Item(included: true, category: "截屏大扫除", beforeText: "IMG_4790.PNG · 过期取件码", afterText: "移入系统“最近删除”"),
                Item(included: false, category: "截屏大扫除", beforeText: "IMG_4812.PNG · Wi-Fi 密码便签", afterText: "默认不勾选，供你复核")
            ])
        case .folderArchive:
            _items = State(initialValue: [
                Item(included: true, category: "重命名归档", beforeText: "下载/invoice_03.pdf", afterText: "财务票据/2026-12-差旅发票.pdf"),
                Item(included: true, category: "重命名归档", beforeText: "下载/report_v2_final.pdf", afterText: "工作文档/2026-12-体检对照.pdf"),
                Item(included: true, category: "重命名归档", beforeText: "下载/scan_0091.pdf", afterText: "合同扫描/2026-11-租房协议.pdf"),
                Item(included: true, category: "移入废纸篓", beforeText: "下载/installer_old.dmg", afterText: "系统废纸篓（可恢复）")
            ])
        case .calendarDraft:
            _items = State(initialValue: [
                Item(included: true, category: "新建日程", beforeText: "周四 14:30–15:15", afterText: "Sideband UI 评审（工作历）"),
                Item(included: true, category: "邮件草稿", beforeText: "收件人：团队列表", afterText: "在邮件 App 打开草稿（绝不自动发信）")
            ])
        }
    }

    private var selectedCount: Int { items.filter(\.included).count }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(kind.rawValue) · 逐项核对与微调")
                        .font(.headline)
                    Text("所有清理仅移入系统废纸篓或照片“最近删除”，绝不静默硬删或自动发信。")
                        .font(.caption)
                        .foregroundStyle(theme.ink2)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }

            List {
                ForEach($items) { $item in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $item.included)
                            .labelsHidden()
                        Text(item.category)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.jade)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(theme.jadeSoft, in: .capsule)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.beforeText).font(.callout)
                            Text("→ \(item.afterText)").font(.caption).foregroundStyle(theme.ink2)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .frame(minHeight: 240)
            .clipShape(.rect(cornerRadius: 8, style: .continuous))

            HStack {
                Text("已勾选 \(selectedCount) / \(items.count) 项")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.ink2)
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                Button("执行已选 \(selectedCount) 项") {
                    onApply(selectedCount)
                    dismiss()
                }
                .minicpmProminentPill()
                .controlSize(.regular)
                .disabled(selectedCount == 0)
            }
        }
        .padding(20)
        .frame(idealWidth: metrics.dialogIdealWidth)
        .presentationSizing(.fitted)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
    }
}

/// Carrier 3 (Single-Border Confirmation Card): Per-request confirmed Web Search respecting I3 offline mode.
public struct WebSearchConfirmationCard: View {
    @Environment(\.minicpmTheme) private var theme
    let query: String
    let isOffline: Bool
    @Binding var state: ReviewShowcaseState.WebSearchState

    public init(query: String, isOffline: Bool, state: Binding<ReviewShowcaseState.WebSearchState>) {
        self.query = query
        self.isOffline = isOffline
        _state = state
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: isOffline ? "wifi.slash" : "globe")
                    .foregroundStyle(isOffline ? theme.cinnabar : theme.amber)
                Text(isOffline ? "离线模式已暂停联网搜索" : "待你确认 · 联网搜索")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOffline ? theme.cinnabar : theme.amber)
                Spacer()
                if state != .pending {
                    Button("重置") { state = .pending }
                        .minicpmTextAction(theme.ink3)
                        .font(.caption2)
                }
            }

            if isOffline {
                Text("当前处于离线模式，已取消联网搜索，将直接根据已有知识回答。")
                    .font(.caption)
                    .foregroundStyle(theme.ink)
            } else {
                switch state {
                case .pending:
                    Text("这个问题需要联网查询最新信息，只会发送搜索词“\(query)”，不会附带对话内容和其他文件。")
                        .font(.callout)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Spacer()
                        Button("不联网，直接回答") { state = .fallbackLocal }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("允许这次搜索") { state = .allowed }
                            .minicpmProminentPill()
                            .controlSize(.small)
                    }
                case .allowed:
                    Label("已按你的确认搜索“\(query)”，本次查询已记入最近 7 天联网记录。", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(theme.jade)
                case .fallbackLocal:
                    Label("未联网，直接根据已有知识继续回答。", systemImage: "shield")
                        .font(.caption)
                        .foregroundStyle(theme.ink2)
                case .offlineBlocked:
                    Label("当前处于离线模式，已取消联网搜索，直接根据已有知识回答。", systemImage: "wifi.slash")
                        .font(.caption)
                        .foregroundStyle(theme.cinnabar)
                }
            }
        }
        .padding(12)
        .sidebandCard(borderColor: (isOffline ? theme.cinnabar : theme.amber).opacity(0.45))
    }
}
