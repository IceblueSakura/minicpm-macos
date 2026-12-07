import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import SwiftUI

struct DataAndSyncSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let savedModels: SavedModelDirectoryStore
    let isSimulation: Bool
    let onDeleteConversation: (UUID) throws -> Void
    let onClearAllConversations: () throws -> Void
    let onResetAllSettings: () -> Void

    @State private var snapshot: StorageUsageSnapshot?
    @State private var externalBytes: UInt64?
    @State private var externalUnavailable = false
    @State private var scanning = false
    @State private var scanError: String?
    @State private var actionError: String?
    @State private var refresh = 0
    @State private var confirmation: Confirmation?
    @State private var newPreferenceText = ""
    @State private var forgottenNotice: String?

    private struct ScanRequest: Equatable {
        let refresh: Int
        let savedRevision: UInt64
        let conversations: [UUID]
        let pending: UUID?
    }

    private enum Confirmation {
        case model(String), conversation(ConversationSummary), unreferencedRecordings, clearAll, reset

        var title: String {
            switch self {
            case .model(let name): "移除模型「\(name)」？"
            case .conversation(let summary): "移除对话「\(summary.title)」？"
            case .unreferencedRecordings: "清理未关联历史录音？"
            case .clearAll: "一键清空全部隐私数据？"
            case .reset: "恢复全部默认设置？"
            }
        }

        var detail: String {
            switch self {
            case .model: "只删除这个受管模型的本机副本，不会删除你电脑上的原位置文件。此操作不可撤销。"
            case .conversation: "立即删除该对话的工作区、录音及附件，同步取消待触发定时通知（不经过 7 秒撤销窗口）。"
            case .unreferencedRecordings: "将重新核对本机对话和待撤销对话，只删除确认未被引用的旧双轨 PCM 文件。此操作不可撤销。"
            case .clearAll: "将不可撤销地一次性清空全部本机对话、音频、媒体、自定义参考音色、全局偏好及本机访问记录。"
            case .reset: "外观、主题、人设、运行参数及已记住的模型目录书签都将重置，不删除模型文件。"
            }
        }
    }

    private var isResetDataBlocked: Bool { store.isLiveNonEnded || store.isGeneratingTurn }
    private var scanRequest: ScanRequest {
        .init(refresh: refresh, savedRevision: savedModels.associationRevision, conversations: store.conversations.map(\.id),
              pending: store.pendingDeletionConversation?.summary.id)
    }

    var body: some View {
        Form {
            historyAndNotificationsSection
            globalPreferencesSection
            iCloudAndPortableSection
            storageOverview
            downloadedModels
            conversationWorkspaces

            Section {
                Button("在访达中显示本机数据目录", action: revealAppSupportDirectory).disabled(isSimulation)
                Button("一键清空全部隐私数据", role: .destructive) { confirmation = .clearAll }
                    .foregroundStyle(isResetDataBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.cinnabar))
                    .tint(theme.cinnabar)
                    .disabled(isResetDataBlocked)
                Button("恢复全部默认设置", role: .destructive) { confirmation = .reset }
                    .foregroundStyle(isResetDataBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.cinnabar))
                    .tint(theme.cinnabar)
                    .disabled(isResetDataBlocked)
            } header: { Text("数据与彻底清理") } footer: {
                if isResetDataBlocked {
                    Text("实时通话或生成回答期间不能清空对话或重置设置。")
                }
            }
        }
        .formStyle(.grouped)
        .task(id: scanRequest) { await scanStorage() }
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { target in
            Button("确认", role: .destructive) { confirm(target) }
            Button("取消", role: .cancel) {}
        } message: { target in Text(target.detail) }
        .alert("操作未完成", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(actionError ?? "") }
    }

    private var historyAndNotificationsSection: some View {
        Section {
            Toggle("保存普通对话历史", isOn: $prefs.saveHistory)
            Picker("自动清理历史周期", selection: $prefs.autoCleanDays) {
                Text("从不自动清理").tag(0)
                Text("7 天后清理").tag(7)
                Text("30 天后清理").tag(30)
                Text("90 天后清理").tag(90)
            }
            Toggle("将 Sideband 普通会话捐赠给系统 Spotlight", isOn: $prefs.spotlightIndexEnabled)
            LabeledContent("待触发定时通知（I5 / I8 / I9）") {
                Text("暂无待触发通知")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("历史留存、通知与系统索引")
        } footer: {
            Text("Spotlight 严格只捐赠 Sideband 自身普通会话（临时对话永不进入），删会话立即异步注销。")
        }
    }

    private var globalPreferencesSection: some View {
        Section {
            Toggle("允许自动记住少量长期偏好（类 Gemini 网页版）", isOn: $prefs.autoRememberPreferences)

            if let forgottenNotice {
                Text(forgottenNotice)
                    .font(.caption)
                    .foregroundStyle(theme.jade)
            }

            ForEach(Array(prefs.globalPreferences.enumerated()), id: \.offset) { index, item in
                HStack {
                    Text(item)
                    Spacer()
                    Button("忘掉这条") {
                        prefs.globalPreferences.remove(at: index)
                        forgottenNotice = "已忘掉这条（本机不留原文）"
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.cinnabar)
                }
            }

            HStack(spacing: 8) {
                TextField("手工新增一条个人偏好…", text: $newPreferenceText)
                Button("添加") {
                    let trimmed = newPreferenceText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    prefs.globalPreferences.append(trimmed)
                    newPreferenceText = ""
                    forgottenNotice = nil
                }
                .disabled(newPreferenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("少量全局用户偏好（临时对话彻底隔离，既不写也不自动注入）")
        }
    }

    private var iCloudAndPortableSection: some View {
        Section {
            Toggle("开启 iCloud 私有选择性同步（CloudKit · [待实测]）", isOn: $prefs.iCloudSyncEnabled)
                .disabled(prefs.offlineMode)

            if prefs.iCloudSyncEnabled {
                Picker("同步内容范围", selection: $prefs.iCloudSyncScope) {
                    Text("轻量同步（推荐默认：普通对话正文 + 偏好 + 人设）").tag("lightweight")
                    Text("含媒体与音频同步（追加归档图片与三路留存音频）").tag("withMedia")
                }
            }

            HStack(spacing: 10) {
                Button("导出便携数据包…") {
                    actionError = "通用便携导出格式（含 AI 生成标记）将在下阶段接入归档打包器。"
                }
                .buttonStyle(.bordered)
                Button("导入数据包…") {
                    actionError = "便携数据包导入校验将在下阶段接入。"
                }
                .buttonStyle(.bordered)
            }
        } header: {
            Text("iCloud 私有同步（I10）与数据可携带性")
        } footer: {
            Text(prefs.offlineMode
                 ? "当前处于离线模式（I3），iCloud 同步已硬阻断；模型权重、自定义参考音色与脱敏还原映射表永久排除于同步外。"
                 : "仅存入你自己的 iCloud 私有加密容器（默认关闭且排除整机备份），永久排除模型权重、自定义参考音色与脱敏映射表。")
        }
    }

    private var storageOverview: some View {
        Section("存储管理总览") {
            LabeledContent("本机总占用") {
                HStack(spacing: 8) {
                    if scanning { ProgressView().controlSize(.small).accessibilityLabel("正在统计") }
                    size(snapshot?.totalBytes)
                    Button("刷新统计", systemImage: "arrow.clockwise") { refresh += 1 }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(scanning).help("刷新存储占用")
                }
            }
            LabeledContent("托管模型目录") { size(snapshot?.managedModelsBytes) }
            LabeledContent("会话工作区") { size(snapshot?.conversationsBytes) }
            LabeledContent("其他本机缓存") { size(snapshot?.otherCacheBytes) }
            if let scanError { Text(scanError).font(.caption).foregroundStyle(.secondary) }
            if isSimulation { Text("演示模式 · 仅使用内存，不扫描真实数据目录。").font(.caption).foregroundStyle(.secondary) }
            if let saved = savedModels.savedInfo {
                LabeledContent {
                    HStack(spacing: 8) {
                        if externalUnavailable { Text("无法估算").font(.caption).foregroundStyle(.secondary) }
                        else { size(externalBytes) }
                        Button("取消关联") { savedModels.clear() }
                    }
                } label: {
                    Text("外部模型目录关联（\(saved.folderName)）")
                    Text("仅取消关联，绝不删除磁盘原文件夹；若同 APFS 卷克隆至托管目录，删除副本亦不影响原件。")
                }
            }
        }
    }

    private var downloadedModels: some View {
        Section("受管模型（删除仅删应用自有副本）") {
            if let snapshot, snapshot.managedModels.isEmpty {
                Text("通过托管下载或外部导入复制到自有目录的 OpenBMB 模型将集中列在此处。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(snapshot?.managedModels ?? []) { model in
                let canRemove = canRemoveModel(model.folderName)
                LabeledContent(model.folderName) {
                    HStack(spacing: 8) {
                        size(model.byteCount)
                        Button("移除", role: .destructive) { confirmation = .model(model.folderName) }
                            .foregroundStyle(canRemove ? AnyShapeStyle(theme.cinnabar) : AnyShapeStyle(.secondary))
                            .tint(theme.cinnabar).disabled(!canRemove)
                            .help("请先卸载正在使用的模型；绝不删除用户原位置文件。")
                    }
                }
            }
            if snapshot == nil { pendingInventory }
        }
    }

    private var conversationWorkspaces: some View {
        let rows = (snapshot?.conversations ?? []).compactMap { item in summary(for: item.id).map { (item, $0) } }
        return Section("会话工作区") {
            ForEach(rows, id: \.0.id) { item, summary in
                let canRemove = canRemoveConversation(summary.id)
                LabeledContent {
                    HStack(spacing: 8) {
                        size(item.byteCount)
                        Button("移除", role: .destructive) { confirmation = .conversation(summary) }
                            .foregroundStyle(canRemove ? AnyShapeStyle(theme.cinnabar) : AnyShapeStyle(.secondary))
                            .tint(theme.cinnabar).disabled(!canRemove)
                    }
                } label: {
                    Text(summary.title).lineLimit(1)
                    Text(detail(for: summary)).foregroundStyle(.secondary)
                }
            }
            if let snapshot, rows.isEmpty {
                Text(snapshot.conversations.isEmpty ? "没有已落盘的会话工作区。" : "没有可从对话列表管理的工作区。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let snapshot {
                let listedBytes = rows.reduce(0) { $0 + $1.0.byteCount } + snapshot.unreferencedLegacyRecordingsBytes
                if snapshot.conversationsBytes > listedBytes {
                    LabeledContent("索引及其他未列出的文件") { size(snapshot.conversationsBytes - listedBytes) }
                }
                if snapshot.unreferencedLegacyRecordingsBytes > 0 {
                    let canClean = !isSimulation && !isResetDataBlocked
                    LabeledContent("未关联历史录音") {
                        HStack(spacing: 8) {
                            size(snapshot.unreferencedLegacyRecordingsBytes)
                            Button("清理未关联录音", role: .destructive) { confirmation = .unreferencedRecordings }
                                .foregroundStyle(canClean ? AnyShapeStyle(theme.cinnabar) : AnyShapeStyle(.secondary))
                                .tint(theme.cinnabar).disabled(!canClean)
                        }
                    }
                }
            }
            if snapshot == nil { pendingInventory }
        }
    }

    private var pendingInventory: some View {
        Text(scanning ? "正在统计本机占用…" : "暂无存储统计，可在总览中刷新。")
            .font(.callout).foregroundStyle(.secondary)
    }

    private func size(_ bytes: UInt64?) -> some View {
        Text(bytes.map(InstrumentText.disk) ?? "—")
            .monospacedDigit().foregroundStyle(.secondary)
    }

    private func summary(for id: UUID) -> ConversationSummary? {
        store.conversations.first { $0.id == id } ?? store.pendingDeletionConversation.flatMap { $0.summary.id == id ? $0.summary : nil }
    }

    private func detail(for summary: ConversationSummary) -> String {
        if summary.id == store.liveConversationID { return "正在实时通话" }
        let values = [summary.callCount > 0 ? "\(summary.callCount) 段通话" : nil,
                      summary.imageCount > 0 ? "\(summary.imageCount) 张图" : nil,
                      summary.documentCount > 0 ? "\(summary.documentCount) 份文档" : nil].compactMap { $0 }
        return values.isEmpty ? (summary.messageCount == 0 ? "新对话" : "\(summary.messageCount) 条记录") : values.joined(separator: " · ")
    }

    private func canRemoveModel(_ name: String) -> Bool {
        guard !isSimulation, !isResetDataBlocked, case .unloaded = store.bundleState else { return false }
        guard let imported = try? savedModels.inventoryDirectoryURL() else { return true }
        let folder = MacDesktopActions.managedModelsDirectory().appendingPathComponent(name, isDirectory: true)
        let a = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let b = imported.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return !a.starts(with: b) && !b.starts(with: a)
    }

    private func canRemoveConversation(_ id: UUID) -> Bool {
        !isSimulation && id != store.liveConversationID && (id != store.activeConversationID || !store.isGeneratingTurn)
    }

    private func scanStorage() async {
        scanning = true
        scanError = nil
        externalBytes = nil
        externalUnavailable = false
        defer { if !Task.isCancelled { scanning = false } }
        if isSimulation { snapshot = .empty; return }
        do {
            let local = try await LocalStorageInventory.snapshot(in: MacDesktopActions.appSupportDirectory())
            try Task.checkCancellation()
            snapshot = local
        } catch is CancellationError { return } catch {
            if !Task.isCancelled { scanError = error.localizedDescription }
        }
        if savedModels.savedInfo != nil, !Task.isCancelled {
            do {
                let directory = try savedModels.inventoryDirectoryURL()
                let bytes = try await LocalStorageInventory.estimateExternalDirectoryBytes(at: directory)
                try Task.checkCancellation()
                externalBytes = bytes
            } catch is CancellationError {} catch {
                if !Task.isCancelled { externalUnavailable = true }
            }
        }
    }

    private func confirm(_ target: Confirmation) {
        defer { refresh += 1 }
        do {
            switch target {
            case .model(let name):
                guard canRemoveModel(name) else { throw StoreActionRejection.invalidState }
                try LocalStorageInventory.deleteManagedModel(folderName: name, in: MacDesktopActions.managedModelsDirectory())
            case .conversation(let summary):
                guard canRemoveConversation(summary.id) else { throw StoreActionRejection.invalidState }
                try onDeleteConversation(summary.id)
            case .unreferencedRecordings:
                guard !isSimulation, !isResetDataBlocked else { throw StoreActionRejection.invalidState }
                try LocalStorageInventory.deleteUnreferencedLegacyRecordings(in: MacDesktopActions.appSupportDirectory(),
                                                                             retaining: store.conversation.retainedRecordings)
            case .clearAll:
                guard !isResetDataBlocked else { throw StoreActionRejection.invalidState }
                try onClearAllConversations()
                prefs.globalPreferences = []
            case .reset:
                guard !isResetDataBlocked else { throw StoreActionRejection.invalidState }
                onResetAllSettings()
            }
        } catch { actionError = error.localizedDescription }
    }

    private func revealAppSupportDirectory() {
        guard !isSimulation, NSWorkspace.shared.open(MacDesktopActions.appSupportDirectory()) else {
            actionError = "本机数据目录尚未创建或不可访问。"
            return
        }
    }
}
