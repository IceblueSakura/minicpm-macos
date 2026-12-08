import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct PrivacyAndSecuritySettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore

    @State private var newBlacklistEntry = ""
    @State private var previewPermissionKind: PermissionPrePromptSheet.PermissionKind?

    private enum PermissionBadge {
        case granted, notRequested, denied

        var label: String {
            switch self {
            case .granted: "已授权"
            case .notRequested: "未申请"
            case .denied: "未授权"
            }
        }
    }

    private static let accessHistoryPreview: [(time: String, event: String)] = [
        ("今天 10:14", "查看当前窗口文字（由你触发）"),
        ("昨天 19:32", "完成一次隐私脱敏（对照表已清空）")
    ]

    private var trustHeadline: String {
        if prefs.offlineMode {
            return "离线模式已开启，已阻断联网"
        }
        if prefs.iCloudSyncEnabled {
            return "在 Mac 上处理，记录同步到你的 iCloud"
        }
        return "只在这台 Mac 上处理，内容不会离开"
    }

    private var trustSubtitle: String {
        if prefs.offlineMode {
            return "对话、语音和画面理解都在这台 Mac 上完成，已阻断全部外部网络与 iCloud 同步。"
        }
        if prefs.iCloudSyncEnabled {
            let scopeText = prefs.iCloudSyncScope == "withMedia" ? "普通对话内容、偏好、人设、图片与留存音频" : "普通对话内容、偏好与人设"
            return "对话、语音和画面理解都在这台 Mac 上完成；\(scopeText)同步到你自己的 iCloud，不含模型文件、自定义音色与脱敏对照表。"
        }
        return "对话、语音和画面理解都在这台 Mac 上完成，不会上传服务器；iCloud 同步当前关闭。"
    }

    private var trustSymbol: String {
        if prefs.offlineMode { return "wifi.slash" }
        if prefs.iCloudSyncEnabled { return "icloud.and.arrow.up" }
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
                Toggle("应用隐私锁（Touch ID / Apple Watch / 密码）", isOn: $prefs.appLockEnabled)
                if prefs.appLockEnabled {
                    Picker("离开后自动锁定", selection: $prefs.appLockTimeoutMinutes) {
                        Text("切至后台立即锁定").tag(0)
                        Text("5 分钟无操作").tag(5)
                        Text("15 分钟无操作").tag(15)
                    }
                }
                HStack(spacing: 10) {
                    Toggle("新建对话默认使用临时对话", isOn: $prefs.defaultTemporary)
                }
                HStack {
                    Text("锁屏遮蔽预览")
                        .font(.callout)
                    Spacer()
                    Button("立即锁定") {
                        prefs.isAppLocked = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } header: {
                Text("访问锁与临时对话")
            } footer: {
                Text("锁定后会立即隐藏对话内容，并清空隐私脱敏对照表。")
            }

            Section {
                Toggle("保存我的麦克风原声", isOn: $prefs.retainUserMicAudio)
                Toggle("保存模型的回答原声", isOn: $prefs.retainModelVoiceAudio)
                Toggle("保存系统共听原声", isOn: $prefs.retainSystemCoListenAudio)
            } header: {
                Text("普通通话录音留存")
            } footer: {
                Text("临时对话始终不录制上述音轨。")
            }

            Section {
                permissionRow(title: "麦克风", detail: "用于实时语音通话。", status: .granted, anchor: "Privacy_Microphone", previewKind: nil)
                permissionRow(title: "屏幕与系统音频录制", detail: "用于看屏、圈注和一起听系统声音。", status: .granted, anchor: "Privacy_ScreenCapture", previewKind: .screenRecording)
                permissionRow(title: "摄像头", detail: "用于实时画面识别，支持 iPhone 相机。", status: .notRequested, anchor: "Privacy_Camera", previewKind: nil)
                permissionRow(title: "语音识别", detail: "用于系统离线语音转文字。", status: .notRequested, anchor: "Privacy_SpeechRecognition", previewKind: nil)
                permissionRow(title: "辅助功能", detail: "仅在你触发时读取普通窗口文字，自动跳过密码框。", status: .denied, anchor: "Privacy_Accessibility", previewKind: .accessibility)
                permissionRow(title: "照片", detail: "用于找图与相册整理预览，照片不会上传。", status: .notRequested, anchor: "Privacy_Photos", previewKind: .photos)
                permissionRow(title: "日历与提醒事项", detail: "仅在你确认后创建或修改日程与待办。", status: .notRequested, anchor: "Privacy_Calendars", previewKind: .calendarReminders)
            } header: {
                HStack {
                    Text("系统权限")
                    Spacer()
                    Button("预览首次权限说明") {
                        previewPermissionKind = .accessibility
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(theme.jade)
                }
            }

            Section {
                ForEach(prefs.privacyWindowBlacklist, id: \.self) { appName in
                    HStack {
                        Text(appName)
                        Spacer()
                        Button("移除") {
                            prefs.privacyWindowBlacklist.removeAll { $0 == appName }
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(theme.cinnabar)
                    }
                }
                HStack(spacing: 8) {
                    TextField("添加自动遮蔽的应用或窗口名…", text: $newBlacklistEntry)
                    Button("添加") {
                        let trimmed = newBlacklistEntry.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, !prefs.privacyWindowBlacklist.contains(trimmed) else { return }
                        prefs.privacyWindowBlacklist.append(trimmed)
                        newBlacklistEntry = ""
                    }
                    .disabled(newBlacklistEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("隐私窗口黑名单")
            }

            Section("访问与联网记录") {
                ForEach(Self.accessHistoryPreview, id: \.time) { row in
                    LabeledContent(row.time) {
                        Text(row.event).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                LabeledContent("最近 7 天联网记录") {
                    Text(prefs.offlineMode ? "0 条（离线阻断中）" : "0 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $previewPermissionKind) { kind in
            PermissionPrePromptSheet(kind: kind)
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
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

                if let previewKind {
                    Button("说明") {
                        previewPermissionKind = previewKind
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("系统设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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
        }
    }

    private func statusFill(_ badge: PermissionBadge) -> Color {
        switch badge {
        case .granted: theme.jadeSoft
        case .notRequested: theme.sunken
        case .denied: theme.amberSoft
        }
    }
}
