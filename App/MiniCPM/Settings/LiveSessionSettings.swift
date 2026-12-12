import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMMacMedia
import SwiftUI

struct LiveSessionSettingsPage: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let workspace: MacWorkspaceController

    @State private var cameraDevices: [MediaDeviceDescriptor] = []
    @State private var defaultInputName = AppLS("跟随系统默认")
    @State private var defaultOutputName = AppLS("跟随系统默认")
    @State private var presenceSensingError: String?

    private static let idleOptions: [(label: String, seconds: Int)] = [
        (AppLS("5 分钟"), 300),
        (AppLS("10 分钟（默认）"), 600),
        (AppLS("30 分钟"), 1800),
        (AppLS("不自动暂停"), 0)
    ]

    private var powerSourceSummary: String {
        switch store.hardwareProfile.powerSource {
        case .acPower: AppLS("已接通电源")
        case .battery(let percent?): AppLS("电池供电（\(percent)%）")
        case .battery(nil): AppLS("电池供电")
        case .unknown: AppLS("桌面供电 / 未检测电池")
        }
    }

    private var thermalSummary: String {
        switch store.currentPressure {
        case .nominal: AppLS("温度正常")
        case .fair: AppLS("略微发热")
        case .serious: AppLS("明显发热")
        case .critical: AppLS("温度过高")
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

                Text(prefs.proactivityLevel == .proactive
                     ? AppLS("会按「声音与人设」中的「可以主动开口的情况」寻找时机简短开口，并遵守冷却与专注模式。")
                     : AppLS("只在你明确对它说话、到点提醒或对话窗口内开口；关注说明仅用于理解语境。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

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
                Toggle("桌前感知（摄像头）", isOn: Binding(
                    get: { store.presenceSensingEnabled },
                    set: { enabled in
                        presenceSensingError = nil
                        do {
                            try store.setPresenceSensingEnabled(enabled, deviceUniqueID: prefs.preferredCameraDeviceID)
                            prefs.presenceSensingEnabled = store.presenceSensingEnabled
                        } catch {
                            prefs.presenceSensingEnabled = store.presenceSensingEnabled
                            presenceSensingError = error.localizedDescription
                        }
                    }
                ))
                .disabled(store.isAppLocked || store.isScreenLocked || store.currentPressure == .critical)

                if store.presenceSensingEnabled {
                    LabeledContent("当前桌前状态") {
                        HStack(spacing: 6) {
                            if store.hardwareCapture.cameraSending {
                                StatusDot(theme.cinnabar)
                            }
                            Text(deskStatusSummary)
                                .font(.caption)
                                .foregroundStyle(store.deskPresence.isAway ? theme.jade : .secondary)
                        }
                    }
                }

                if let error = presenceSensingError {
                    HStack(spacing: 8) {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(theme.amber)
                        Spacer()
                        Button("系统设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Picker("摄像头", selection: Binding(
                    get: { prefs.preferredCameraDeviceID },
                    set: { next in
                        prefs.preferredCameraDeviceID = next
                        presenceSensingError = nil
                        do {
                            try store.selectCameraDevice(next)
                        } catch {
                            presenceSensingError = error.localizedDescription
                        }
                    }
                )) {
                    Text("跟随系统默认").tag("")
                    ForEach(cameraDevices) { device in
                        Text(device.isDefault ? AppLS("\(device.name)（默认）") : device.name).tag(device.id)
                    }
                }

                LabeledContent("麦克风") {
                    Text("\(defaultInputName) · 跟随系统默认")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LabeledContent("扬声器") {
                    Text("\(defaultOutputName) · 跟随系统默认")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("桌前感知与设备")
            } footer: {
                Text("开启后，它会通过摄像头判断你是否在桌前，并在持续倾听时看到画面。画面只在这台 Mac 上处理，不保存；开启期间会显示摄像头采集提示。锁屏、会议退让或过热保护时会自动停止采集。")
            }

            Section {
                Picker("倾听方式", selection: $prefs.liveListenMode) {
                    Text(RuntimeCopy.liveListenModeTitle(pushToTalk: false)).tag("freeTalk")
                    Text(RuntimeCopy.liveListenModeTitle(pushToTalk: true)).tag("pushToListen")
                }

                let unitLabel = store.isDeveloperMode ? AppLS("单元") : AppLS("秒")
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
                Text("实时会话")
            } footer: {
                Text("通话中也可以在「更多」里切换。麦克风和扬声器跟随系统默认设备；耳机拔出、锁屏或设备过热时会立即暂停并需要手动恢复。")
            }

            Section {
                Picker("实时会话无语音自动暂停", selection: Binding(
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
                Text("自动暂停仅作用于主动发起的实时会话（前 30 秒提示，暂停后需手动继续）；插电「持续倾听」常驻态不受 10 分钟静默暂停限制。")
            }
        }
        .formStyle(.grouped)
        .task { refreshDevices() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshDevices()
        }
        .onChange(of: prefs.autoYieldOnMeetingContention) { _, enabled in
            workspace.syncAutoYieldOnContention(enabled)
        }
    }

    private var deskStatusSummary: String {
        if store.deskPresence.isAway {
            return AppLS("离开桌前（回到桌前自动恢复）")
        }
        switch store.faceOrientation {
        case .facingScreen: return AppLS("在桌前 · 面向屏幕")
        case .turnedAway: return AppLS("在桌前 · 未面向屏幕")
        case .unknown: return store.hardwareCapture.cameraSending ? AppLS("在桌前 · 感知中") : AppLS("已暂停感知")
        }
    }

    private func refreshDevices() {
        cameraDevices = MediaDeviceCatalog.cameraDevices()
        defaultInputName = MediaDeviceCatalog.audioInputDevices().first(where: \.isDefault)?.name ?? AppLS("系统默认")
        let output = CoreAudioRouteInspector.currentDefaultOutput()
        defaultOutputName = output.name == "Unknown" ? AppLS("系统默认") : output.name
    }

    private func applyPresenceMode(_ mode: PresenceMode) {
        workspace.selectPresenceMode(mode, companion: companion)
    }
}
