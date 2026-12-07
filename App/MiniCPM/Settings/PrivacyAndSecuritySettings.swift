import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct PrivacyAndSecuritySettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore

    @State private var newBlacklistEntry = ""

    private static let accessHistoryPreview: [(time: String, event: String)] = [
        ("今天 10:14", "查看当前窗口结构（本机处理，用户触发）"),
        ("昨天 19:32", "执行本地隐私脱敏核对（映射表已随离开清零）")
    ]

    var body: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(prefs.offlineMode ? "离线模式已开启" : "只在这台设备上处理，内容不会离开")
                            .font(.headline)
                        Text("推理、语音与视觉均在本机运行，无远端回退。开启离线模式将阻断全部网络请求。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: prefs.offlineMode ? "wifi.slash" : "checkmark.shield.fill")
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
                Toggle("新建对话默认使用临时对话", isOn: $prefs.defaultTemporary)
            } header: {
                Text("访问锁与临时对话")
            } footer: {
                Text("锁定后立即隐藏正文并清空内存还原对照表与未提交回录音频。")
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
                permissionRow(title: "麦克风", detail: "用于实时语音与按需音频回录。", anchor: "Privacy_Microphone")
                permissionRow(title: "屏幕与系统音频录制", detail: "用于选区看屏、圈注与系统音频共听。", anchor: "Privacy_ScreenCapture")
                permissionRow(title: "摄像头与 Continuity Camera", detail: "用于实时镜头识别。", anchor: "Privacy_Camera")
                permissionRow(title: "语音识别", detail: "仅使用系统离线识别。", anchor: "Privacy_SpeechRecognition")
                permissionRow(title: "辅助功能（AXUIElement）", detail: "仅按需读取普通窗口文本，跳过密码框。", anchor: "Privacy_Accessibility")
                permissionRow(title: "照片图库（PhotoKit）", detail: "仅本机检索与截图整理预览。", anchor: "Privacy_Photos")
                permissionRow(title: "日历与提醒事项（EventKit）", detail: "仅在你确认后创建或修改日程。", anchor: "Privacy_Calendars")
            } header: {
                Text("系统权限")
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
}
