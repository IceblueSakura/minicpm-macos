import MiniCPMDuplexCore
import SwiftUI

struct LiveSessionSettingsPage: View {
    @Bindable var prefs: AppPreferences
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let lifecycleMonitor: MacSystemLifecycleMonitor
    let onToggleCompanion: () -> Void

    private static let idleOptions: [(label: String, seconds: Int)] = [
        ("3 分钟", 180),
        ("5 分钟", 300),
        ("10 分钟（默认）", 600),
        ("15 分钟", 900),
        ("不自动暂停", 0)
    ]

    var body: some View {
        Form {
            Section {
                Toggle("主窗不在前台时自动浮出伴侣胶囊", isOn: $prefs.autoShowCompanionInBackground)
                Button(companion.isVisible ? "隐藏桌面伴侣浮条" : "显示桌面伴侣浮条", action: onToggleCompanion)
            } header: {
                Text("桌面伴侣浮条")
            } footer: {
                Text("主窗位于前台时不重复弹窗；切走、最小化或关闭主窗且正在通话时自动浮出胶囊（⇧⌘L 可随时固定或收起）。")
            }

            Section {
                Picker("空闲自动暂停", selection: Binding(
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
            } header: {
                Text("自动暂停与节能")
            } footer: {
                Text("长时间无人说话时自动暂停音频采集以节省电量与算力，暂停后需由你手动点击恢复。")
            }

            Section {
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
                Text("开局节奏")
            } footer: {
                Text("控制会话开始时先专注倾听的时长；修改后在下次开始实时会话时生效。")
            }

            Section("内置安全护栏") {
                LabeledContent("耳机拔出或切至外放") {
                    Text("自动暂停采集")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("锁屏、息屏或系统中断") {
                    Text("自动暂停，恢复需手动点击")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
