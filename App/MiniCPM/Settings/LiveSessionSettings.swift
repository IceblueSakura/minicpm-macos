import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveSessionSettingsPage: View {
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore

    private static let idleOptions: [(label: String, seconds: Int)] = [
        ("5 分钟", 300),
        ("10 分钟（默认）", 600),
        ("30 分钟", 1800),
        ("不自动暂停", 0)
    ]

    var body: some View {
        Form {
            Section {
                Picker("倾听方式", selection: $prefs.liveListenMode) {
                    Text("自由对话（一直在听）").tag("freeTalk")
                    Text("按键倾听（按住才听）").tag("pushToListen")
                }

                let unitLabel = store.showsTechInfo ? "单元" : "秒"
                LabeledContent("开局先听") {
                    HStack(spacing: 8) {
                        Text("\(store.params.startupListenUnits) \(unitLabel)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper("", value: Binding(
                            get: { store.params.startupListenUnits },
                            set: { next in store.updateTuningParams { $0.startupListenUnits = next } }
                        ), in: 0...10)
                        .labelsHidden()
                        .accessibilityLabel("开局先听")
                    }
                }
            } header: {
                Text("倾听")
            } footer: {
                Text("通话中也可以在「更多」里切换。麦克风和扬声器跟随系统默认设备；耳机拔出、锁屏或过热时会自动暂停。")
            }

            Section {
                Picker("无语音自动暂停", selection: Binding(
                    get: { store.idleTimeoutSeconds ?? 0 },
                    set: { raw in
                        let resolved: Int? = raw > 0 ? raw : nil
                        store.idleTimeoutSeconds = resolved
                        prefs.idleTimeoutSeconds = resolved
                    }
                )) {
                    ForEach(Self.idleOptions, id: \.seconds) { option in
                        Text(option.label).tag(option.seconds)
                    }
                }

                Toggle("实时通话保持屏幕常亮", isOn: $prefs.preventDisplaySleepDuringLive)
                Toggle("主窗在后台时自动显示伴侣浮条", isOn: $prefs.autoShowCompanionInBackground)
            } header: {
                Text("暂停与伴侣浮条")
            } footer: {
                Text("自动暂停前 30 秒会提示，暂停后需手动继续。")
            }
        }
        .formStyle(.grouped)
    }
}
