import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveTurnBadge: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    var showsCaptureDot: Bool = true

    private var statusWord: String {
        if !store.isLiveNonEnded { return LS("未在通话") }
        if store.turnState == .listening && !store.micOn && !store.visionChannel.isSendingFrames {
            return LS("麦克风已关闭")
        }
        return RuntimeCopy.turnStatus(store.turnState)
    }

    private var turnLightColor: Color {
        guard store.isLiveNonEnded else { return theme.ink3 }
        switch store.turnState {
        case .preparing, .paused, .restarting: return theme.amber
        case .userSpeaking, .overlap: return theme.ink
        case .listening, .thinking, .responding, .forceListen: return theme.jade
        case .away: return theme.jade.opacity(0.55)
        }
    }

    /// 对话中 marks the ambient conversation-active window: follow-ups need no addressing until it fades.
    /// A focused call is a conversation throughout, so it carries no marker.
    private var showsConversationMarker: Bool {
        store.lifecycle == .active && store.liveSessionKind == .ambientListening && store.isConversationActive
    }

    private var formattedElapsed: String {
        String(format: "%02d:%02d", store.elapsedSeconds / 60, store.elapsedSeconds % 60)
    }

    var body: some View {
        HStack(spacing: 6) {
            if showsCaptureDot && store.isActivelyCapturing {
                StatusDot(theme.cinnabar)
            }
            StatusDot(turnLightColor)
            Text(statusWord).font(.caption.weight(.medium)).foregroundStyle(.primary)
            if showsConversationMarker {
                Text(L("对话中"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(theme.jade)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(theme.jadeSoft.opacity(0.8), in: .capsule)
                    .help(L("这段时间内接着说不用叫它"))
                    .transition(.opacity)
            }
            if store.isLiveNonEnded {
                Text(formattedElapsed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .animation(.easeOut(duration: 0.6), value: showsConversationMarker)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct LiveWaveformStrip: View {
    private static let idleBars = Array(repeating: WaveBarSample(you: 0.06, model: 0.06), count: 160)
    let store: DuplexSessionStore
    let style: DualTrackWaveformView.Style
    /// Calm (dimmed) baseline while the microphone is off, not only while paused.
    var dimsWhenMuted = false

    var body: some View {
        let raw = store.waveSamples
        let bars = raw.isEmpty
            ? Self.idleBars
            : raw.map { WaveBarSample(you: $0.you, model: $0.model, overlap: $0.overlap, frameTick: $0.frameTick) }
        DualTrackWaveformView(samples: bars, style: style,
                              isPaused: store.lifecycle != .active
                                  || store.turnState == .away
                                  || (dimsWhenMuted && !store.micOn && store.turnState != .thinking && store.turnState != .responding))
    }
}

/// Fills the main window while a live call has no transcript yet: a large dual-track waveform,
/// one plain status sentence and at most one hint about what the user can do right now.
struct LivePresenceStage: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.minicpmMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: DuplexSessionStore
    let isPushToListen: Bool

    /// Whether the active live session already has something to show in the conversation flow.
    static func sessionHasContent(_ store: DuplexSessionStore) -> Bool {
        guard let session = store.activeLiveSessionUUID else { return false }
        return store.timeline.contains { item in
            guard case .liveEntry(let entry) = item, entry.sessionID == session else { return false }
            if case .gap = entry.kind { return false }
            return true
        }
    }

    private var isMicOff: Bool { store.turnState == .listening && !store.micOn }

    /// Only an attentive, open microphone breathes; muted or paused stays a still, dimmed baseline.
    private var isBreathing: Bool {
        store.lifecycle == .active && (store.turnState == .thinking || (store.turnState == .listening && store.micOn))
    }

    private var headline: String {
        if store.lifecycle == .paused { return LS("已暂停") }
        if isMicOff { return isPushToListen ? LS("按住说话") : LS("麦克风已关闭") }
        return RuntimeCopy.turnStatus(store.turnState)
    }

    private var hint: String? {
        if store.lifecycle == .paused { return nil } // The pause banner in the control bar explains why.
        if isMicOff {
            return isPushToListen ? LS("按住按钮或快捷键时聆听，松开后回应。") : LS("点击麦克风图标恢复，也可用「打字」补充。")
        }
        return switch store.turnState {
        case .listening: isPushToListen ? LS("松开后自动回应。") : LS("说完后自动回应，可随时打断。")
        case .responding: isPushToListen ? nil : LS("可直接开口打断。")
        case .forceListen: LS("说完后再回应。")
        case .away: LS("回到桌前会自动恢复，到点提醒改走系统通知。")
        default: nil
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // Narrowed to about half the reading column so the stage reads as a calm presence, not a meter.
            LiveWaveformStrip(store: store, style: .stage, dimsWhenMuted: true)
                .frame(maxWidth: metrics.readingMaxWidth / 2)
                .modifier(BreathingModifier(isActive: isBreathing && !reduceMotion))
            VStack(spacing: 6) {
                Text(headline)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .contentTransition(.opacity)
                if let hint {
                    Text(hint)
                        .font(.callout)
                        .foregroundStyle(theme.ink2)
                        .transition(.opacity)
                }
            }
            .multilineTextAlignment(.center)
            .animation(.smooth, value: headline)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
    }
}

/// A slow, slight vertical swell (about 4 s per breath). Callers turn it off for Reduce Motion.
private struct BreathingModifier: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isActive)) { context in
            // 0…1 on a 4 s sine: inhale → exhale.
            let phase = (sin(context.date.timeIntervalSinceReferenceDate * .pi / 2) + 1) / 2
            content
                .scaleEffect(x: 1, y: isActive ? 1 + 0.15 * phase : 1, anchor: .center)
                .opacity(isActive ? 0.75 + 0.25 * phase : 1)
        }
    }
}

struct LivePauseBanner: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    var compact: Bool = false
    let onFailure: ((String) -> Void)?
    @State private var isResuming = false

    private var message: String {
        switch store.pauseReason {
        case .headphoneUnplugged:
            LS("耳机断开了，已暂停。回答不会突然外放，确认后再继续。")
        case .thermalCritical:
            LS("设备太热，已暂停。等它降温后再继续。")
        case .lowBattery:
            LS("电量快用完了，已暂停。接上电源后可点继续。")
        case .screenLocked:
            LS("屏幕锁定了，已暂停。点继续恢复通话。")
        case .idleTimeout:
            LS("很久没听到声音，已暂停。点继续后才会重新开始。")
        case .appInterrupted:
            LS("实时通话已中断并暂停，点继续恢复。")
        case .userPaused, nil:
            LS("实时通话已暂停，点继续恢复。")
        }
    }

    private var actionTitle: String {
        store.pauseReason == .headphoneUnplugged ? LS("外放继续") : LS("继续")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill").foregroundStyle(theme.amber)
            Text(message)
                .font(.caption)
                .foregroundStyle(compact ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(isResuming ? LS("正在恢复…") : actionTitle) {
                guard !isResuming else { return }
                isResuming = true
                Task {
                    defer { isResuming = false }
                    do {
                        if store.requiresManualPresenceResume {
                            try await store.confirmResumePresenceAfterHardBrake()
                        } else {
                            try await store.userResumeFromPause()
                        }
                    } catch {
                        onFailure?(error.localizedDescription)
                    }
                }
            }
            .minicpmProminentPill()
            .controlSize(.small)
            .disabled(isResuming || store.currentPressure == .critical)
        }
        .padding(compact ? 8 : 10)
        .sidebandCard(fill: theme.amberSoft, borderColor: theme.amber.opacity(0.4))
    }
}
