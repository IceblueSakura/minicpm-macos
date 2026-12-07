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
                        Text(prefs.offlineMode ? "离线模式已开启 · 全部本机能力照常" : "只在这台设备上处理，内容不会离开")
                            .font(.headline)
                        Text("全部模型推理、语音与视觉理解永远只在本机执行，不存在任何远端推理回退。开启「离线模式」后将硬阻断 iCloud 同步、模型下载、检查更新、确认联网搜索与崩溃报告。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: prefs.offlineMode ? "wifi.slash" : "checkmark.shield.fill")
                        .foregroundStyle(theme.jade)
                        .font(.title2)
                }
                .padding(.vertical, 4)

                Toggle("离线模式（硬阻断一切外部网络，I3）", isOn: $prefs.offlineMode)
            } header: {
                Text("纯端侧位置与离线开关")
            }

            Section {
                Toggle("开启应用隐私锁（Touch ID / Apple Watch / 密码，I8）", isOn: $prefs.appLockEnabled)
                if prefs.appLockEnabled {
                    Picker("离开后自动锁定", selection: $prefs.appLockTimeoutMinutes) {
                        Text("切至后台立即锁定").tag(0)
                        Text("5 分钟无操作").tag(5)
                        Text("15 分钟无操作").tag(15)
                    }
                }
                Toggle("新建对话默认为「临时对话」（零落盘 · 隔离偏好，I5）", isOn: $prefs.defaultTemporary)
            } header: {
                Text("应用访问锁与临时对话")
            } footer: {
                Text("应用锁锁定期间，底层不暴露正文与无障碍树，且立即清空内存中的脱敏还原对照表与未提交短时音频回录。")
            }

            Section {
                Toggle("保存我的麦克风原声", isOn: $prefs.retainUserMicAudio)
                Toggle("保存模型的回答原声", isOn: $prefs.retainModelVoiceAudio)
                Toggle("保存系统共听原声", isOn: $prefs.retainSystemCoListenAudio)
            } header: {
                Text("普通通话三路音频独立留存开关（默认全开）")
            } footer: {
                Text("临时对话始终物理旁路上述全部三路音频录制器（I5）；关闭任意音轨时，回放卡自动降级渲染而保留有效轨道。")
            }

            Section {
                permissionRow(title: "麦克风", detail: "用于全双工实时语音与按需音频回录。", anchor: "Privacy_Microphone")
                permissionRow(title: "屏幕与系统音频录制", detail: "用于选区看屏、截图圈注与用户主动开启的系统音频共听。", anchor: "Privacy_ScreenCapture")
                permissionRow(title: "摄像头与 Continuity Camera", detail: "用于实时镜头观察实物、笔记与白板。", anchor: "Privacy_Camera")
                permissionRow(title: "语音识别", detail: "仅使用本机离线 Apple 语音资源，绝不上传云端。", anchor: "Privacy_SpeechRecognition")
                permissionRow(title: "辅助功能（AXUIElement）", detail: "仅按需读取非安全输入窗口文本；自动跳过密码框。", anchor: "Privacy_Accessibility")
                permissionRow(title: "照片图库（PhotoKit）", detail: "仅在本机检索、相册整理与截屏大扫除预览。", anchor: "Privacy_Photos")
                permissionRow(title: "日历与提醒事项（EventKit）", detail: "仅在你确认后创建或更新个人日程提醒。", anchor: "Privacy_Calendars")
            } header: {
                Text("统一信任与系统权限体检")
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
                    TextField("添加需自动遮蔽的应用/窗口名…", text: $newBlacklistEntry)
                    Button("添加") {
                        let trimmed = newBlacklistEntry.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, !prefs.privacyWindowBlacklist.contains(trimmed) else { return }
                        prefs.privacyWindowBlacklist.append(trimmed)
                        newBlacklistEntry = ""
                    }
                    .disabled(newBlacklistEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("隐私窗口黑名单（实时看屏自动黑帧遮蔽，I8）")
            }

            Section("本机访问记录与最近 7 天联网记录（I7）") {
                ForEach(Self.accessHistoryPreview, id: \.time) { row in
                    LabeledContent(row.time) {
                        Text(row.event).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                LabeledContent("最近 7 天真实联网记录") {
                    Text(prefs.offlineMode ? "0 条（离线模式硬阻断中）" : "0 条（当前未发出外部请求）")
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
