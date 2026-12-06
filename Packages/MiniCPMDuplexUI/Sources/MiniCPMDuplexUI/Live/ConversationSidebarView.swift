import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

public struct ConversationSidebarView: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable private var store: DuplexSessionStore
    private let onOpenPerformanceMonitor: (() -> Void)?
    private let onOpenSettings: (() -> Void)?
    private let onDeleteConversation: (UUID) -> Void

    public init(
        store: DuplexSessionStore,
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onDeleteConversation: @escaping (UUID) -> Void
    ) {
        self.store = store
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.onOpenSettings = onOpenSettings
        self.onDeleteConversation = onDeleteConversation
    }

    public var body: some View {
        VStack(spacing: 0) {
            searchField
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
    }

    private var searchField: some View {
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
            .buttonStyle(.link)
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
                                Button("删除对话", role: .destructive) {
                                    onDeleteConversation(summary.id)
                                }
                                .disabled(summary.id == store.liveConversationID)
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
        if summary.messageCount == 0 { return "新对话" }
        return "\(summary.messageCount) 条记录"
    }

    private var memoryStatusFooter: some View {
        let fit = store.memoryFit(for: store.selectedModel)
        let resident = store.isModelLoaded
        let measured = store.footprint.helperBytes ?? fit.estimatedTotalBytes
        let ratio = fit.safeBudgetBytes > 0 ? min(1.0, Double(measured) / Double(fit.safeBudgetBytes)) : 0
        let barColor: Color = switch fit.level {
        case .fits: theme.jade
        case .tight: theme.amber
        case .contextTooLong, .modelTooLarge: theme.cinnabar
        }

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
                        Spacer(minLength: 4)
                        Text(InstrumentText.gib(measured))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(barColor).frame(width: max(4, proxy.size.width * ratio))
                        }
                    }
                    .frame(height: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onOpenPerformanceMonitor == nil)
            .help("打开性能监测窗 (⌥⌘P)")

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
}
