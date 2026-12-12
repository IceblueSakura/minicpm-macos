import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// Minimal non-activating Status & Capture HUD capsule (functional layer: border-free Liquid Glass).
/// Holds only 3-tier presence controls, `L1`/`L3` live status & controls, ambient return prompt pill,
/// and quick desktop capture triggers that hand off to the main window / Today Ambient Stream.
/// Zero composer input box, zero `⌘K` model switcher, zero memory/performance numbers, and zero redaction entry.
public struct CompanionHUDView: View {
    @Environment(\.minicpmTheme) private var theme
    private let store: DuplexSessionStore
    @Binding private var isExpanded: Bool
    @State private var hudNotice: String?
    @State private var isHoldingPushToListen = false
    @State private var modeBeforeQuickMute: PresenceMode = .continuousAmbient
    @State private var isResumingHardBrake = false

    private let isPushToListen: Bool
    private let onOpenMainWindow: () -> Void
    private let onCloseHUD: (() -> Void)?
    private let onCaptureFrame: (() -> Void)?
    private let onSelectPresenceMode: ((PresenceMode) -> Void)?
    private let onConfirmAmbientReturn: (() throws -> Void)?

    public init(
        store: DuplexSessionStore,
        isExpanded: Binding<Bool>,
        isPushToListen: Bool = false,
        onOpenMainWindow: @escaping () -> Void,
        onCloseHUD: (() -> Void)? = nil,
        onCaptureFrame: (() -> Void)? = nil,
        onSelectPresenceMode: ((PresenceMode) -> Void)? = nil,
        onConfirmAmbientReturn: (() throws -> Void)? = nil
    ) {
        self.store = store
        self._isExpanded = isExpanded
        self.isPushToListen = isPushToListen
        self.onOpenMainWindow = onOpenMainWindow
        self.onCloseHUD = onCloseHUD
        self.onCaptureFrame = onCaptureFrame
        self.onSelectPresenceMode = onSelectPresenceMode
        self.onConfirmAmbientReturn = onConfirmAmbientReturn
    }

    static func activeCaptureChannels(for store: DuplexSessionStore) -> [CaptureChannel] {
        guard store.isActivelyCapturing else { return [] }
        var channels: [CaptureChannel] = []
        if store.hardwareCapture.micCapturing { channels.append(.microphone) }
        if store.hardwareCapture.cameraSending { channels.append(.camera) }
        if store.hardwareCapture.screenSending || store.l1VisionStatus?.isModelSeeingFrames == true {
            channels.append(.screen)
        }
        if store.hardwareCapture.systemAudioCapturing { channels.append(.systemAudio) }
        return channels
    }

    private var activeCaptureChannels: [CaptureChannel] {
        Self.activeCaptureChannels(for: store)
    }

    private var latestSubtitle: String {
        for entry in store.transcript.reversed() {
            if case .model(let text, _) = entry.kind { return text }
        }
        return LS("可直接开口，或回主窗继续。")
    }

    private var idleStatusText: String {
        if store.requiresManualPresenceResume { return LS("需手动继续") }
        if store.deskPresence.isAway { return LS("离开桌前") }
        if store.isYieldedForAudioContention { return LS("已退让静音") }
        if case .loaded = store.bundleState { return RuntimeCopy.presenceModeTitle(store.presenceMode) }
        return RuntimeCopy.readiness(store.bundleState)
    }

    private var collapsedPresenceTitle: String {
        if store.pushToTalk.isActive { return LS("按住说话") }
        if store.requiresManualPresenceResume { return LS("已暂停") }
        if store.deskPresence.isAway { return LS("离开桌前") }
        if store.isYieldedForAudioContention { return LS("已退让静音") }
        return RuntimeCopy.presenceModeTitle(store.presenceMode)
    }

    private var presenceDotColor: Color {
        if store.requiresManualPresenceResume { return theme.amber }
        if store.deskPresence.isAway { return theme.jade.opacity(0.55) }
        if store.isYieldedForAudioContention { return theme.ink3 }
        switch store.presenceMode {
        case .continuousAmbient, .wake:
            return store.isModelLoaded ? theme.jade : theme.ink3
        case .standby:
            return theme.ink3
        }
    }

