import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveSessionSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let lifecycleMonitor: MacSystemLifecycleMonitor
    let onToggleCompanion: () -> Void

    private static let idleOptions: [(label: String, seconds: Int)] = [
        ("5 分钟", 300),
        ("10 分钟（默认）", 600),
        ("30 分钟", 1800),
        ("不自动暂停", 0)
    ]

    var body: some View {
        Form {
            Section("音频与摄像头") {
                LabeledContent("音频输入（麦克风）") {
                    Text("跟随系统默认（自动消除回声）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("音频输出") {
                    Text("跟随系统默认（耳机拔出自动暂停）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("视频来源") {
                    Text("内置摄像头 · iPhone 连续互通相机")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("倾听模式", selection: $prefs.liveListenMode) {
                    Text("自由对话（持续收听）").tag("freeTalk")
                    Text("按键倾听（不听时也会说）").tag("pushToListen")
                }

                Picker("打断方式", selection: $prefs.interruptionMode) {
                    Text("手动打断 / 先听我说（稳健）").tag("manual")
                    Text("允许随时插话（边说边打断）").tag("auto")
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
                Text("倾听模式与打断")
            } footer: {
                Text("按键倾听只在按下按键时听你说，松开后它仍会继续说完；自由对话全程连续收听。")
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
                Toggle("主窗后台时自动显示状态与捕获 HUD", isOn: $prefs.autoShowCompanionInBackground)
                Button(companion.isVisible ? "隐藏状态与捕获 HUD" : "显示状态与捕获 HUD (⇧⌘L)", action: onToggleCompanion)
            } header: {
                Text("暂停与伴侣浮条")
            } footer: {
                Text("闲置到时前 30 秒提示，暂停后需手动恢复。")
            }

            Section {
                Picker("默认收听来源", selection: $prefs.systemAudioCoListenMode) {
                    Text("指定应用声音").tag("app")
                    Text("系统全部声音（排除 Sideband）").tag("systemExcludingSelf")
                }
            } header: {
                Text("一起听系统声音")
            } footer: {
                Text("仅在实时通话中主动开启，不会后台监听。")
            }

            Section {
                Picker("主动提醒冷却", selection: $prefs.proactiveCooldownSeconds) {
                    Text("克制 · 45 秒（默认）").tag(45)
                    Text("积极 · 12 秒").tag(12)
                    Text("关闭").tag(0)
                }
            } header: {
                Text("主动提醒（遵循系统专注模式）")
            }

            Section("硬件护栏") {
                LabeledContent("耳机拔出或切至外放") {
                    Text("先暂停，确认后继续外放").foregroundStyle(.secondary)
                }
                LabeledContent("锁屏、来电、息屏或过热") {
                    Text("立即停采并暂停，需手动恢复").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
