import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct GeneralSettingsPage: View {
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore

    private static let shortcuts: [(scope: String, key: String, label: String)] = [
        ("全局（唯一默认绑定）", "⇧⌘L", "干净唤起桌面伴侣浮条（零自动抓屏/读剪贴板）"),
        ("全局（默认未绑定）", "未绑定", "附现场唤起伴侣浮条 / 触发短时音频回录提问"),
        ("窗内", "⌘N", "新建空白普通对话"),
        ("窗内 / 浮条", "⌘K", "快速模型切换面板"),
        ("应用内", "⌥⌘P", "打开或置前独立诊断与性能窗"),
        ("输入区", "⌘V", "粘贴图片 / PDF / 本地视频"),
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
                Toggle("登录 Mac 时自启动（SMAppService · 待接入）", isOn: $prefs.launchAtLogin)
            } header: {
                Text("桌面常驻与启动")
            } footer: {
                Text("关闭主对话窗时留在菜单栏，随时按 ⇧⌘L 或点击菜单栏图标继续。")
            }

            Section {
                Toggle("显示技术信息", isOn: $store.showsTechInfo)
            } header: {
                Text("信息显示")
            } footer: {
                Text("开启时在回答末尾、独立诊断窗与模型列表显示底层参数名、量化规格与精确计时。")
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
            } header: {
                Text("防冲突快捷键体系")
            } footer: {
                Text("为避让常用 Mac 效率软件，全局仅「干净唤起伴侣浮条」默认分配 ⇧⌘L，其余全局触发均保持未绑定。")
            }

            Section("系统右键快捷服务（NSServices / 访达 Quick Actions · 待实测）") {
                LabeledContent("选区 / 访达本机解释与 OCR 提字") {
                    Text("待打包注册")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("独立轻浮窗本地隐私脱敏") {
                    Text("待打包注册")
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

                Picker("界面强调色", selection: $prefs.accentPreference) {
                    Text("跟随系统").tag(AccentPreference.system)
                    Text("跟随主题").tag(AccentPreference.theme)
                }

                Picker("回答正文字体", selection: $prefs.replyFont) {
                    ForEach(ReplyFont.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }

                if prefs.replyFont == .custom {
                    Picker("选用本机字体", selection: $prefs.customReplyFontName) {
                        Text("未选择（回退系统无衬线）").tag("")
                        ForEach(installedFamilies, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                }
            }

            Section("主题（纸与器）") {
                ThemeSwatchGrid(selection: $prefs.themeID)
            }
        }
        .formStyle(.grouped)
    }
}
