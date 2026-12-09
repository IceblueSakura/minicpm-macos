import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct GeneralSettingsPage: View {
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore

    private static let shortcuts: [(scope: String, key: String, label: String)] = [
        ("全局（默认）", "⇧⌘L", "显隐状态与捕获 HUD"),
        ("应用内", "⌘N", "新建对话"),
        ("主对话窗内", "⌘K", "切换模型"),
        ("应用内", "⌥⌘P", "诊断与性能"),
        ("输入区", "⌘V", "粘贴图片 / 文档 / 视频"),
        ("应用内", "⌘,", "打开设置")
    ]

    var body: some View {
        Form {
            Section {
                Picker("界面语言", selection: $prefs.appLanguage) {
                    Text("简体中文 (zh-Hans)").tag("zh-Hans")
                    Text("English (en)").tag("en")
                }
            } header: {
                Text("语言")
            } footer: {
                Text("界面语言与模型回答语言相互独立；当前版本专注简中与英文双语。")
            }

            Section {
                Toggle("在菜单栏保留图标", isOn: $prefs.keepInMenuBar)
                Toggle("登录 Mac 时自动启动", isOn: $prefs.launchAtLogin)
            } header: {
                Text("桌面常驻与启动")
            } footer: {
                Text("关闭主窗口后留在菜单栏，随时按 ⇧⌘L 或点击菜单栏图标继续。")
            }

            Section {
                Toggle("显示技术信息", isOn: $store.showsTechInfo)
                Toggle("输入框显示对话容量圆环", isOn: $prefs.showsContextRing)
                Toggle("输入区底部显示负载细线", isOn: $prefs.showsLoadHairline)
            } header: {
                Text("界面提示")
            } footer: {
                Text("默认保持安静简洁，按需开启状态提示或技术参数。")
            }

            Section {
                ForEach(Self.shortcuts, id: \.label) { item in
                    LabeledContent {
                        Text(item.key)
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                    } label: {
                        Text(item.label)
                        Text(item.scope)
                    }
                }

                Picker("附现场捕获（全局可选）", selection: $prefs.customContextShortcut) {
                    Text("未绑定（默认）").tag("")
                    Text("⌥⌘L").tag("⌥⌘L")
                    Text("⌃⇧L").tag("⌃⇧L")
                    Text("⌥Space").tag("⌥Space")
                }
            } header: {
                Text("快捷键")
            } footer: {
                Text("仅「显隐状态与捕获 HUD」默认全局绑定 ⇧⌘L，避免与其他软件冲突。")
            }

            Section("系统快捷服务") {
                LabeledContent("选区 / 访达解释与提字") {
                    Text("暂未开放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("快速隐私脱敏") {
                    Text("暂未开放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct AppearanceSettingsPage: View {
    @Bindable var prefs: AppPreferences
    @State private var installedFamilies = FontRegistry.installedFontFamilies()

    var body: some View {
        Form {
            Section("外观与排版") {
                Picker("外观", selection: $prefs.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("回答正文字体", selection: $prefs.replyFont) {
                    ForEach(ReplyFont.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }

                if prefs.replyFont == .custom {
                    Picker("选用已安装字体", selection: $prefs.customReplyFontName) {
                        Text("未选择（回退系统无衬线）").tag("")
                        ForEach(installedFamilies, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                }
            }

            Section {
                ThemeSwatchGrid(surfaceID: $prefs.surfaceID, accentID: $prefs.accentID)
            } header: {
                Text("表面与模型强调色")
            } footer: {
                Text("系统标准控件遵循 macOS 原生强调色；4 档模型强调色仅用于模型主操作、徽章、下轨波形与偏好提示，彼此正交隔离。")
            }
        }
        .formStyle(.grouped)
    }
}
