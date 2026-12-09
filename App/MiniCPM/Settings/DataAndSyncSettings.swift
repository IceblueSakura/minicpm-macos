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
    @State private var scheduledNotifications: [(id: String, time: String, title: String)] = []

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
            case .model: "只删除应用内的模型副本，不会删除你电脑上的原文件。此操作不可撤销。"
            case .conversation: "立即删除这条对话的记录、录音和附件，并取消相关提醒。"
            case .unreferencedRecordings: "将清理确认不再关联任何对话的旧录音文件。此操作不可撤销。"
            case .clearAll: "将不可撤销地清空全部对话、录音、附件、自定义音色、个人偏好和访问记录。"
            case .reset: "外观、主题、人设、运行参数及已记住的模型文件夹都将重置，不删除模型文件。"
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
                Button("在访达中显示数据文件夹", action: revealAppSupportDirectory).disabled(isSimulation)
                Button("一键清空全部隐私数据", role: .destructive) { confirmation = .clearAll }
                    .foregroundStyle(isResetDataBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.cinnabar))
                    .tint(theme.cinnabar)
                    .disabled(isResetDataBlocked)
                Button("恢复全部默认设置", role: .destructive) { confirmation = .reset }
                    .foregroundStyle(isResetDataBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.cinnabar))
                    .tint(theme.cinnabar)
                    .disabled(isResetDataBlocked)
            } header: { Text("数据清理") } footer: {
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
            Group {
                Toggle("保存普通对话历史", isOn: $prefs.saveHistory)
                Picker("自动清理历史周期", selection: $prefs.autoCleanDays) {
                    Text("从不自动清理").tag(0)
                    Text("7 天后清理").tag(7)
                    Text("30 天后清理").tag(30)
                    Text("90 天后清理").tag(90)
                }
                Toggle("将普通会话索引到系统 Spotlight", isOn: $prefs.spotlightIndexEnabled)
            }
            .disabled(true)
            if scheduledNotifications.isEmpty {
                LabeledContent("待触发通知") {
                    Text("暂无")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ForEach(scheduledNotifications, id: \.id) { item in
                    LabeledContent {
                        Button("取消") {
                            scheduledNotifications.removeAll { $0.id == item.id }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } label: {
                        Text(item.title)
                        Text("待触发通知 · \(item.time)")
                    }
                }
            }
        } header: {
            Text("历史与索引")
        } footer: {
            Text("历史保存、自动清理与系统搜索暂未开放；普通对话目前会一直保存在这台 Mac 上，可随时手动删除。")
        }
    }

    private var globalPreferencesSection: some View {
        Section {
            Toggle("自动记住少量个人偏好", isOn: $prefs.autoRememberPreferences)
                .disabled(true)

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
                        forgottenNotice = "已删除，不再记住这条偏好"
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
            Text("个人偏好（临时对话不读取也不写入）")
        }
    }

    private var iCloudAndPortableSection: some View {
        Section {
            LabeledContent("iCloud 同步") {
                Text("暂未开放").font(.caption).foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button("导出数据") {
                    actionError = "数据导出暂未开放。"
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button("导入数据") {
                    actionError = "数据导入暂未开放。"
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
        } header: {
            Text("iCloud 同步与导入导出")
        } footer: {
            Text("所有记录目前只保存在这台 Mac 上。")
        }
    }

    private var storageOverview: some View {
        Section("存储总览") {
            LabeledContent("应用总占用") {
                HStack(spacing: 8) {
                    if scanning { ProgressView().controlSize(.small).accessibilityLabel("正在统计") }
                    size(snapshot?.totalBytes)
                    Button("刷新统计", systemImage: "arrow.clockwise") { refresh += 1 }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(scanning).help("刷新存储占用")
                }
            }
            LabeledContent("模型文件") { size(snapshot?.managedModelsBytes) }
            LabeledContent("对话与附件") { size(snapshot?.conversationsBytes) }
            LabeledContent("其他缓存") { size(snapshot?.otherCacheBytes) }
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
        Section("托管模型（删除仅移除应用内副本）") {
            if let snapshot, snapshot.managedModels.isEmpty {
                Text("通过应用管理或导入复制到托管目录的模型会显示在此处。")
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
                Text(snapshot.conversations.isEmpty ? "暂无已保存的对话记录。" : "暂无可管理的对话记录。")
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
        Text(scanning ? "正在统计占用空间…" : "暂无存储统计，可在总览中刷新。")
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
            actionError = "数据文件夹尚未创建或无法访问。"
            return
        }
    }
}
