import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct GeneralSettingsPage: View {
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore

    private static let shortcuts: [(scope: String, key: String, label: String)] = [
        ("全局（默认）", "⇧⌘L", "唤起桌面伴侣"),
        ("窗内", "⌘N", "新建对话"),
        ("窗内 / 浮条", "⌘K", "切换模型"),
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
                Toggle("登录 Mac 时自启动（SMAppService · 待接入）", isOn: $prefs.launchAtLogin)
            } header: {
                Text("桌面常驻与启动")
            } footer: {
                Text("关闭主对话窗时留在菜单栏，随时按 ⇧⌘L 或点击菜单栏图标继续。")
            }

            Section {
                Toggle("显示技术信息", isOn: $store.showsTechInfo)
                Toggle("输入框显示上下文占用小圆环（Codex 风格）", isOn: $prefs.showsContextRing)
                Toggle("输入框底部显示极细负载色线", isOn: $prefs.showsLoadHairline)
            } header: {
                Text("信息显示与微提示")
            } footer: {
                Text("默认主界面不显示跳动数字；两项轻量状态提示均默认关闭，按需独立开启。")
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

                Picker("附现场唤起 HUD（全局可选）", selection: $prefs.customContextShortcut) {
                    Text("未绑定（默认）").tag("")
                    Text("⌥⌘L").tag("⌥⌘L")
                    Text("⌃⇧L").tag("⌃⇧L")
                    Text("⌥Space").tag("⌥Space")
                }
            } header: {
                Text("防冲突快捷键体系")
            } footer: {
                Text("仅「唤起桌面伴侣」默认全局绑定 ⇧⌘L；其余全局快捷键默认留空，避免与其他软件冲突。")
            }

            Section("系统快捷服务（待实测）") {
                LabeledContent("选区 / 访达解释与 OCR 提字") {
                    Text("待打包")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("独立浮窗隐私脱敏") {
                    Text("待打包")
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

            Section("表面与模型强调色") {
                ThemeSwatchGrid(surfaceID: $prefs.surfaceID, accentID: $prefs.accentID)
            }
        }
        .formStyle(.grouped)
    }
}
