import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct PrivacyAndDataSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var confirmsClearConversations = false
    @State private var confirmsResetSettings = false

    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let onClearAllConversations: () -> Void
    let onResetAllSettings: () -> Void

    private var isResetDataBlocked: Bool {
        store.isLiveNonEnded || store.isGeneratingTurn
    }

    var body: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("只在这台设备上处理")
                            .font(.headline)
                        Text("当前版本以纯本机离线沙盒运行，未申请出站网络权限。所有语音、画面、文件与对话仅留在这台 Mac 上；联网搜索、在线备用与云备份现阶段暂未接入。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(theme.jade)
                        .font(.title2)
                }
                .padding(.vertical, 4)
            } header: {
                Text("处理位置与离线边界")
            }

            Section {
                Toggle("新对话默认为临时对话", isOn: $prefs.defaultTemporary)
                LabeledContent("当前本机对话") {
                    Text("\(store.conversations.count) 个")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("对话留存")
            } footer: {
                Text("临时对话不会写入本机历史，实时通话时也会在物理层绕过双轨录音写入器，离开或新建即彻底清除。")
            }

            Section("系统权限") {
                permissionRow(
                    title: "麦克风",
                    detail: "用于全双工实时语音采集。",
                    anchor: "Privacy_Microphone"
                )
                permissionRow(
                    title: "屏幕与系统音频录制",
                    detail: "用于看屏幕与框选截屏识别。",
                    anchor: "Privacy_ScreenCapture"
                )
                permissionRow(
                    title: "相机",
                    detail: "用于实时镜头输入。",
                    anchor: "Privacy_Camera"
                )
            }

            Section {
                Button("在访达中显示本机数据目录") {
                    revealAppSupportDirectory()
                }
                Button("清除全部本机对话与录音", role: .destructive) {
                    confirmsClearConversations = true
                }
                .foregroundStyle(isResetDataBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.cinnabar))
                .tint(theme.cinnabar)
                .disabled(isResetDataBlocked)

                Button("恢复全部默认设置", role: .destructive) {
                    confirmsResetSettings = true
                }
                .foregroundStyle(theme.cinnabar)
                .tint(theme.cinnabar)
            } header: {
                Text("数据管理")
            } footer: {
                if isResetDataBlocked {
                    Text("实时通话或生成回答进行中暂不支持清空对话记录，请先结束当前会话。")
                } else {
                    Text("清除对话会删除本机所有普通对话记录与双轨录音文件，且无法撤销。")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("清除全部本机对话与录音？", isPresented: $confirmsClearConversations, titleVisibility: .visible) {
            Button("清除全部", role: .destructive, action: onClearAllConversations)
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有已保存的对话记录与双轨通话录音都会从这台设备上永久删除，此操作不可撤销。")
        }
        .confirmationDialog("恢复全部默认设置？", isPresented: $confirmsResetSettings, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive, action: onResetAllSettings)
            Button("取消", role: .cancel) {}
        } message: {
            Text("外观、主题、默认场景、人设、运行参数以及已记住的模型目录书签都将重置为默认值。")
        }
    }

    private func permissionRow(title: String, detail: String, anchor: String) -> some View {
        LabeledContent {
            Button("打开系统设置") {
                openPrivacySettings(anchor: anchor)
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func openPrivacySettings(anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func revealAppSupportDirectory() {
        let baseDirectory = MacDesktopActions.conversationsDirectory().deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(baseDirectory)
    }
}
