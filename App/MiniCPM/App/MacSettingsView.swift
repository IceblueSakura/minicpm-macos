import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct MacSettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case appearance = "外观与主题"
        case general = "通用"
        var id: String { rawValue }
    }

    @State private var page: Page = .appearance
    @Bindable var prefs: AppPreferences
    @Bindable var store: DuplexSessionStore

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $page) { item in
                Text(item.rawValue).tag(item)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Form {
                switch page {
                case .appearance:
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
                case .general:
                    Section("桌面常驻与信息显示") {
                        Toggle("在菜单栏保留图标", isOn: $prefs.keepInMenuBar)
                        Toggle("显示技术信息", isOn: $store.showsTechInfo)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 680, height: 460)
    }
}
