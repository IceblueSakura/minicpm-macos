import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import ServiceManagement
import SwiftUI

struct GeneralSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginError: String?
    @AppStorage(GenerationSwitchGuard.skipConfirmationKey) private var skipsStopGenerationConfirmation = false
    @Environment(\.companionHotKey) private var hotKeys

    private var companionKeys: String {
        (hotKeys?.combo ?? .companionDefault).displayString
    }

    /// In-window app shortcuts, read-only; standard macOS ones (⌘V, ⌘,) are not repeated here.
    private var shortcuts: [(key: String, label: LocalizedStringResource)] {
        [
            ("⌘N", "新建对话"),
            ("⌘K", "手动选择模型"),
            ("⌥⌘P", "诊断与性能")
        ]
    }

    var body: some View {
        Form {
            Section {
                Picker("界面语言", selection: $prefs.appLanguage) {
                    ForEach(AppInterfaceLanguage.allCases) { language in
                        Text(language.nativeDisplayName).tag(language)
                    }
                }
            } header: {
                Text("语言")
            } footer: {
                Text("界面语言会立即生效，与模型的回答语言分开设置。")
            }

            Section {
                Toggle("在菜单栏保留图标", isOn: $prefs.keepInMenuBar)
                Toggle("登录 Mac 时自动启动", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
            } header: {
                Text("桌面常驻与启动")
            } footer: {
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                } else {
                    Text("关闭主窗口后 Sidelamp 仍留在菜单栏保持在场与提醒，随时按 \(companionKeys) 或点击菜单栏图标继续。")
                }
            }

            Section {
                Toggle("对话容量圆环", isOn: $prefs.showsContextRing)
                Toggle("切换对话前确认停止生成", isOn: Binding(
                    get: { !skipsStopGenerationConfirmation },
                    set: { skipsStopGenerationConfirmation = !$0 }
                ))
            } header: {
                Text("界面提示")
            } footer: {
                Text("默认保持安静。容量圆环显示在输入框里；负载随时可在工具栏右侧的仪表图标查看。")
            }

            Section {
                if let hotKeys {
                    LabeledContent("显示或隐藏伴侣浮条（全局）") {
                        HotKeyRecorderButton(center: hotKeys)
                    }
                }
                ForEach(shortcuts, id: \.key) { item in
                    LabeledContent {
                        Text(item.key)
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                    } label: {
                        Text(item.label)
                    }
                }
            } header: {
                Text("快捷键")
            } footer: {
                if let error = hotKeys?.registrationError {
                    Text(error).foregroundStyle(theme.amber)
                } else {
                    Text("全局只绑定这一组快捷键，点按可改；其余为窗口内快捷键。")
                }
            }

            Section {
                Toggle("开发者模式", isOn: $store.isDeveloperMode)
            } footer: {
                Text("显示模型名、运行读数与技术旁注，并开放从本地目录导入模型。")
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            launchAtLoginError = AppLS("无法更改登录启动：\(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        prefs.launchAtLogin = launchAtLogin
    }
}

struct AppearanceSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    @State private var installedFamilies = FontRegistry.installedFontFamilies()

    private var isXuanSelected: Bool { prefs.surfaceID == "xuan" }

    var body: some View {
        Form {
            Section("外观与排版") {
                Picker("外观", selection: $prefs.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.localizedLabel).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("回答正文字体", selection: $prefs.replyFont) {
                    ForEach(ReplyFont.allCases) { item in
                        Text(item.localizedLabel).tag(item)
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
                LabeledContent {
                    if isXuanSelected {
                        Text("已启用")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.jade)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(theme.jadeSoft, in: .capsule)
                    } else {
                        Button("切换为暖纸（宣纸）") {
                            prefs.surfaceID = "xuan"
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } label: {
                    Text("首推暖色阅读：暖纸（宣纸）")
                    Text("默认使用「原生」与 macOS 侧栏零色温断层；长时间阅读与夜晚陪伴推荐切换暖米纸面 / 暖深棕炭底。")
                }

                ThemeSwatchGrid(surfaceID: $prefs.surfaceID, accentID: $prefs.accentID)
            } header: {
                Text("表面与模型强调色")
            } footer: {
                Text("强调色只用于 Sidelamp 自己的主要按钮和波形，系统控件仍跟随 macOS 强调色。")
            }
        }
        .formStyle(.grouped)
    }
}
