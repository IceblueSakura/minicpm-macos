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
            Section("音频与摄像头设备") {
                LabeledContent("音频输入（麦克风）") {
                    Text("跟随系统默认（VoiceProcessingIO AEC）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("音频输出") {
                    Text("跟随系统默认（耳机切外放自动暂停 L3）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("视频画面来源") {
                    Text("Mac 内置摄像头 · iPhone Continuity Camera [待实测]")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("打断方式", selection: $prefs.interruptionMode) {
                    Text("手动打断 / 先听我说（稳健）").tag("manual")
                    Text("支持自动语音插话（随模型能力与因果回滚启用）").tag("auto")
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
                Text("打断策略与开局节奏")
            }

            Section {
                Picker("长时间没说话自动暂停", selection: Binding(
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

                Toggle("实时通话期间保持屏幕常亮", isOn: $prefs.preventDisplaySleepDuringLive)
                Toggle("主窗不在前台时自动浮出伴侣胶囊", isOn: $prefs.autoShowCompanionInBackground)
                Button(companion.isVisible ? "隐藏桌面伴侣浮条" : "显示桌面伴侣浮条 (⇧⌘L)", action: onToggleCompanion)
            } header: {
                Text("暂停、能耗与伴侣浮条跟随")
            } footer: {
                Text("长闲置到时前 30 秒会提示，进入正式暂停后需手动点继续恢复（L2）。")
            }

            Section {
                Picker("默认共听来源", selection: $prefs.systemAudioCoListenMode) {
                    Text("优先指定应用音频").tag("app")
                    Text("系统全部输出（自动排除 Sideband 自身防回环）").tag("systemExcludingSelf")
                }
            } header: {
                Text("用户主动发起的系统音频共听（[待实测]）")
            } footer: {
                Text("系统音频共听仅在实时会话中由你主动点击开启后生效，绝不后台静默监听。")
            }

            Section {
                Toggle("开启短时纯内存音频回录（类 Instant Replay · [待实测]）", isOn: $prefs.rollingReplayEnabled)

                if prefs.rollingReplayEnabled {
                    Text("开启后会在内存中循环暂存最近 \(prefs.rollingReplayWindowSec) 秒声音，不写硬盘；待命期间系统状态栏与伴侣浮条会持续亮起朱砂隐私提示灯，且进入任何未结束实时通话时会自动挂起移交采集权。")
                        .font(.caption)
                        .foregroundStyle(theme.amber)

                    Toggle("录制指定应用 / 系统播放声音（默认）", isOn: $prefs.rollingReplaySystemAudio)
                        .onChange(of: prefs.rollingReplaySystemAudio) { _, next in
                            if !next && !prefs.rollingReplayMic { prefs.rollingReplayEnabled = false }
                        }
                    Toggle("同时包含我的麦克风（需单独开启）", isOn: $prefs.rollingReplayMic)
                        .onChange(of: prefs.rollingReplayMic) { _, next in
                            if !next && !prefs.rollingReplaySystemAudio { prefs.rollingReplayEnabled = false }
                        }

                    Picker("环形缓冲窗口", selection: $prefs.rollingReplayWindowSec) {
                        Text("15 秒").tag(15)
                        Text("30 秒（默认）").tag(30)
                        Text("60 秒").tag(60)
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text("短时纯内存音频回录（默认彻底关闭）")
            } footer: {
                Text("未经主动触发提问绝不写盘、绝不送模；锁屏、来电、进入应用锁或退出立即清空。")
            }

            Section {
                Picker("主动提醒冷却预算", selection: $prefs.proactiveCooldownSeconds) {
                    Text("克制 · 45 秒（默认）").tag(45)
                    Text("积极 · 12 秒").tag(12)
                    Text("关闭主动提醒").tag(0)
                }
            } header: {
                Text("主动提醒（严格尊重 macOS 专注模式）")
            }

            Section("不可绕过的硬件安全护栏") {
                LabeledContent("耳机拔出或切至外放") {
                    Text("先暂停采集再等待“外放继续”确认（L3）").foregroundStyle(.secondary)
                }
                LabeledContent("锁屏、来电、息屏或临界过热") {
                    Text("立即停采暂停，恢复必须人工点击（L2）").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
