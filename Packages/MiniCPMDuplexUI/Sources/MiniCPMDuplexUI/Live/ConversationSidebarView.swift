import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

public struct ConversationSidebarView: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable private var store: DuplexSessionStore
    private let onOpenPerformanceMonitor: (() -> Void)?
    private let onOpenSettings: (() -> Void)?
    private let onNewConversation: ((Bool) -> Void)?
    private let onDeleteConversation: (UUID) -> Void
    private let mediaBridge: WorkspaceMediaBridge
    @State private var pinnedIDs: Set<UUID> = []
    @State private var renameTarget: ConversationSummary?
    @State private var showsRename = false
    @State private var proposedTitle = ""
    @State private var revealError: String?

    public init(
        store: DuplexSessionStore,
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onNewConversation: ((Bool) -> Void)? = nil,
        onDeleteConversation: @escaping (UUID) -> Void,
        mediaBridge: WorkspaceMediaBridge = .init()
    ) {
        self.store = store
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.onOpenSettings = onOpenSettings
        self.onNewConversation = onNewConversation
        self.onDeleteConversation = onDeleteConversation
        self.mediaBridge = mediaBridge
    }

    public var body: some View {
        VStack(spacing: 0) {
            sidebarHeader
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)

            if store.pendingDeletionConversation != nil {
                undoBanner
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            conversationList
            Divider()
            memoryStatusFooter
        }
        .alert("重命名对话", isPresented: $showsRename, presenting: renameTarget) { summary in
            TextField("对话名称", text: $proposedTitle)
            Button("取消", role: .cancel) {}
            Button("重命名") { store.renameConversation(summary.id, title: proposedTitle) }
                .disabled(proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("无法显示工作区", isPresented: Binding(get: { revealError != nil }, set: { if !$0 { revealError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(revealError ?? "") }
    }

    private var sidebarHeader: some View {
        VStack(spacing: 8) {
            if let onNewConversation {
                HStack(spacing: 6) {
                    Button {
                        onNewConversation(false)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.pencil")
                            Text("新建对话")
                            Spacer()
                            Text("⌘N")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(theme.jadeSoft.opacity(0.65), in: .rect(cornerRadius: 8))
                        .foregroundStyle(theme.jade)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isGeneratingTurn)
                    .help("新建对话 (⌘N)")

                    Button {
                        onNewConversation(true)
                    } label: {
                        Image(systemName: "eye.slash")
                            .font(.callout)
                            .frame(width: 28, height: 28)
                            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isGeneratingTurn || store.isLiveNonEnded)
                    .help("新建临时对话")
                    .accessibilityLabel("新建临时对话")
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索对话", text: $store.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !store.searchQuery.isEmpty {
                    Button {
                        store.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
        }
    }

    @ViewBuilder
    private var undoBanner: some View {
        HStack {
            Text("已删除对话")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("撤销") {
                store.undoConversationDeletion()
            }
            .minicpmTextAction(theme.jade)
            .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 8))
    }

    private var conversationList: some View {
        let selectionBinding = Binding<UUID?>(
            get: { store.activeConversationID },
            set: { next in
                guard let next, next != store.activeConversationID else { return }
                try? store.selectConversation(next)
            }
        )
        return List(selection: selectionBinding) {
            ForEach(store.groupedFilteredConversations(), id: \.group) { section in
                Section(section.group.rawValue) {
                    ForEach(section.items) { summary in
                        conversationRow(summary)
                            .tag(summary.id)
                            .contextMenu {
                                Button(pinnedIDs.contains(summary.id) ? "取消置顶" : "置顶对话") {
                                    if pinnedIDs.contains(summary.id) { pinnedIDs.remove(summary.id) }
                                    else { pinnedIDs.insert(summary.id) }
                                }
                                Button("重命名对话") {
                                    renameTarget = summary
                                    proposedTitle = summary.title
                                    showsRename = true
                                }
                                Button("在访达中显示工作区") {
                                    do { try mediaBridge.revealWorkspace?(summary.id) }
                                    catch { revealError = error.localizedDescription }
                                }
                                .disabled(!canReveal(summary))
                                Divider()
                                Button("删除对话", role: .destructive) {
                                    onDeleteConversation(summary.id)
                                }
                                .disabled(store.isLiveNonEnded)
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func conversationRow(_ summary: ConversationSummary) -> some View {
        let isLive = summary.id == store.liveConversationID
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if isLive {
                    Circle()
                        .fill(store.isActivelyCapturing ? theme.cinnabar : theme.jade)
                        .frame(width: 6, height: 6)
                }
                if pinnedIDs.contains(summary.id) {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(theme.jade)
                }
                Text(summary.title)
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if summary.lastRecording != nil {
                    Image(systemName: "waveform")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Text(rowSubtitle(summary, isLive: isLive))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    private func rowSubtitle(_ summary: ConversationSummary, isLive: Bool) -> String {
        if isLive { return "实时通话进行中" }
        let media = [
            summary.callCount > 0 ? "\(summary.callCount) 段通话" : nil,
            summary.imageCount > 0 ? "\(summary.imageCount) 张图" : nil,
            summary.documentCount > 0 ? "\(summary.documentCount) 份文档" : nil,
        ].compactMap { $0 }
        if !media.isEmpty { return media.joined(separator: " · ") }
        if summary.messageCount == 0 { return "新对话" }
        return "\(summary.messageCount) 条记录"
    }

    private func canReveal(_ summary: ConversationSummary) -> Bool {
        guard mediaBridge.revealWorkspace != nil, !(store.isTemporary && store.activeConversationID == summary.id) else { return false }
        return mediaBridge.hasWorkspace?(summary.id) == true
    }

    private var memoryStatusFooter: some View {
        let fit = store.memoryFit(for: store.selectedModel)
        let resident = store.isModelLoaded
        let helperBytes = InstrumentText.residentHelperBytes(for: store.selectedModel, in: store)
        let memoryLabel = InstrumentText.modelMemoryLabel(for: store.selectedModel, fit: fit, in: store)
        let reading: String
        let fill: (fraction: Double, color: Color)?
        if case .loading(_, let progress) = store.bundleState {
            if let progress, progress.isFinite {
                let fraction = min(1, max(0, progress))
                reading = "载入中… \(fraction.formatted(.percent.precision(.fractionLength(0))))"
                fill = (fraction, theme.chartSlate)
            } else {
                reading = "载入中…"
                fill = nil
            }
        } else {
            reading = resident ? memoryLabel : "未载入 · \(memoryLabel)"
            if let helperBytes, fit.safeBudgetBytes > 0 {
                let ratio = Double(helperBytes) / Double(fit.safeBudgetBytes)
                fill = (min(1, ratio), ratio > 1 ? theme.cinnabar : ratio >= 0.85 ? theme.amber : theme.jade)
            } else { fill = nil }
        }
        let help = memoryStatusHelp(reading: reading, fit: fit, helperBytes: helperBytes)

        return HStack(spacing: 4) {
            Button {
                onOpenPerformanceMonitor?()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: resident ? "checkmark.circle.fill" : "circle")
                            .font(.caption)
                            .foregroundStyle(resident ? theme.jade : .secondary)
                        Text(store.selectedModel.shortName)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    Text(reading).font(.caption2.monospacedDigit()).foregroundStyle(theme.ink2)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.line.opacity(0.55))
                            if let fill, fill.fraction > 0 {
                                Capsule().fill(fill.color).frame(width: proxy.size.width * fill.fraction)
                            }
                        }
                    }
                    .frame(height: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onOpenPerformanceMonitor == nil)
            .help(help)

            if let onOpenSettings {
                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("设置 (⌘,)")
                .accessibilityLabel("打开设置")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func memoryStatusHelp(reading: String, fit: MemoryFitAssessment, helperBytes: UInt64?) -> String {
        let memory = fit.breakdown
        let state = store.isModelLoaded ? "已载入 · \(reading)" : reading
        var lines = [state, "内存预估：权重 \(InstrumentText.memory(memory.weightsBytes))"]
        if memory.multimodalEncodersBytes > 0 {
            lines.append("多模态组件（含视觉） \(InstrumentText.memory(memory.multimodalEncodersBytes))")
        }
        lines.append("KV Cache \(InstrumentText.memory(memory.kvCacheBytes))")
        if let helperBytes {
            lines.append("Helper \(store.runtime is SimulationRuntime ? "模拟" : "实测") \(InstrumentText.memory(helperBytes))")
        }
        if let appBytes = store.footprint.appBytes { lines.append("App 实测 \(InstrumentText.memory(appBytes))") }
        if onOpenPerformanceMonitor != nil { lines.append("打开诊断与性能窗（⌥⌘P）") }
        return lines.joined(separator: "\n")
    }
}
