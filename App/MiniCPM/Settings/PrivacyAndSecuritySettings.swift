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
        ("今天 10:14", "查看当前窗口结构（本机处理，用户触发）"),
        ("昨天 19:32", "执行本地隐私脱敏核对（映射表已随离开清零）")
    ]

    private var trustHeadline: String {
        if prefs.offlineMode {
            return "离线模式已开启，已阻断外部网络"
        }
        if prefs.iCloudSyncEnabled {
            return "只在这台设备上处理，记录同步到你的 iCloud"
        }
        return "只在这台设备上处理，内容不会离开"
    }

    private var trustSubtitle: String {
        if prefs.offlineMode {
            return "推理、语音与视觉均在本机运行，无远端回退；已阻断全部外部网络与 iCloud 同步。"
        }
        if prefs.iCloudSyncEnabled {
            let scopeText = prefs.iCloudSyncScope == "withMedia" ? "普通对话正文、偏好、人设、图片与留存音频" : "仅普通对话正文、偏好与人设"
            return "推理、语音与视觉仍 100% 在本机运行；\(scopeText)同步到你的 iCloud 私有容器，不含模型权重、自定义音色与脱敏对照表。"
        }
        return "推理、语音与视觉均在本机运行，无远端回退；iCloud 私有同步当前处于关闭状态。"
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
                Text("本机处理与离线模式")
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
                    Text("隐私遮蔽演练（I8）")
                        .font(.callout)
                    Spacer()
                    Button("立即锁定测试") {
                        prefs.isAppLocked = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } header: {
                Text("访问锁与临时对话")
            } footer: {
                Text("锁定后立即隐藏正文并清空内存还原对照表。")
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
                permissionRow(title: "麦克风", detail: "用于实时语音会话。", status: .granted, anchor: "Privacy_Microphone", previewKind: nil)
                permissionRow(title: "屏幕与系统音频录制", detail: "用于选区看屏、圈注与系统音频共听。", status: .granted, anchor: "Privacy_ScreenCapture", previewKind: .screenRecording)
                permissionRow(title: "摄像头与 Continuity Camera", detail: "用于实时镜头识别。", status: .notRequested, anchor: "Privacy_Camera", previewKind: nil)
                permissionRow(title: "语音识别", detail: "仅使用系统离线识别。", status: .notRequested, anchor: "Privacy_SpeechRecognition", previewKind: nil)
                permissionRow(title: "辅助功能（AXUIElement）", detail: "仅按需读取普通窗口文本，跳过密码框。", status: .denied, anchor: "Privacy_Accessibility", previewKind: .accessibility)
                permissionRow(title: "照片图库（PhotoKit）", detail: "仅本机检索与截图整理预览。", status: .notRequested, anchor: "Privacy_Photos", previewKind: .photos)
                permissionRow(title: "日历与提醒事项（EventKit）", detail: "仅在你确认后创建或修改日程。", status: .notRequested, anchor: "Privacy_Calendars", previewKind: .calendarReminders)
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
