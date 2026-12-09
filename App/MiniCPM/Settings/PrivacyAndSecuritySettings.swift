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
                Toggle("新建对话默认使用临时对话", isOn: $prefs.defaultTemporary)
                LabeledContent("通话录音") {
                    Text("保存你和 Sideband 的声音").font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("应用隐私锁") {
                    Text("暂未开放").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("记录与锁定")
            } footer: {
                Text("临时对话不留记录、不录音；分轨录音选择暂未开放。")
            }

            Section {
                permissionRow(title: "麦克风", detail: "用于实时语音通话。", status: permissions.microphone, anchor: "Privacy_Microphone", previewKind: nil)
                permissionRow(title: "屏幕与系统音频录制", detail: "用于截取屏幕给它看。", status: permissions.screen, anchor: "Privacy_ScreenCapture", previewKind: .screenRecording)
                permissionRow(title: "摄像头", detail: "用于实时画面识别。", status: .unavailable, anchor: "Privacy_Camera", previewKind: nil)
                permissionRow(title: "语音识别", detail: "用于系统离线语音转文字。", status: permissions.speech, anchor: "Privacy_SpeechRecognition", previewKind: nil)
                permissionRow(title: "辅助功能", detail: "仅在你触发时读取普通窗口文字，自动跳过密码框。", status: permissions.accessibility, anchor: "Privacy_Accessibility", previewKind: .accessibility)
                permissionRow(title: "照片", detail: "用于找图与相册整理预览，照片不会上传。", status: .unavailable, anchor: "Privacy_Photos", previewKind: .photos)
                permissionRow(title: "日历与提醒事项", detail: "仅在你确认后创建或修改日程与待办。", status: .unavailable, anchor: "Privacy_Calendars", previewKind: .calendarReminders)
            } header: {
                Text("系统权限")
            }

            Section("审计") {
                LabeledContent("访问与联网记录") {
                    Text("暂未开放").font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("隐私窗口自动遮蔽") {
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
