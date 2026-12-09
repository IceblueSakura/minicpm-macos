import AppKit
import AVFoundation
import ApplicationServices
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import Speech
import SwiftUI

struct PrivacyAndSecuritySettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore

    @State private var newBlacklistEntry = ""
    @State private var previewPermissionKind: PermissionPrePromptSheet.PermissionKind?
    @State private var permissions = PermissionSnapshot()

    private enum PermissionBadge {
        case granted, notRequested, denied, unavailable

        var label: String {
            switch self {
            case .granted: "已授权"
            case .notRequested: "未申请"
            case .denied: "未授权"
            case .unavailable: "暂未开放"
            }
        }
    }

    /// Read-only TCC status queries (never prompt). Capabilities without shipped features stay "暂未开放".
    private struct PermissionSnapshot {
        var microphone: PermissionBadge = .notRequested
        var screen: PermissionBadge = .notRequested
        var accessibility: PermissionBadge = .notRequested
        var speech: PermissionBadge = .notRequested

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
            return PermissionSnapshot(
                microphone: badge(AVCaptureDevice.authorizationStatus(for: .audio)),
                screen: CGPreflightScreenCaptureAccess() ? .granted : .notRequested,
                accessibility: AXIsProcessTrusted() ? .granted : .notRequested,
                speech: speech
            )
        }
    }

    private var trustHeadline: String {
        if prefs.offlineMode {
            return "离线模式已开启，已阻断联网"
        }
        return "只在这台 Mac 上处理，内容不会离开"
    }

    private var trustSubtitle: String {
        if prefs.offlineMode {
            return "对话、语音和画面理解都在这台 Mac 上完成，已阻断全部外部网络与 iCloud 同步。"
        }
        return "对话、语音和画面理解都在这台 Mac 上完成，不会上传服务器。"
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
                Group {
                    Toggle("保存我的麦克风原声", isOn: $prefs.retainUserMicAudio)
                    Toggle("保存模型的回答原声", isOn: $prefs.retainModelVoiceAudio)
                    Toggle("保存系统共听原声", isOn: $prefs.retainSystemCoListenAudio)
                }
                .disabled(true)
            } header: {
                Text("普通通话录音留存")
            } footer: {
                Text("分轨选择暂未开放：普通通话目前会保存你和 Sideband 的声音，临时对话始终不录音。")
            }

            Section {
                permissionRow(title: "麦克风", detail: "用于实时语音通话。", status: permissions.microphone, anchor: "Privacy_Microphone", previewKind: nil)
                permissionRow(title: "屏幕与系统音频录制", detail: "用于看屏、圈注和一起听系统声音。", status: permissions.screen, anchor: "Privacy_ScreenCapture", previewKind: .screenRecording)
                permissionRow(title: "摄像头", detail: "用于实时画面识别，支持 iPhone 相机。", status: .unavailable, anchor: "Privacy_Camera", previewKind: nil)
                permissionRow(title: "语音识别", detail: "用于系统离线语音转文字。", status: permissions.speech, anchor: "Privacy_SpeechRecognition", previewKind: nil)
                permissionRow(title: "辅助功能", detail: "仅在你触发时读取普通窗口文字，自动跳过密码框。", status: permissions.accessibility, anchor: "Privacy_Accessibility", previewKind: .accessibility)
                permissionRow(title: "照片", detail: "用于找图与相册整理预览，照片不会上传。", status: .unavailable, anchor: "Privacy_Photos", previewKind: .photos)
                permissionRow(title: "日历与提醒事项", detail: "仅在你确认后创建或修改日程与待办。", status: .unavailable, anchor: "Privacy_Calendars", previewKind: .calendarReminders)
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
            } footer: {
                Text("自动遮蔽暂未开放。")
            }
            .disabled(true)

            Section("访问与联网记录") {
                LabeledContent("本机访问与联网记录") {
                    Text("暂未开放").font(.caption).foregroundStyle(.secondary)
                }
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
