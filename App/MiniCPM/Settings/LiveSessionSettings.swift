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
                    Text("跟随系统默认（VoiceProcessingIO AEC）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("音频输出") {
                    Text("跟随系统默认（耳机拔出自动暂停）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("视频来源") {
                    Text("内置摄像头 · Continuity Camera [待实测]")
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
                Text("打断与节奏")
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
                Toggle("主窗后台时自动显示桌面伴侣", isOn: $prefs.autoShowCompanionInBackground)
                Button(companion.isVisible ? "隐藏桌面伴侣" : "显示桌面伴侣 (⇧⌘L)", action: onToggleCompanion)
            } header: {
                Text("暂停与伴侣浮条")
            } footer: {
                Text("闲置到时前 30 秒提示，暂停后需手动恢复。")
            }

            Section {
                Picker("默认共听来源", selection: $prefs.systemAudioCoListenMode) {
                    Text("指定应用音频").tag("app")
                    Text("系统输出（排除自身）").tag("systemExcludingSelf")
                }
            } header: {
                Text("系统音频共听（待实测）")
            } footer: {
                Text("仅在实时会话中主动点击后开启，不会后台监听。")
            }

            Section {
                Toggle("开启短时纯内存音频回录（待实测）", isOn: $prefs.rollingReplayEnabled)

                if prefs.rollingReplayEnabled {
                    Text("仅在内存中循环暂存最近 \(prefs.rollingReplayWindowSec) 秒声音，不写盘；待命时常亮提示灯，进入实时通话自动移交采集权。")
                        .font(.caption)
                        .foregroundStyle(theme.amber)

                    Toggle("录制应用 / 系统播放声音（默认）", isOn: $prefs.rollingReplaySystemAudio)
                        .onChange(of: prefs.rollingReplaySystemAudio) { _, next in
                            if !next && !prefs.rollingReplayMic { prefs.rollingReplayEnabled = false }
                        }
                    Toggle("同时包含麦克风（需单独开启）", isOn: $prefs.rollingReplayMic)
                        .onChange(of: prefs.rollingReplayMic) { _, next in
                            if !next && !prefs.rollingReplaySystemAudio { prefs.rollingReplayEnabled = false }
                        }

                    Picker("缓冲窗口", selection: $prefs.rollingReplayWindowSec) {
                        Text("15 秒").tag(15)
                        Text("30 秒（默认）").tag(30)
                        Text("60 秒").tag(60)
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text("短时音频回录（默认关闭）")
            } footer: {
                Text("未经主动提问不写盘、不送模；锁屏、来电或退出即清空。")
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
