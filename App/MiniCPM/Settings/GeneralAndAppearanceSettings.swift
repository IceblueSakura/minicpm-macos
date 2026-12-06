import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

extension SceneID {
    var displayTitle: String {
        switch self {
        case .work: "工作"
        case .life: "生活"
        case .game: "游戏"
        case .community: "社区"
        }
    }
}

struct GeneralSettingsPage: View {
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore

    private static let shortcuts: [(key: String, label: String)] = [
        ("⌘N", "新建对话"),
        ("⌘K", "切换本机模型"),
        ("⇧⌘L", "显示或隐藏桌面伴侣浮条"),
        ("⌘I", "显示或隐藏运行详情检查器"),
        ("⌥⌘P", "打开性能监测窗"),
        ("⌘,", "打开设置")
    ]

    var body: some View {
        Form {
            Section {
                Toggle("在菜单栏保留图标", isOn: $prefs.keepInMenuBar)
            } header: {
                Text("桌面常驻")
            } footer: {
                Text("开启后，关闭主对话窗口时应用会继续留在菜单栏，随时点击或按快捷键继续通话。")
            }

            Section {
                Picker("默认应用场景", selection: $prefs.defaultScene) {
                    ForEach(SceneID.allCases) { item in
                        Text(item.displayTitle).tag(item)
                    }
                }
            } header: {
                Text("对话默认项")
            } footer: {
                Text("新对话默认使用的场景，可在对话内随时调整。")
            }

            Section {
                Toggle("显示技术信息", isOn: $store.showsTechInfo)
            } header: {
                Text("信息显示")
            } footer: {
                Text("在回答末尾、运行详情检查器和模型列表里展示推理参数名、量化规格与精确计时。")
            }

            Section("键盘快捷键") {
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
    }
}

struct AppearanceSettingsPage: View {
    @Bindable var prefs: AppPreferences

    var body: some View {
        Form {
            Section("外观") {
                Picker("外观", selection: $prefs.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("界面强调色", selection: $prefs.accentPreference) {
                    Text("跟随系统").tag(AccentPreference.system)
                    Text("跟随主题").tag(AccentPreference.theme)
                }

                Picker("回答字体", selection: $prefs.replyFont) {
                    Text("系统字体").tag(ReplyFont.system)
                    Text("更纱黑体").tag(ReplyFont.sarasa)
                    Text("思源宋体").tag(ReplyFont.notoSerif)
                }
            }

            Section("主题（纸与器）") {
                ThemeSwatchGrid(selection: $prefs.themeID)
            }
        }
        .formStyle(.grouped)
    }
}