    private var isPresenceBlocked: Bool {
        store.isScreenLocked || store.isAppLocked || store.currentPressure == .critical
    }

    private var presenceModeBinding: Binding<PresenceMode> {
        Binding(
            get: { store.presenceMode },
            set: { next in
                applyPresenceMode(next)
            }
        )
    }

    public var body: some View {
        Group {
            if isExpanded { expandedPanel } else { collapsedCapsule }
        }
        .onChange(of: store.lifecycle) { _, _ in
            hudNotice = nil
        }
        .onChange(of: store.presenceMode) { _, mode in
            if mode != .standby {
                modeBeforeQuickMute = mode
            }
        }
    }

    /// Clicking the capsule body expands it; quick mute / return prompt / open main window stay crisp and compact.
    private var collapsedCapsule: some View {
        HStack(spacing: 8) {
            Button { isExpanded = true } label: { collapsedStatus }
                .buttonStyle(.plain)
                .help(L("展开伴侣浮条"))
                .accessibilityLabel(L("展开伴侣浮条"))

            if store.isLiveNonEnded {
                if !isPushToListen {
                    Button { store.setMicMuted(store.micOn) } label: {
                        Label(store.micOn ? LS("静音") : LS("取消静音"), systemImage: store.micOn ? "mic" : "mic.slash.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(store.micOn ? theme.ink2 : theme.amber)
                    }
                    .minicpmIconButton()
                    .help(store.micOn ? LS("静音麦克风") : LS("取消静音"))
                }
            } else if let prompt = store.pendingAmbientReturnPrompt {
                Button(prompt.actionLabel) {
                    confirmAmbientReturn()
                }
                .minicpmProminentPill()
                .help(prompt.headline)
            } else if !store.requiresManualPresenceResume {
                Button {
                    toggleIdleQuickMute()
                } label: {
                    let isMutedStandby = store.presenceMode == .standby
                    Label(isMutedStandby ? LS("恢复监听") : LS("一键静音"), systemImage: isMutedStandby ? "mic.slash.fill" : "mic")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(isMutedStandby ? theme.ink3 : theme.jade)
                }
                .minicpmIconButton()
                .disabled(isPresenceBlocked)
                .help(store.presenceMode == .standby ? LS("恢复\(RuntimeCopy.presenceModeTitle(modeBeforeQuickMute))") : LS("一键静音（切至静默待命）"))
            }

            if !store.activeDueReminderOverlays.isEmpty {
                Button {
                    isExpanded = true
                } label: {
                    Label(L("提醒到点"), systemImage: "bell.badge.fill")
                }
                .minicpmProminentPill(background: theme.amber, foreground: theme.onJade)
                .help(L("展开查看并处理到点提醒"))
            }

            Button(L("打开主对话窗"), systemImage: "arrow.up.left.and.arrow.down.right", action: onOpenMainWindow)
                .minicpmIconButton()
                .help(L("打开主对话窗"))
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // Border-free macOS 26+ Liquid Glass: no outer strokeBorder overlay; L1 uses interior cinnabar pill.
        .glassEffect(.regular, in: .capsule)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var collapsedStatus: some View {
        HStack(spacing: 8) {
            if store.isLiveNonEnded {
                LiveTurnBadge(store: store, showsCaptureDot: activeCaptureChannels.isEmpty)
                L1CapturePill(channels: activeCaptureChannels)
                LiveWaveformStrip(store: store, style: .compact)
                    .frame(width: 78)
            } else {
                BrandMark()
                    .frame(width: 14, height: 14)
                if !activeCaptureChannels.isEmpty {
                    L1CapturePill(channels: activeCaptureChannels)
                } else {
                    StatusDot(presenceDotColor)
                }
                Text(collapsedPresenceTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
        .contentShape(.rect)
    }

    private var expandedPanel: some View {
        ControlWidthVStack(spacing: 9) {
            if store.isLiveNonEnded {
                liveBoundHeader.drivesStackWidth()
                LiveWaveformStrip(store: store, style: .regular)
                if store.lifecycle == .paused {
                    LivePauseBanner(store: store, compact: true) { hudNotice = $0 }
                } else if let prompt = store.pendingAmbientReturnPrompt {
                    ambientReturnPromptRow(prompt)
                }
                if let dueCard = store.activeDueReminderOverlays.first {
                    dueReminderCardRow(dueCard)
                }
                subtitleSlot
                liveControlsRow.drivesStackWidth()
            } else {
                idleHeader.drivesStackWidth()
                presenceControlsRow.drivesStackWidth()
                if let dueCard = store.activeDueReminderOverlays.first {
                    dueReminderCardRow(dueCard)
                }
                if store.requiresManualPresenceResume {
                    hardBrakeResumeRow
                } else if let prompt = store.pendingAmbientReturnPrompt {
                    ambientReturnPromptRow(prompt)
                } else if store.isYieldedForAudioContention {
                    contentionNoticeRow
                }
                captureActionsRow.drivesStackWidth()
            }
            hudNoticeRow
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        // Border-free macOS 26+ Liquid Glass: no outer strokeBorder overlay; L1 uses interior cinnabar pill & End button.
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
    }

    private var liveBoundHeader: some View {
        HStack(spacing: 8) {
            LiveTurnBadge(store: store, showsCaptureDot: activeCaptureChannels.isEmpty)
            L1CapturePill(channels: activeCaptureChannels)
            if store.liveSessionKind == .ambientListening {
                Text(RuntimeCopy.presenceModeTitle(.continuousAmbient))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Spacer(minLength: 4)
            windowChromeButtons
        }
    }

    private var idleHeader: some View {
        HStack(spacing: 8) {
            BrandMark()
                .frame(width: 15, height: 15)
            if !activeCaptureChannels.isEmpty {
                L1CapturePill(channels: activeCaptureChannels)
            } else {
                StatusDot(presenceDotColor)
            }
            Text(RuntimeCopy.brandName)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
            Text("· \(idleStatusText)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 4)
            windowChromeButtons
        }
    }

    private var presenceControlsRow: some View {
        HStack(spacing: 6) {
            Picker(L("在场模式"), selection: presenceModeBinding) {
                ForEach(PresenceMode.allCases) { mode in
                    Text(RuntimeCopy.presenceModeTitle(mode)).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(isPresenceBlocked || store.requiresManualPresenceResume)
            .help(RuntimeCopy.presenceModeSubtitle(store.presenceMode))

            Button {
                toggleIdleQuickMute()
            } label: {
                let isMutedStandby = store.presenceMode == .standby
                Label(isMutedStandby ? LS("恢复监听") : LS("一键静音"), systemImage: isMutedStandby ? "mic.slash.fill" : "mic")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(isMutedStandby ? theme.amber : theme.ink)
            }
            .minicpmSecondaryPill()
            .disabled(isPresenceBlocked || store.requiresManualPresenceResume)
            .help(store.presenceMode == .standby ? LS("恢复\(RuntimeCopy.presenceModeTitle(modeBeforeQuickMute))") : LS("一键静音（切至静默待命）"))
        }
    }

    private func dueReminderCardRow(_ card: ConversationOverlayCard) -> some View {
        let title: String = if case .dueReminder(_, let t) = card.kind { t } else { card.kind.headline }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "bell.badge.fill")
                    .font(.caption)
                    .foregroundStyle(theme.amber)
                Text(L("提醒到点：\(title)"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Button(L("延后 10 分钟")) {
                    runHUDAction { try await store.snoozeDueReminderOverlay(id: card.id) }
                }
                .minicpmSecondaryPill()
                Button(L("完成")) {
                    runHUDAction { try await store.confirmOverlay(id: card.id) }
                }
                .minicpmProminentPill()
                Button(L("取消提醒")) {
                    runHUDAction {
                        if case .dueReminder(let reminderID, _) = card.kind {
                            await store.reminders.cancelReminder(id: reminderID)
                        }
                        store.dismissOverlay(id: card.id)
                    }
                }
                .minicpmTextAction(theme.ink3)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(theme.amberSoft.opacity(0.9), in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityHint(L("也可以直接口头说“完成”或“延后 10 分钟”"))
    }

    private var hardBrakeResumeRow: some View {
        let message = store.stepDownReason.map(RuntimeCopy.stepDownMessage)
            ?? LS("已暂停监听，请由你手动确认后再继续。")
        let actionTitle = store.stepDownReason == .headphoneUnplugged ? LS("外放继续") : LS("继续")

        return HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(theme.amber)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(isResumingHardBrake ? LS("恢复中…") : actionTitle) {
                guard !isResumingHardBrake else { return }
                isResumingHardBrake = true
                runHUDAction {
                    defer { isResumingHardBrake = false }
                    try await store.confirmResumePresenceAfterHardBrake()
                }
            }
            .minicpmProminentPill()
            .disabled(isResumingHardBrake || isPresenceBlocked)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(theme.amberSoft, in: .rect(cornerRadius: 10, style: .continuous))
    }

    private func ambientReturnPromptRow(_ prompt: AmbientReturnPrompt) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform")
                .font(.caption2)
                .foregroundStyle(theme.jade)
            Text(prompt.headline)
                .font(.caption2)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(prompt.actionLabel) {
                confirmAmbientReturn()
            }
            .minicpmProminentPill()
            Button(L("关闭提示"), systemImage: "xmark") {
                store.dismissAmbientReturnPrompt()
            }
            .minicpmIconButton()
            .help(L("稍后再说"))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(theme.jadeSoft.opacity(0.8), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private var contentionNoticeRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.slash")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(RuntimeCopy.stepDownMessage(.audioContention(source: store.audioContentionSource)))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var windowChromeButtons: some View {
        Button(action: onOpenMainWindow) {
            Label(L("主窗"), systemImage: "macwindow")
        }
        .minicpmSecondaryPill()

        Button(L("收起伴侣浮条"), systemImage: "chevron.up") { isExpanded = false }
            .minicpmIconButton()
            .help(L("收起伴侣浮条"))

        if let closeHUD = onCloseHUD {
            Button(L("隐藏伴侣浮条"), systemImage: "xmark", action: closeHUD)
                .minicpmIconButton()
                .help(L("隐藏伴侣浮条"))
        }
    }

    private var captureActionsRow: some View {
        HStack(spacing: 6) {
            Button {
                runHUDAction { try await store.startLiveSession() }
            } label: {
                Label(L("实时"), systemImage: "waveform")
            }
            .minicpmProminentPill()
            .disabled(!store.capabilities.allows(.liveVoice) || !store.isModelLoaded || isPresenceBlocked)
            .help(store.isModelLoaded ? LS("开始实时语音通话") : LS("请先在主窗载入支持实时语音的模型"))

            if let onCaptureFrame {
                Button(action: onCaptureFrame) {
                    Label(L("附画面"), systemImage: "macwindow.badge.plus")
                }
                .minicpmSecondaryPill()
                .disabled(store.isGeneratingTurn)
                .help(L("截取当前画面并交付主窗当前对话或今日伴随流"))
            }
        }
    }

    private var subtitleSlot: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(RuntimeCopy.brandName)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.jade)
                .padding(.top, 1)
            Text(latestSubtitle)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8, style: .continuous))
    }

    private var isModelResponding: Bool { store.turnState == .responding || store.turnState == .overlap }

    private var liveControlsRow: some View {
        HStack(spacing: 6) {
            Button { runHUDAction { try await store.interruptResponse() } } label: {
                Label(L("停下回应"), systemImage: "hand.raised.fill")
            }
            .minicpmSecondaryPill()
            .disabled(store.lifecycle != .active || !isModelResponding)

            // Mirror the main control bar: push-to-listen replaces 先听我说 / mute with a hold button.
            if isPushToListen {
                PushToListenButton(isHolding: $isHoldingPushToListen, isEnabled: store.lifecycle == .active) { holding in
                    store.setMicMuted(!holding)
                }
            } else {
                Button { runHUDAction { try await store.setForceListen(!store.forceListen) } } label: {
                    Label(L("先听我说"), systemImage: "ear.fill")
                }
                .minicpmSecondaryPill(highlighted: store.forceListen)
                .disabled(store.lifecycle != .active)

                Button { store.setMicMuted(store.micOn) } label: {
                    Label(store.micOn ? LS("静音") : LS("取消静音"), systemImage: store.micOn ? "mic" : "mic.slash.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(store.micOn ? theme.ink : theme.amber)
                }
                .minicpmSecondaryPill()
                .disabled(!store.isLiveNonEnded)
                .help(store.micOn ? LS("静音麦克风") : LS("取消静音"))
            }

            if store.capabilities.allows(.visionStillFrame), let onCaptureFrame {
                Button(action: onCaptureFrame) {
                    Image(systemName: "viewfinder.rectangular")
                }
                .minicpmSecondaryPill()
                .disabled(store.lifecycle != .active)
                .help(L("截屏送入当前实时通话"))
            }

            Spacer(minLength: 4)

            Button {
                hudNotice = nil
                Task { await store.endLiveSession() }
            } label: {
                Label(L("结束"), systemImage: "xmark")
            }
            .minicpmDangerPill()
        }
    }

    @ViewBuilder
    private var hudNoticeRow: some View {
        if let notice = hudNotice {
            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(theme.amber)
                Text(notice).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 4)
                Button { hudNotice = nil } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
    }

    private func applyPresenceMode(_ mode: PresenceMode) {
        hudNotice = nil
        if mode != .standby {
            modeBeforeQuickMute = mode
        }
        if let onSelectPresenceMode {
            onSelectPresenceMode(mode)
        } else {
            store.setPresenceMode(mode)
        }
    }

    private func toggleIdleQuickMute() {
        guard !isPresenceBlocked, !store.requiresManualPresenceResume else { return }
        if store.presenceMode == .standby {
            let target = modeBeforeQuickMute == .standby ? .continuousAmbient : modeBeforeQuickMute
            applyPresenceMode(target)
        } else {
            modeBeforeQuickMute = store.presenceMode
            applyPresenceMode(.standby)
        }
    }

    private func confirmAmbientReturn() {
        hudNotice = nil
        do {
            if let onConfirmAmbientReturn {
                try onConfirmAmbientReturn()
            } else {
                try store.confirmReturnToContinuousAmbient()
            }
        } catch {
            hudNotice = error.localizedDescription
        }
    }

    private func runHUDAction(_ action: @escaping @MainActor () async throws -> Void) {
        hudNotice = nil
        Task {
            do { try await action() }
            catch is CancellationError {}
            catch { hudNotice = error.localizedDescription }
        }
    }
}

#if DEBUG
#Preview("HUD · 待机", traits: .sizeThatFitsLayout) {
    @Previewable @State var expanded = false
    PreviewStage(.ready) { CompanionHUDView(store: $0, isExpanded: $expanded, onOpenMainWindow: {}) }
        .padding()
}

#Preview("HUD · 实时语音 · 展开", traits: .sizeThatFitsLayout) {
    @Previewable @State var expanded = true
    PreviewStage(.live) { CompanionHUDView(store: $0, isExpanded: $expanded, onOpenMainWindow: {}) }
        .padding()
}

#Preview("HUD · 持续倾听 · 对话中", traits: .sizeThatFitsLayout) {
    @Previewable @State var expanded = true
    PreviewStage(.ambientConversation) { CompanionHUDView(store: $0, isExpanded: $expanded, onOpenMainWindow: {}) }
        .padding()
}

#Preview("HUD · 离开桌前（桌前感知）", traits: .sizeThatFitsLayout) {
    @Previewable @State var expanded = true
    PreviewStage(.deskAway) { CompanionHUDView(store: $0, isExpanded: $expanded, onOpenMainWindow: {}) }
        .padding()
}

#Preview("HUD · 到点提醒卡", traits: .sizeThatFitsLayout) {
    @Previewable @State var expanded = true
    PreviewStage(.dueReminder) { CompanionHUDView(store: $0, isExpanded: $expanded, onOpenMainWindow: {}) }
        .padding()
}

#Preview("HUD · 主题矩阵 · 浅色", traits: .sizeThatFitsLayout) {
    PreviewStage(.live) { store in
        PreviewThemeMatrix(.light) { CompanionHUDView(store: store, isExpanded: .constant(false), onOpenMainWindow: {}) }
    }
}

#Preview("HUD · 主题矩阵 · 深色", traits: .sizeThatFitsLayout) {
    PreviewStage(.live) { store in
        PreviewThemeMatrix(.dark) { CompanionHUDView(store: store, isExpanded: .constant(false), onOpenMainWindow: {}) }
    }
}
#endif
