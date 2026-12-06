import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import MiniCPMMacMedia
import SwiftUI

struct PrivacyAndDataSettingsPage: View {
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
            case .clearAll: "清除全部本机对话与媒体？"
            case .reset: "恢复全部默认设置？"
            }
        }

        var detail: String {
            switch self {
            case .model: "只删除这个托管模型的本机文件夹，不会删除外部导入目录。此操作不可撤销。"
            case .conversation: "立即删除该对话的工作区、录音及附件，不经过撤销窗口。"
            case .unreferencedRecordings: "将重新核对本机对话和待撤销对话，只删除确认未被引用的旧双轨 PCM 文件。此操作不可撤销。"
            case .clearAll: "所有已保存的对话及相关录音、附件将从这台设备上删除，此操作不可撤销。"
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
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("只在这台设备上处理").font(.headline)
                        Text("当前版本以纯本机离线沙盒运行，未申请出站网络权限。语音、画面、文件与对话仅留在这台 Mac 上；联网搜索、在线备用与云备份现阶段未接入。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.shield.fill").foregroundStyle(theme.jade).font(.title2)
                }
                .padding(.vertical, 4)
            } header: { Text("处理位置与离线边界") }

            Section {
                Toggle("新对话默认为临时对话", isOn: $prefs.defaultTemporary)
                LabeledContent("当前本机对话", value: "\(store.conversations.count) 个")
            } header: { Text("对话留存") } footer: {
                Text("临时对话不会写入本机历史，实时通话会绕过双轨录音写入器，切换对话后清除内存中的内容。")
            }

            storageOverview
            downloadedModels
            conversationWorkspaces

            Section("系统权限") {
                permissionRow(title: "麦克风", detail: "用于全双工实时语音采集。", anchor: "Privacy_Microphone")
                permissionRow(title: "屏幕与系统音频录制", detail: "用于看屏幕与框选截屏识别。", anchor: "Privacy_ScreenCapture")
                permissionRow(title: "相机", detail: "用于实时镜头输入。", anchor: "Privacy_Camera")
                permissionRow(title: "语音识别", detail: "仅使用本机已安装的 Apple 离线语音资源，不上传云端。",
                              anchor: "Privacy_SpeechRecognition")
            }

            Section {
                Button("在访达中显示本机数据目录", action: revealAppSupportDirectory).disabled(isSimulation)
                Button("清除全部本机对话与媒体", role: .destructive) { confirmation = .clearAll }
                    .foregroundStyle(isResetDataBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.cinnabar))
                    .tint(theme.cinnabar)
                    .disabled(isResetDataBlocked)
                Button("恢复全部默认设置", role: .destructive) { confirmation = .reset }
                    .foregroundStyle(isResetDataBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.cinnabar))
                    .tint(theme.cinnabar)
                    .disabled(isResetDataBlocked)
            } header: { Text("数据管理") } footer: {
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
            LabeledContent("已下载模型") { size(snapshot?.managedModelsBytes) }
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
                    Text("外部导入模型目录（\(saved.folderName)）")
                    Text("外部导入目录 · 仅取消关联，不删除磁盘原文件夹。体积不计入本机总占用。")
                }
            }
        }
    }

    private var downloadedModels: some View {
        Section("已下载模型") {
            if let snapshot, snapshot.managedModels.isEmpty {
                Text("后续自动下载的本机模型会统一保存在这里，方便查看占用与释放空间。")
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
                            .help("请先卸载正在使用的模型；外部导入目录不可移除。")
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
        // The Helper accepts imported bundles (including linked components). Until it has unloaded,
        // a folder name alone does not prove that a managed directory is unreferenced.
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
            case .reset:
                guard !isResetDataBlocked else { throw StoreActionRejection.invalidState }
                onResetAllSettings()
            }
        } catch { actionError = error.localizedDescription }
    }

    private func permissionRow(title: String, detail: String, anchor: String) -> some View {
        LabeledContent {
            Button("打开系统设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
                    NSWorkspace.shared.open(url)
                }
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func revealAppSupportDirectory() {
        guard !isSimulation, NSWorkspace.shared.open(MacDesktopActions.appSupportDirectory()) else {
            actionError = "本机数据目录尚未创建或不可访问。"
            return
        }
    }
}
