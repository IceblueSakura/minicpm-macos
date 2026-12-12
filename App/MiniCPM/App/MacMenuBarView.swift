import AppKit
import MiniCPMDesign
import MiniCPMDuplexCore
import MiniCPMDuplexUI
import SwiftUI

struct MacMenuBarView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.generationSwitchGuard) private var switchGuard
    @Environment(\.companionHotKey) private var hotKeys
    let store: DuplexSessionStore
    let companion: MacCompanionPanelController
    let prefs: AppPreferences
    let workspace: MacWorkspaceController

    private var statusSummary: String {
        if store.deskPresence.isAway {
            return AppLS("离开桌前")
        }
        if store.hardwareCapture.isAnyCapturing {
            if !store.hardwareCapture.micCapturing && store.hardwareCapture.cameraSending {
                return AppLS("桌前感知中")
            }
            return store.liveSessionKind == .ambientListening ? AppLS("持续倾听中") : AppLS("实时通话中")
        }
        if store.isYieldedForAudioContention {
            return AppLS("会议退让中")
        }
        if store.isModelLoaded {
            return RuntimeCopy.presenceModeTitle(store.presenceMode)
        }
        return RuntimeCopy.readiness(store.bundleState)
    }

    private var isMutedNow: Bool {
        if store.isLiveNonEnded {
            return !store.micOn
        }
        return store.presenceMode != .continuousAmbient || !store.hardwareCapture.micCapturing
    }

    private func memorySize(_ bytes: UInt64) -> String {
        let mib = Double(bytes) / (1024 * 1024)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return mib >= 1024 ? "\((mib / 1024).formatted(format)) GiB" : "\(mib.formatted(format)) MiB"
    }

    private func navigate(_ action: @escaping @MainActor () -> Void) {
        if let switchGuard { switchGuard.perform(action) } else { action() }
    }

    var body: some View {
        ControlWidthVStack(spacing: 4) {
            header
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .drivesStackWidth()

            presenceControls
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .drivesStackWidth()

            if let prompt = store.pendingAmbientReturnPrompt {
                ambientReturnBanner(prompt)
                    .padding(.horizontal, 6)
            } else if store.requiresManualPresenceResume, let reason = store.stepDownReason {
                hardBrakeResumeBanner(reason)
                    .padding(.horizontal, 6)
            } else if store.isYieldedForAudioContention {
                Text(RuntimeCopy.stepDownMessage(.audioContention(source: store.audioContentionSource)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }

            if let reminder = store.reminders.nextUpcomingReminder {
                Divider().padding(.vertical, 2)
                if store.isAppLocked || store.isScreenLocked {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("已锁定，解锁后查看提醒")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
                    .padding(.horizontal, 6)
                } else {
                    nextReminderCard(reminder)
                        .padding(.horizontal, 6)
                        .drivesStackWidth()
                }
            }

            Divider().padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 2) {
                row(
                    companion.isVisible ? LocalizedStringKey("隐藏伴侣浮条") : LocalizedStringKey("显示伴侣浮条"),
                    systemImage: "capsule",
                    shortcut: hotKeys?.combo.displayString
                ) {
                    configureCompanion()
                    companion.toggle()
                }

                row("打开主对话窗", systemImage: "macwindow") {
                    openMainWindow()
                }

                row("新建对话", systemImage: "square.and.pencil", shortcut: "⌘N") {
                    // The stop-and-switch confirmation shows on the main window, so open it first.
                    openMainWindow()
                    navigate { try? store.createNewConversation(isTemporary: prefs.defaultTemporary && !store.isLiveNonEnded) }
                }

                row("新建临时对话", systemImage: "eye.slash") {
                    openMainWindow()
                    navigate { try? store.createNewConversation(isTemporary: true) }
                }
                .disabled(store.isLiveNonEnded)

                row("隐私脱敏", systemImage: "checkmark.shield") {
                    openWindow(id: "local-redaction")
                    NSApp.activate()
                }

                let load = InstrumentText.loadSummary(in: store)
                row("诊断与性能", shortcut: "⌥⌘P", action: {
                    openWindow(id: "performance-monitor")
                    NSApp.activate()
                }) {
                    LoadGaugeSymbol(fraction: load.fraction, severity: load.severity)
                }

                row("释放内存", systemImage: "memorychip") {
                    Task { try? await store.unloadModel() }
                }
                .disabled(!store.canModifyLoadedModel)
            }
            .drivesStackWidth()

            Divider().padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 2) {
                row("设置…", systemImage: "gearshape", shortcut: "⌘,") {
                    openSettings()
                    NSApp.activate()
                }

                row("退出 Sidelamp", systemImage: "power") {
                    NSApp.terminate(nil)
                }
            }
            .drivesStackWidth()
        }
        .padding(8)
        .onAppear {
            configureCompanion()
            workspace.reminderSync.attach(store: store, onOpenMainWindow: openMainWindow)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                BrandMark().frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(RuntimeCopy.brandName).font(.headline)
                    if store.isDeveloperMode {
                        Text(store.selectedModel.displayName).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 16)
                HStack(spacing: 5) {
                    if store.hardwareCapture.isAnyCapturing {
                        StatusDot(theme.cinnabar)
                    }
                    Text(statusSummary)
                        .font(.caption)
                        .foregroundStyle(store.hardwareCapture.isAnyCapturing ? theme.cinnabar : .secondary)
                }
            }

            let footprint = store.footprint
            // Memory readings stay gated behind `isDeveloperMode`; default header remains quiet.
            if store.isDeveloperMode, footprint.appBytes != nil || footprint.helperBytes != nil {
                HStack(spacing: 8) {
                    if let bytes = footprint.appBytes {
                        Text("App \(memorySize(bytes))")
                    }
                    if let bytes = footprint.helperBytes {
                        Text("Helper \(memorySize(bytes))")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private var presenceControls: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(PresenceMode.allCases) { mode in
                    let isSelected = store.presenceMode == mode
                    let isCapturingContinuous = mode == .continuousAmbient && store.hardwareCapture.isAnyCapturing
                    Button {
                        selectPresenceMode(mode)
                    } label: {
                        Text(RuntimeCopy.presenceModeTitle(mode))
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(
                                isSelected
                                    ? (isCapturingContinuous ? theme.cinnabar : theme.jade)
                                    : .secondary
                            )
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isCapturingContinuous ? theme.cinnabarSoft : theme.jadeSoft)
                                }
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isAppLocked || store.isScreenLocked)
                    .help(RuntimeCopy.presenceModeSubtitle(mode))
                }
            }
            .padding(2)
            .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))

            Button {
                toggleQuickMute()
            } label: {
                Image(systemName: isMutedNow ? "mic.slash.fill" : "mic.fill")
                    .foregroundStyle(isMutedNow ? theme.amber : theme.ink)
            }
            .minicpmIconButton()
            .controlSize(.small)
            .disabled(!store.isLiveNonEnded && store.presenceMode != .continuousAmbient)
            .help(quickMuteHelpText)
            .accessibilityLabel(quickMuteHelpText)
        }
    }

    private var quickMuteHelpText: String {
        if store.isLiveNonEnded {
            return store.micOn ? AppLS("一键静音麦克风") : AppLS("取消静音")
        }
        return store.presenceMode == .continuousAmbient ? AppLS("一键静音并切至静默待命") : AppLS("麦克风已静音")
    }

    private func ambientReturnBanner(_ prompt: AmbientReturnPrompt) -> some View {
        HStack(spacing: 8) {
            Text(prompt.headline)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(prompt.actionLabel) {
                try? workspace.confirmReturnToContinuousAmbient()
                companion.noteExplicitPresenceModeChange(.continuousAmbient)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            Button("忽略") {
                store.dismissAmbientReturnPrompt()
            }
            .minicpmTextAction(theme.ink2)
            .font(.caption2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(theme.jadeSoft.opacity(0.65), in: .rect(cornerRadius: 8, style: .continuous))
    }

    private func hardBrakeResumeBanner(_ reason: PresenceStepDownReason) -> some View {
        HStack(spacing: 8) {
            Text(RuntimeCopy.stepDownMessage(reason))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("继续") {
                Task { try? await store.confirmResumePresenceAfterHardBrake() }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(theme.amberSoft.opacity(0.75), in: .rect(cornerRadius: 8, style: .continuous))
    }

    private func nextReminderCard(_ reminder: ReminderItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: reminder.recurrence.isRecurring ? "bell.badge" : "bell")
                    .font(.caption)
                    .foregroundStyle(theme.jade)
                Text(reminder.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(reminder.fireAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Text(reminder.tier == .durableRecurring ? AppLS("长期提醒") : AppLS("短时本机"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 8)
                Button("延后 10 分钟") {
                    Task {
                        _ = try? await store.reminders.snoozeReminder(id: reminder.id, by: 600)
                        workspace.syncReminderNotifications()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("完成") {
                    Task {
                        _ = try? await store.reminders.completeReminder(id: reminder.id)
                        workspace.syncReminderNotifications()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("打开") {
                    openReminder(reminder)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
    }

    private func selectPresenceMode(_ mode: PresenceMode) {
        workspace.selectPresenceMode(mode, companion: companion)
    }

    private func toggleQuickMute() {
        if store.isLiveNonEnded {
            store.setMicMuted(store.micOn)
        } else if store.presenceMode == .continuousAmbient {
            store.setPresenceMode(.standby)
            companion.noteExplicitPresenceModeChange(.standby)
        }
    }

    private func openReminder(_ reminder: ReminderItem) {
        let decision = store.handleReminderNotificationTap(reminderID: reminder.id)
        switch decision {
        case .openConversation(_, let targetConversationID):
            if let targetConversationID {
                try? store.selectConversation(targetConversationID)
            } else {
                try? store.selectAmbientStream()
            }
            openMainWindow()
        case .requireUnlockFirst:
            openMainWindow()
        case .ignoredNotFound:
            break
        }
    }

    private func configureCompanion() {
        companion.configure(
            store: store,
            prefs: prefs,
            workspace: workspace,
            openMainWindow: openMainWindow
        )
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }

    private func row(
        _ title: LocalizedStringKey,
        systemImage: String,
        shortcut: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        row(title, shortcut: shortcut, action: action) {
            Image(systemName: systemImage)
        }
    }

    private func row<Icon: View>(
        _ title: LocalizedStringKey,
        shortcut: String? = nil,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                MenuRowLabel(title: title, icon: icon())
                Spacer(minLength: 16)
                if let shortcut {
                    Text(verbatim: shortcut).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(MenuRowButtonStyle())
    }
}

/// Aligns row titles on one leading edge regardless of icon widths, like native menus.
private struct MenuRowLabel<Icon: View>: View {
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 18
    let title: LocalizedStringKey
    let icon: Icon

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: iconColumn)
            Text(title)
        }
    }
}

private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuRowBody(configuration: configuration)
    }
}

private struct MenuRowBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .foregroundStyle(isEnabled ? HierarchicalShapeStyle.primary : .tertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.fill.tertiary)
                    .opacity(isEnabled && (isHovered || configuration.isPressed) ? 1 : 0)
            }
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}
