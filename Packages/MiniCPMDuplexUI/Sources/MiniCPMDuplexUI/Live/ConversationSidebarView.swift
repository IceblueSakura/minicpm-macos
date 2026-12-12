import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

public struct ConversationSidebarView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Bindable private var store: DuplexSessionStore
    @Binding private var pinnedIDs: Set<UUID>
    private let onOpenPerformanceMonitor: (() -> Void)?
    private let onOpenModelLibrary: (() -> Void)?
    private let onOpenSettings: (() -> Void)?
    private let onNewConversation: ((Bool) -> Void)?
    private let onToggleTemporary: (() -> Void)?
    private let onDeleteConversation: (UUID) -> Void
    private let mediaBridge: WorkspaceMediaBridge
    /// Distinguishes 尚未安装模型 from 模型未载入, matching the empty state.
    private let installedModels: ModelSwitcherDirectoryAccess?
    @Environment(\.modelDownloads) private var downloads
    @State private var renameTarget: ConversationSummary?
    @State private var showsRename = false
    @State private var proposedTitle = ""
    @State private var revealError: String?
    @State private var showsClearAmbientConfirm = false
    @State private var ambientActionError: String?
    @State private var showsResourcePopover = false
    @Environment(\.generationSwitchGuard) private var switchGuard

    public init(
        store: DuplexSessionStore,
        pinnedIDs: Binding<Set<UUID>> = .constant([]),
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        onOpenModelLibrary: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onNewConversation: ((Bool) -> Void)? = nil,
        onToggleTemporary: (() -> Void)? = nil,
        onDeleteConversation: @escaping (UUID) -> Void,
        mediaBridge: WorkspaceMediaBridge = .init(),
        installedModels: ModelSwitcherDirectoryAccess? = nil
    ) {
        self.store = store
        self._pinnedIDs = pinnedIDs
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.onOpenModelLibrary = onOpenModelLibrary
        self.onOpenSettings = onOpenSettings
        self.onNewConversation = onNewConversation
        self.onToggleTemporary = onToggleTemporary
        self.onDeleteConversation = onDeleteConversation
        self.mediaBridge = mediaBridge
        self.installedModels = installedModels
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

            pinnedAmbientStreamEntry
                .padding(.horizontal, 12)
                .padding(.bottom, 6)

            conversationList
            Divider()
            memoryStatusFooter
        }
        .alert(L("重命名对话"), isPresented: $showsRename, presenting: renameTarget) { summary in
            TextField(L("对话名称"), text: $proposedTitle)
            Button(L("取消"), role: .cancel) {}
            Button(L("重命名")) { store.renameConversation(summary.id, title: proposedTitle) }
                .disabled(proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(L("无法显示工作区"), isPresented: Binding(get: { revealError != nil }, set: { if !$0 { revealError = nil } })) {
            Button(L("好"), role: .cancel) {}
        } message: { Text(revealError ?? "") }
        .alert(L("清空「今日」？"), isPresented: $showsClearAmbientConfirm) {
            Button(L("取消"), role: .cancel) {}
            Button(L("清空"), role: .destructive) {
                do { try store.clearAmbientStream() }
                catch { ambientActionError = error.localizedDescription }
            }
        } message: {
            Text(L("将清空「今日」内的对话记录与归档媒体，保留此常驻入口且不可撤销。"))
        }
        .alert(L("无法清空「今日」"), isPresented: Binding(get: { ambientActionError != nil }, set: { if !$0 { ambientActionError = nil } })) {
            Button(L("好"), role: .cancel) {}
        } message: { Text(ambientActionError ?? "") }
    }

    private var sidebarHeader: some View {
        VStack(spacing: 8) {
            if let onNewConversation {
                HStack(spacing: 6) {
                    Button {
                        navigate { onNewConversation(false) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.pencil")
                            Text(L("新建对话"))
                            Spacer()
                            Text("⌘N")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
                        .foregroundStyle(theme.ink)
                    }
                    .buttonStyle(.plain)
                    .help(L("新建对话 (⌘N)"))

                    Button {
                        navigate {
                            if let onToggleTemporary {
                                onToggleTemporary()
                            } else {
                                try? store.toggleTemporaryConversation()
                            }
                        }
                    } label: {
                        Image(systemName: store.isTemporary ? "eye.slash.fill" : "eye.slash")
                            .font(.callout)
                            .frame(width: 28, height: 28)
                            .background(store.isTemporary ? theme.amberSoft : Color.primary.opacity(0.06),
                                        in: .rect(cornerRadius: 8, style: .continuous))
                            .overlay {
                                if store.isTemporary {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(theme.amber.opacity(0.6), lineWidth: 0.75)
                                }
                            }
                            .foregroundStyle(store.isTemporary ? theme.amber : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isLiveNonEnded)
                    .help(store.isTemporary ? LS("退出临时对话") : LS("新建临时对话（不保存记录，也不用个人偏好）"))
                    .accessibilityLabel(store.isTemporary ? LS("退出临时对话") : LS("新建临时对话"))
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L("搜索对话"), text: $store.searchQuery)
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
                    .accessibilityLabel(L("清除搜索"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 8, style: .continuous))
        }
    }

    @ViewBuilder
    private var undoBanner: some View {
        HStack {
            Text(L("已删除对话（7 秒可撤销）"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(L("撤销")) {
                store.undoConversationDeletion()
            }
            .minicpmTextAction(theme.jade)
            .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 8, style: .continuous))
    }

    private var isAmbientStreamEmpty: Bool {
        if store.isViewingAmbientStream {
            return store.timeline.isEmpty &&
                store.recordings.isEmpty &&
                store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                store.draftAttachments.isEmpty
        }
        let ambient = store.ambientStream
        return ambient.messageCount == 0 && ambient.callCount == 0 && ambient.lastRecording == nil
    }

    private var activeAmbientReminderCount: Int {
        guard !store.isTemporary else { return 0 }
        return AmbientReminderFilter.activeLinkedReminders(
            from: store.reminders.activeReminders,
            activeConversationID: store.ambientStreamID,
            ambientStreamID: store.ambientStreamID,
            isViewingAmbientStream: true,
            isTemporary: false
        ).count
    }

    private var ambientStreamSubtitle: String {
        let isLiveHere = store.liveConversationID == store.ambientStreamID
        if isLiveHere {
            return store.liveSessionKind == .ambientListening ? LS("持续倾听中") : LS("实时通话进行中")
        }
        let ambient = store.ambientStream
        if store.presenceMode == .continuousAmbient {
            if let summary = rowSubtitle(ambient, isLive: false) {
                return LS("持续倾听 · \(summary)")
            }
            return LS("持续倾听中 · 随口可聊与提醒")
        }
        if let summary = rowSubtitle(ambient, isLive: false) {
            return summary
        }
        return LS("全天候互动、提醒与随手提问")
    }

    private var pinnedAmbientStreamEntry: some View {
        let isSelected = store.isViewingAmbientStream
        let isLiveHere = store.liveConversationID == store.ambientStreamID
        let reminderCount = activeAmbientReminderCount
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let strokeWidth = 1 / max(displayScale, 1)

        return Button {
            navigate { try? store.selectAmbientStream() }
        } label: {
            HStack(alignment: .center, spacing: 8) {
                BrandMark()
                    .frame(width: 16, height: 16)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(L("今日"))
                            .font(.callout.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? theme.jade : theme.ink)
                            .lineLimit(1)
                        if isLiveHere || store.presenceMode == .continuousAmbient {
                            StatusDot(
                                store.isActivelyCapturing
                                    ? theme.cinnabar
                                    : (store.requiresManualPresenceResume ? theme.amber : theme.jade)
                            )
                        }
                    }
                    Text(ambientStreamSubtitle)
                        .font(.caption2)
                        .foregroundStyle(theme.ink2)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if reminderCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "bell.fill")
                            .font(.system(size: 9))
                        Text("\(reminderCount)")
                            .font(.caption2.monospacedDigit().weight(.medium))
                    }
                    .foregroundStyle(theme.amber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.amberSoft, in: .capsule)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? theme.jadeSoft.opacity(0.85) : theme.jadeSoft.opacity(0.28),
                in: shape
            )
            .overlay {
                shape
                    .strokeBorder(
                        isSelected ? theme.jade.opacity(0.45) : theme.line.opacity(0.85),
                        lineWidth: strokeWidth
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .minicpmHoverHighlight(cornerRadius: 10)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(L("今日，\(ambientStreamSubtitle)"))
        .help(L("置顶常驻入口，按日期连续沉淀伴随互动、提醒与随手提问（不可删除）"))
        .contextMenu {
            Button(L("在访达中显示工作区")) {
                do { try mediaBridge.revealWorkspace?(store.ambientStreamID) }
                catch { revealError = error.localizedDescription }
            }
            .disabled(!canReveal(store.ambientStream))
            Divider()
            Button(L("清空「今日」…"), role: .destructive) {
                showsClearAmbientConfirm = true
            }
            .disabled(store.liveConversationID == store.ambientStreamID || store.isGeneratingTurn || isAmbientStreamEmpty)
        }
    }

    /// Navigation while a reply streams goes through the stop-and-switch confirmation.
    private func navigate(_ action: @escaping @MainActor () -> Void) {
        if let switchGuard { switchGuard.perform(action) } else { action() }
    }

    private var conversationList: some View {
        let grouped = store.groupedFilteredConversations()
        let allItems = grouped.flatMap(\.items)
        let pinnedItems = allItems.filter { pinnedIDs.contains($0.id) }
        let unpinnedSections = grouped.compactMap { section -> (group: ConversationDateGroup, items: [ConversationSummary])? in
            let remaining = section.items.filter { !pinnedIDs.contains($0.id) }
            return remaining.isEmpty ? nil : (section.group, remaining)
        }

        let selectionBinding = Binding<UUID?>(
            get: { (store.isViewingAmbientStream || store.isTemporary) ? nil : store.activeConversationID },
            set: { next in
                guard let next, next != store.activeConversationID else { return }
                navigate { try? store.selectConversation(next) }
            }
        )

        return List(selection: selectionBinding) {
            if !pinnedItems.isEmpty {
                Section(L("置顶")) {
                    ForEach(pinnedItems) { summary in
                        rowWithMenu(summary)
                    }
                }
            }
            ForEach(unpinnedSections, id: \.group) { section in
                Section(section.group.displayTitle) {
                    ForEach(section.items) { summary in
                        rowWithMenu(summary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func rowWithMenu(_ summary: ConversationSummary) -> some View {
        conversationRow(summary)
            .tag(summary.id)
            .contextMenu {
                Button(pinnedIDs.contains(summary.id) ? LS("取消置顶") : LS("置顶对话")) {
                    if pinnedIDs.contains(summary.id) { pinnedIDs.remove(summary.id) }
                    else { pinnedIDs.insert(summary.id) }
                }
                Button(L("重命名对话")) {
                    renameTarget = summary
                    proposedTitle = summary.title
                    showsRename = true
                }
                Button(L("在访达中显示工作区")) {
                    do { try mediaBridge.revealWorkspace?(summary.id) }
                    catch { revealError = error.localizedDescription }
                }
                .disabled(!canReveal(summary))
                Divider()
                Button(L("删除对话"), role: .destructive) {
                    onDeleteConversation(summary.id)
                }
                .disabled(store.isLiveNonEnded)
            }
    }

    private func conversationRow(_ summary: ConversationSummary) -> some View {
        let isLive = summary.id == store.liveConversationID
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if isLive {
                    StatusDot(store.isActivelyCapturing ? theme.cinnabar : theme.jade)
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
            if let subtitle = rowSubtitle(summary, isLive: isLive) {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    /// The latest message excerpt, else media or record counts; empty conversations get no subtitle.
    private func rowSubtitle(_ summary: ConversationSummary, isLive: Bool) -> String? {
        if isLive { return LS("实时通话进行中") }
        if let preview = summary.lastMessagePreview { return preview }
        let media = [
            summary.callCount > 0 ? LS("\(summary.callCount) 段通话") : nil,
            summary.imageCount > 0 ? LS("\(summary.imageCount) 张图") : nil,
            summary.documentCount > 0 ? LS("\(summary.documentCount) 份文档") : nil,
        ].compactMap { $0 }
        if !media.isEmpty { return media.joined(separator: " · ") }
        if summary.messageCount == 0 { return nil }
        return LS("\(summary.messageCount) 条记录")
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
                reading = LS("载入中… \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                fill = (fraction, theme.chartSlate)
            } else {
                reading = LS("载入中…")
                fill = nil
            }
        } else {
            reading = resident ? memoryLabel : LS("未载入 · \(memoryLabel)")
            if let helperBytes, fit.safeBudgetBytes > 0 {
                let ratio = Double(helperBytes) / Double(fit.safeBudgetBytes)
                fill = (min(1, ratio), ratio > 1 ? theme.cinnabar : ratio >= 0.85 ? theme.amber : theme.jade)
            } else { fill = nil }
        }
        let tech = store.isDeveloperMode
        let isLoading = if case .loading = store.bundleState { true } else { false }
        let help = tech
            ? memoryStatusHelp(reading: reading, fit: fit, helperBytes: helperBytes)
            : LS("\(plainReadiness) · \(store.selectedModel.displayName)\n点击可前往模型库或释放内存")

        let isReady = if case .loaded = store.bundleState { true } else { false }
        // Readiness lives in the toolbar dot; the plain footer only speaks up when something needs attention.
        return HStack(spacing: 8) {
            if tech || !isReady {
                Button {
                    showsResourcePopover.toggle()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: resident ? "checkmark.circle.fill" : "circle")
                                .font(.caption2)
                                .foregroundStyle(resident ? theme.jade : .secondary)
                            // Plain mode: a quiet readiness line; model names and memory readings are technical small print.
                            Text(tech ? store.selectedModel.displayName : plainReadiness)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(tech ? theme.ink : theme.ink2)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if tech {
                                Text(reading)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(theme.ink2)
                                    .lineLimit(1)
                            }
                        }
                        if tech || isLoading { GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(theme.line.opacity(0.55))
                                if let fill, fill.fraction > 0 {
                                    Capsule().fill(fill.color).frame(width: max(4, proxy.size.width * fill.fraction))
                                }
                            }
                        }
                        .frame(height: 3.5) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(help)
                .popover(isPresented: $showsResourcePopover, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                    ControlWidthVStack(spacing: 8) {
                        Text(store.selectedModel.displayName)
                            .font(.callout.weight(.semibold))
                            .drivesStackWidth()
                        Text(help)
                            .font(.caption2)
                            .foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        SidebandHairline()
                        HStack(spacing: 6) {
                            if let onOpenModelLibrary {
                                Button(L("模型库")) {
                                    showsResourcePopover = false
                                    onOpenModelLibrary()
                                }
                                .minicpmSecondaryPill()
                            }
                            if store.canModifyLoadedModel {
                                Button(L("释放内存")) {
                                    showsResourcePopover = false
                                    Task { try? await store.unloadModel() }
                                }
                                .minicpmSecondaryPill()
                            }
                            if tech, let onOpenPerformanceMonitor {
                                Button(L("诊断")) {
                                    showsResourcePopover = false
                                    onOpenPerformanceMonitor()
                                }
                                .minicpmSecondaryPill()
                            }
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .drivesStackWidth()
                    }
                    .padding(12)
                }

            } else {
                Spacer(minLength: 0)
            }

            if let onOpenSettings {
                Button(L("打开设置"), systemImage: "gearshape", action: onOpenSettings)
                    .minicpmIconButton()
                    .help(L("设置 (⌘,)"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var plainReadiness: String {
        _ = downloads?.installRevision
        let installed = installedModels.map { !$0.readFiles().isEmpty } ?? true
        return RuntimeCopy.readiness(store.bundleState, hasInstalledModels: installed)
    }

    private func memoryStatusHelp(reading: String, fit: MemoryFitAssessment, helperBytes: UInt64?) -> String {
        let memory = fit.breakdown
        let state = store.isModelLoaded ? LS("已载入 · \(reading)") : reading
        var lines = [state, LS("内存预估：权重 \(InstrumentText.memory(memory.weightsBytes))")]
        if memory.multimodalEncodersBytes > 0 {
            lines.append(LS("多模态组件（含视觉） \(InstrumentText.memory(memory.multimodalEncodersBytes))"))
        }
        lines.append("KV Cache \(InstrumentText.memory(memory.kvCacheBytes))")
        if let helperBytes {
            lines.append(LS("Helper 实测 \(InstrumentText.memory(helperBytes))"))
        }
        if let appBytes = store.footprint.appBytes { lines.append(LS("App 实测 \(InstrumentText.memory(appBytes))")) }
        lines.append(LS("点击可直达模型库、释放内存或打开诊断窗"))
        return lines.joined(separator: "\n")
    }
}

#if DEBUG
#Preview("侧栏 · 今日流与话题", traits: .fixedLayout(width: 260, height: 640)) {
    PreviewStage(.conversation) { ConversationSidebarView(store: $0, onDeleteConversation: { _ in }) }
}

#Preview("侧栏 · 实时语音中", traits: .fixedLayout(width: 260, height: 640)) {
    PreviewStage(.live, appearance: .dark) { ConversationSidebarView(store: $0, onDeleteConversation: { _ in }) }
}
#endif
