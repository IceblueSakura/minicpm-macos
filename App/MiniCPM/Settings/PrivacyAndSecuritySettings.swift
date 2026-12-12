import AppKit
import AVFoundation
import ApplicationServices
import EventKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import Speech
import SwiftUI

struct PrivacyAndSecuritySettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.modelDownloads) private var downloads
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let workspace: MacWorkspaceController

    @State private var previewPermissionKind: PermissionPrePromptSheet.PermissionKind?
    @State private var permissions = PermissionSnapshot()

    private enum PermissionBadge {
        case granted, notRequested, denied, unavailable

        var label: String {
            switch self {
            case .granted: AppLS("已授权")
            case .notRequested: AppLS("未申请")
            case .denied: AppLS("未授权")
            case .unavailable: AppLS("暂未开放")
            }
        }
    }

    /// Read-only TCC status queries (never prompt). Capabilities without shipped features stay "暂未开放".
    private struct PermissionSnapshot {
        var microphone: PermissionBadge = .notRequested
        var camera: PermissionBadge = .notRequested
        var screen: PermissionBadge = .notRequested
        var accessibility: PermissionBadge = .notRequested
        var speech: PermissionBadge = .notRequested
        var reminders: PermissionBadge = .notRequested

        static func read() -> PermissionSnapshot {
            func badge(_ status: AVAuthorizationStatus) -> PermissionBadge {
                switch status {
                case .authorized: .granted
                case .notDetermined: .notRequested
                default: .denied
                }
            }
            let speech: PermissionBadge = switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: .granted
            case .notDetermined: .notRequested
            default: .denied
            }
            let reminders: PermissionBadge = switch EventKitReminderSync.currentRemindersAuthorizationStatus() {
            case .fullAccess: .granted
            case .notDetermined: .notRequested
            case .writeOnly, .denied, .restricted: .denied
            @unknown default: .notRequested
            }
            return PermissionSnapshot(
                microphone: badge(AVCaptureDevice.authorizationStatus(for: .audio)),
                camera: badge(AVCaptureDevice.authorizationStatus(for: .video)),
                screen: CGPreflightScreenCaptureAccess() ? .granted : .notRequested,
                accessibility: AXIsProcessTrusted() ? .granted : .notRequested,
                speech: speech,
                reminders: reminders
            )
        }
    }

    private var trustHeadline: String {
        if prefs.offlineMode {
            return AppLS("离线模式已开启，已阻断联网")
        }
        return AppLS("只在这台 Mac 上处理，内容不会离开")
    }

    private var trustSubtitle: String {
        if prefs.offlineMode {
            return AppLS("对话、语音和画面理解都在这台 Mac 上完成，已阻断全部外部网络与 iCloud 同步。")
        }
        return AppLS("对话、语音和画面理解都在这台 Mac 上完成，不会上传服务器。")
    }

    private var trustSymbol: String {
        if prefs.offlineMode { return "wifi.slash" }
        return "checkmark.shield.fill"
    }

    var body: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(trustHeadline)
                            .font(.headline)
                        Text(trustSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: trustSymbol)
                        .foregroundStyle(theme.jade)
                        .font(.title2)
                }
                .padding(.vertical, 4)

                Toggle("离线模式（阻断外部网络）", isOn: $prefs.offlineMode)
            } header: {
                Text("隐私与离线模式")
            }

            Section {
                LabeledContent("持续倾听背景音频") {
                    Text("仅在内存中处理，默认不保存录音")
                        .font(.caption)
                        .foregroundStyle(theme.jade)
                }

                Toggle("24 小时文字回顾（默认关闭）", isOn: Binding(
                    get: { prefs.ambient24hTextRecall },
                    set: { next in
                        prefs.ambient24hTextRecall = next
                        store.ambient24hTextRecall = next
                    }
                ))

                if prefs.ambient24hTextRecall {
                    let count = store.ambientRecall.entries.count
                    HStack {
                        Text("当前本机保留 \(count) 条 24 小时内纯文本摘录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if count > 0 {
                            Button("立即清空", role: .destructive) {
                                store.ambientRecall.clearAll()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .foregroundStyle(theme.cinnabar)
                            .tint(theme.cinnabar)
                        }
                    }
                }
            } header: {
                Text("持续倾听隐私保障")
            } footer: {
                Text("持续倾听仅在内存中处理声音，默认不保存原始背景录音，只保留真正对话、提醒与主动截取的画面。开启「24 小时文字回顾」后仅保留纯文本摘要，满 24 小时自动清除，关闭后立即清空，临时对话不参与记录。")
            }

            Section {
                Toggle("新建对话默认使用临时对话", isOn: $prefs.defaultTemporary)

                Toggle("保存我的麦克风原声", isOn: retentionBinding(\.retainUserMicAudio))
                Toggle("保存模型回答原声", isOn: retentionBinding(\.retainModelVoiceAudio))
                Toggle("保存系统共听原声", isOn: retentionBinding(\.retainSystemCoListenAudio))

                LabeledContent("应用隐私锁") {
                    Text("暂未开放").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("实时会话三轨录音留存与锁定")
            } footer: {
                Text("三路开关仅适用于普通对话中主动发起的实时会话（默认全开），可在回放卡中按保留的音轨回听。持续倾听背景监听与临时对话不会创建任何录音文件。")
            }

            Section {
                permissionRow(title: "麦克风", detail: "用于实时语音对话与持续倾听。", status: permissions.microphone, anchor: "Privacy_Microphone", previewKind: nil)
                permissionRow(title: "屏幕与系统音频录制", detail: "用于截取屏幕给 Sidelamp 看或主动开启系统共听。", status: permissions.screen, anchor: "Privacy_ScreenCapture", previewKind: .screenRecording)
                permissionRow(title: "提醒事项", detail: "仅用于将长期与周期提醒同步到 Apple 提醒事项。", status: permissions.reminders, anchor: "Privacy_Reminders", previewKind: .calendarReminders)
                permissionRow(title: "摄像头", detail: "用于桌前感知与实时画面识别，画面只在这台 Mac 上处理，不保存。", status: permissions.camera, anchor: "Privacy_Camera", previewKind: .camera)
                permissionRow(title: "语音识别", detail: "用于系统离线语音转文字。", status: permissions.speech, anchor: "Privacy_SpeechRecognition", previewKind: nil)
                permissionRow(title: "辅助功能", detail: "仅在你触发时读取普通窗口文字，自动跳过密码框。", status: permissions.accessibility, anchor: "Privacy_Accessibility", previewKind: .accessibility)
                permissionRow(title: "照片", detail: "用于找图与相册整理预览，照片不会上传。", status: .unavailable, anchor: "Privacy_Photos", previewKind: .photos)
            } header: {
                Text("系统权限")
            }

            Section {
                if let log = downloads?.networkLog {
                    NetworkLogList(log: log)
                }
                LabeledContent("访问记录") {
                    Text("暂未开放").font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("隐私窗口自动遮蔽") {
                    Text("暂未开放").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("审计")
            } footer: {
                Text("对话与记忆始终只在这台 Mac 上处理。联网记录只列出真正发出的请求（如模型下载），被离线模式阻断或取消的请求不会出现。")
            }
        }
        .formStyle(.grouped)
        .task { permissions = .read() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions = .read()
        }
        .sheet(item: $previewPermissionKind) { kind in
            PermissionPrePromptSheet(kind: kind)
        }
    }

    private func retentionBinding(_ keyPath: ReferenceWritableKeyPath<AppPreferences, Bool>) -> Binding<Bool> {
        Binding(
            get: { prefs[keyPath: keyPath] },
            set: { next in
                prefs[keyPath: keyPath] = next
                workspace.syncAudioRetention(prefs.audioRetentionPolicy)
            }
        )
    }

    private func permissionRow(
        title: LocalizedStringResource,
        detail: LocalizedStringResource,
        status: PermissionBadge,
        anchor: String,
        previewKind: PermissionPrePromptSheet.PermissionKind?
    ) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(status.label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(statusColor(status))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(statusFill(status), in: .capsule)

                // Explanations only before asking; nothing to open for capabilities that are not shipped.
                if let previewKind, status == .notRequested || status == .denied {
                    Button("说明") {
                        previewPermissionKind = previewKind
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if status != .unavailable {
                    Button("系统设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func statusColor(_ badge: PermissionBadge) -> Color {
        switch badge {
        case .granted: theme.jade
        case .notRequested: theme.ink2
        case .denied: theme.amber
        case .unavailable: theme.ink3
        }
    }

    private func statusFill(_ badge: PermissionBadge) -> Color {
        switch badge {
        case .granted: theme.jadeSoft
        case .notRequested: theme.sunken
        case .denied: theme.amberSoft
        case .unavailable: theme.sunken
        }
    }
}


/// `I7` network log: one row per download task with purpose, hosts, files and bytes actually transferred.
private struct NetworkLogList: View {
    @Environment(\.minicpmTheme) private var theme
    let log: NetworkActivityLog
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if log.entries.isEmpty {
                Text("尚无联网记录。").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(log.entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(title(entry)).font(.callout)
                            Spacer()
                            Text(entry.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("\(entry.purposes.map(\.label).joined(separator: "、")) · \(entry.hosts.joined(separator: "、"))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("\(entry.files.joined(separator: "、")) · \(ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                    .accessibilityElement(children: .combine)
                }
                Button("清除记录", role: .destructive) { log.clear() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        } label: {
            LabeledContent("联网记录") {
                Text(log.entries.isEmpty ? AppLS("无") : AppLS("\(log.entries.count) 项"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ entry: NetworkLogEntry) -> String {
        ModelCatalog.all.first { $0.id == entry.subject }.map { AppLS("下载 \($0.displayName)") } ?? entry.subject
    }
}
