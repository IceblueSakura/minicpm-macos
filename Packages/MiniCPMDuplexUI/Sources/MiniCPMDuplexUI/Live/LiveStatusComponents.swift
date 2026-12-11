import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveTurnBadge: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    var showsCaptureDot: Bool = true

    private var statusWord: String {
        if !store.isLiveNonEnded { return "未在通话" }
        if store.turnState == .listening && !store.micOn && !store.visionChannel.isSendingFrames {
            return "麦克风已关"
        }
        switch store.turnState {
        case .preparing: return "正在准备"
        case .listening: return "聆听中"
        case .userSpeaking: return "正在听你说"
        case .responding: return "正在回应"
        case .forceListen: return "先听你说"
        case .overlap: return "听到你了，先停下"
        case .paused: return "已暂停"
        case .restarting: return "正在重启"
        }
    }

    private var turnLightColor: Color {
        guard store.isLiveNonEnded else { return theme.ink3 }
        switch store.turnState {
        case .preparing, .paused, .restarting: return theme.amber
        case .userSpeaking, .overlap: return theme.ink
        case .listening, .responding, .forceListen: return theme.jade
        }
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
            if store.isLiveNonEnded {
                Text(formattedElapsed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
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
                              isPaused: store.lifecycle != .active || (dimsWhenMuted && !store.micOn))
    }
}

/// Fills the main window while a live call has no transcript yet: a large dual-track waveform,
/// one plain status sentence and at most one hint about what the user can do right now.
struct LivePresenceStage: View {
    @Environment(\.minicpmTheme) private var theme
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

    private var headline: String {
        if store.lifecycle == .paused { return "已暂停" }
        if isMicOff { return isPushToListen ? "按住就能说话" : "麦克风已关" }
        return switch store.turnState {
        case .preparing: "正在准备…"
        case .listening: "在听，随时开口"
        case .userSpeaking: "正在听你说…"
        case .responding: "正在回应"
        case .forceListen: "先听你说完"
        case .overlap: "听到你了，先停下"
        case .paused: "已暂停"
        case .restarting: "正在重新连接…"
        }
    }

    private var hint: String? {
        if store.lifecycle == .paused { return nil } // The pause banner in the control bar explains why.
        if isMicOff {
            return isPushToListen ? "按住「按住倾听」时它才会听，松开后回应。" : "点麦克风图标继续，也可以用「打字」补充。"
        }
        return switch store.turnState {
        case .listening: isPushToListen ? "松开后它就会回应。" : "说完它就会接话，也可以随时打断。"
        case .responding: isPushToListen ? nil : "想插话直接说就行。"
        case .forceListen: "它会等你说完再回应。"
        default: nil
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            LiveWaveformStrip(store: store, style: .stage, dimsWhenMuted: true)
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

struct LivePauseBanner: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    var compact: Bool = false
    let onFailure: ((String) -> Void)?
    @State private var isResuming = false

    private var message: String {
        switch store.pauseReason {
        case .headphoneUnplugged:
            "耳机断开了，已暂停。回答不会突然外放，确认后再继续。"
        case .thermalCritical:
            "设备太热，已暂停。等它降温后再继续。"
        case .lowBattery:
            "电量快用完了，已暂停。接上电源后可点继续。"
        case .screenLocked:
            "屏幕锁定了，已暂停。点继续恢复通话。"
        case .idleTimeout:
            "很久没听到声音，已暂停。点继续后才会重新开始。"
        case .appInterrupted:
            "实时通话已中断并暂停，点继续恢复。"
        case .userPaused, nil:
            "实时通话已暂停，点继续恢复。"
        }
    }

    private var actionTitle: String {
        store.pauseReason == .headphoneUnplugged ? "外放继续" : "继续"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill").foregroundStyle(theme.amber)
            Text(message)
                .font(.caption)
                .foregroundStyle(compact ? AnyShapeStyle(.secondary) : AnyShapeStyle(theme.ink))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(isResuming ? "正在恢复…" : actionTitle) {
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
