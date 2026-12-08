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
                Circle().fill(theme.cinnabar).frame(width: 7, height: 7)
            }
            Circle().fill(turnLightColor).frame(width: 7, height: 7)
            Text(statusWord).font(.caption.weight(.medium)).foregroundStyle(.primary)
            if store.isLiveNonEnded {
                Text(formattedElapsed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct LiveWaveformStrip: View {
    private static let idleBars = Array(repeating: WaveBarSample(you: 0.06, model: 0.06), count: 96)
    let store: DuplexSessionStore
    let style: DualTrackWaveformView.Style

    var body: some View {
        let raw = store.waveSamples
        let bars = raw.isEmpty
            ? Self.idleBars
            : raw.map { WaveBarSample(you: $0.you, model: $0.model, overlap: $0.overlap, frameTick: $0.frameTick) }
        DualTrackWaveformView(samples: bars, style: style, isPaused: store.lifecycle != .active)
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
                        try await store.userResumeFromPause()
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
        .sidebandCard(cornerRadius: 10, fill: theme.amberSoft, borderColor: theme.amber.opacity(0.4))
    }
}
