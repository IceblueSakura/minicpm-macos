import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveSessionSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let workspace: MacWorkspaceController

    private static let idleOptions: [(label: String, seconds: Int)] = [
        ("5 分钟", 300),
        ("10 分钟（默认）", 600),
        ("30 分钟", 1800),
        ("不自动暂停", 0)
    ]

    private var powerSourceSummary: String {
        switch store.hardwareProfile.powerSource {
        case .acPower: "已接通电源"
        case .battery(let percent?): "电池供电（\(percent)%）"
        case .battery(nil): "电池供电"
        case .unknown: "桌面供电 / 未检测电池"
        }
    }

    private var thermalSummary: String {
        switch store.currentPressure {
        case .nominal: "温度正常"
        case .fair: "略微发热"
        case .serious: "明显发热"
        case .critical: "温度过高"
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("在场模式", selection: Binding(
                    get: { store.presenceMode },
                    set: { next in
                        applyPresenceMode(next)
                    }
                )) {
                    ForEach(PresenceMode.allCases) { mode in
                        Text(RuntimeCopy.presenceModeTitle(mode)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(store.isAppLocked || store.isScreenLocked)

                Text(RuntimeCopy.presenceModeSubtitle(store.presenceMode))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("持续倾听开口尺度", selection: $prefs.proactivityLevel) {
                    Text("克制观察（默认）").tag(ProactivityLevel.quietObserver)
                    Text("积极搭话").tag(ProactivityLevel.proactive)
                }

                Toggle("会议与通话时自动退让静音", isOn: $prefs.autoYieldOnMeetingContention)

                if store.isYieldedForAudioContention {
                    Label(
                        RuntimeCopy.stepDownMessage(.audioContention(source: store.audioContentionSource)),
                        systemImage: "phone.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(theme.amber)
                }

                LabeledContent("当前供电与温控状态") {
                    Text("\(powerSourceSummary) · \(thermalSummary)")
                        .font(.caption)
                        .foregroundStyle(store.currentPressure == .nominal ? Color.secondary : theme.amber)
                }

                if let reason = store.stepDownReason {
                    HStack(spacing: 8) {
                        Text(RuntimeCopy.stepDownMessage(reason))
                            .font(.caption)
                            .foregroundStyle(reason.isSafetyHardBrake ? theme.cinnabar : theme.amber)
                        Spacer()
                        if store.pendingAmbientReturnPrompt != nil {
                            Button("回到持续倾听") {
                                try? workspace.confirmReturnToContinuousAmbient()
                                companion.noteExplicitPresenceModeChange(.continuousAmbient)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else if store.requiresManualPresenceResume {
                            Button("手动恢复") {
                                Task { try? await store.confirmResumePresenceAfterHardBrake() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                LabeledContent("通用按住说话（Push-to-Talk）") {
                    Text("默认未绑定（防快捷键冲突）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("实时与在场")
            } footer: {
                Text("在「持续倾听」下，离电或发热时会自动平滑降档以兼顾续航与温控，时间提醒始终在线；接通电源并降温后可一键回到持续倾听。通用「按住说话」可在任意档位（含静默待命）下临时按住采麦、松开停采。")
            }

            Section {
                Picker("专注通话倾听方式", selection: $prefs.liveListenMode) {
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
                Text("专注通话")
            } footer: {
                Text("通话中也可以在「更多」里切换。麦克风和扬声器跟随系统默认设备；耳机拔出、锁屏或温度过高时会立即硬暂停并需手动恢复（L2/L3）。")
            }

            Section {
                Picker("专注通话无语音自动暂停", selection: Binding(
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

                Toggle("实时与持续倾听期间保持屏幕常亮", isOn: $prefs.preventDisplaySleepDuringLive)
                Toggle("后台持续倾听或通话时自动浮现伴侣浮条", isOn: $prefs.autoShowCompanionInBackground)
            } header: {
                Text("暂停与伴侣浮条")
            } footer: {
                Text("自动暂停仅作用于主动发起的专注通话（前 30 秒提示，暂停后需手动继续）；插电「持续倾听」常驻态不受 10 分钟静默暂停限制。")
            }
        }
        .formStyle(.grouped)
        .onChange(of: prefs.autoYieldOnMeetingContention) { _, enabled in
            workspace.syncAutoYieldOnContention(enabled)
        }
    }

    private func applyPresenceMode(_ mode: PresenceMode) {
        if mode != .continuousAmbient, store.isLiveNonEnded, store.liveSessionKind == .ambientListening {
            Task {
                await store.endLiveSession()
                store.setPresenceMode(mode)
                companion.noteExplicitPresenceModeChange(mode)
            }
            return
        }
        store.setPresenceMode(mode)
        companion.noteExplicitPresenceModeChange(mode)
        if mode == .continuousAmbient,
           store.isModelLoaded,
           !store.isLiveNonEnded,
           !store.isGeneratingTurn,
           store.capabilities.allows(.liveVoice) {
            Task { try? await store.startAmbientListeningSession() }
        }
    }
}
