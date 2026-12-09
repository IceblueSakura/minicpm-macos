import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import ServiceManagement
import SwiftUI

struct GeneralSettingsPage: View {
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginError: String?

    /// App-specific shortcuts only; standard macOS ones (⌘V, ⌘,) are not repeated here.
    private static let shortcuts: [(key: String, label: String)] = [
        ("⇧⌘L", "显示或隐藏伴侣浮条（全局）"),
        ("⌘N", "新建对话"),
        ("⌘K", "手动选择模型"),
        ("⌥⌘P", "诊断与性能")
    ]

    var body: some View {
        Form {
            Section {
                Toggle("在菜单栏保留图标", isOn: $prefs.keepInMenuBar)
                Toggle("登录 Mac 时自动启动", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
            } header: {
                Text("桌面常驻与启动")
            } footer: {
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                } else {
                    Text("关闭主窗口后留在菜单栏，随时按 ⇧⌘L 或点击菜单栏图标继续。")
                }
            }

            Section {
                Toggle("显示技术信息", isOn: $store.showsTechInfo)
                Toggle("对话容量圆环", isOn: $prefs.showsContextRing)
                Toggle("负载细线", isOn: $prefs.showsLoadHairline)
            } header: {
                Text("界面提示")
            } footer: {
                Text("默认保持安静。技术信息显示模型名与运行数据；容量圆环和负载细线显示在输入框里。")
            }

            Section("快捷键") {
                ForEach(Self.shortcuts, id: \.key) { item in
                    LabeledContent(item.label) {
                        Text(item.key)
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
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
            launchAtLoginError = "无法更改登录启动：\(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        prefs.launchAtLogin = launchAtLogin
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
                Text("强调色只用于 Sideband 自己的主要按钮和波形，系统控件仍跟随 macOS 强调色。")
            }
        }
        .formStyle(.grouped)
    }
}
