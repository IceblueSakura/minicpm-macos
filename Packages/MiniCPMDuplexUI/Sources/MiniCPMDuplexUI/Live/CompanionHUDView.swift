import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// Desktop Companion HUD (functional layer: `.ultraThinMaterial`, zero performance numbers, strict L1 cinnabar border).
public struct CompanionHUDView: View {
    @Environment(\.minicpmTheme) private var theme
    private let store: DuplexSessionStore
    @Binding private var isExpanded: Bool
    @State private var quickText = ""
    @State private var isSendingQuickText = false

    private let onOpenMainWindow: () -> Void
    private let onCloseHUD: (() -> Void)?
    private let onQuickScreenshot: (() -> Void)?

    public init(
        store: DuplexSessionStore,
        isExpanded: Binding<Bool>,
        onOpenMainWindow: @escaping () -> Void,
        onCloseHUD: (() -> Void)? = nil,
        onQuickScreenshot: (() -> Void)? = nil
    ) {
        self.store = store
        self._isExpanded = isExpanded
        self.onOpenMainWindow = onOpenMainWindow
        self.onCloseHUD = onCloseHUD
        self.onQuickScreenshot = onQuickScreenshot
    }

    private var latestSubtitle: String {
        for entry in store.transcript.reversed() {
            if case .model(let text, _) = entry.kind { return text }
        }
        return "随时可以开口，或展开主对话窗处理文档。"
    }

    public var body: some View {
        Group {
            if isExpanded { expandedPanel } else { collapsedCapsule }
        }
        .animation(.snappy(duration: 0.2), value: isExpanded)
        .animation(.easeInOut(duration: 0.16), value: store.isActivelyCapturing)
    }

    private var collapsedCapsule: some View {
        HStack(spacing: 10) {
            CompanionTurnBadge(store: store)
            CompanionWaveformStrip(store: store, style: .compact)
                .frame(width: 82)
            Button { isExpanded = true } label: {
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            Button(action: onOpenMainWindow) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption.weight(.semibold)).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(borderColor, lineWidth: borderWidth)
                .allowsHitTesting(false)
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CompanionTurnBadge(store: store)
                Spacer(minLength: 8)
                Button(action: onOpenMainWindow) {
                    Label("主窗", systemImage: "macwindow").font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button { isExpanded = false } label: {
                    Image(systemName: "chevron.up").font(.caption.weight(.semibold)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)

                if let onCloseHUD {
                    Button(action: onCloseHUD) {
                        Image(systemName: "xmark").font(.caption.weight(.semibold)).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }
            }

            CompanionWaveformStrip(store: store, style: .regular)

            if store.lifecycle == .paused {
                HStack(spacing: 8) {
                    Image(systemName: "pause.circle.fill").foregroundStyle(theme.amber)
                    Text(store.pauseReason == .headphoneUnplugged ? "耳机断开了，已暂停。确认后外放继续。" : "实时已暂停，点继续恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(store.pauseReason == .headphoneUnplugged ? "外放继续" : "继续") {
                        Task { try? await store.userResumeFromPause() }
                    }
                    .font(.caption.weight(.semibold))
                    .minicpmProminentPill()
                }
                .padding(8)
                .background(theme.amberSoft, in: .rect(cornerRadius: 10))
            }

            HStack(alignment: .top, spacing: 6) {
                Text("MiniCPM").font(.caption2.weight(.semibold)).foregroundStyle(theme.jade).padding(.top, 1)
                Text(latestSubtitle).font(.callout).foregroundStyle(.primary).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))

            // Controls (End always last in cinnabar)
            HStack(spacing: 6) {
                if store.isLiveNonEnded {
                    hudPill("停下", systemName: "hand.raised.fill", highlighted: false) {
                        Task { try? await store.interruptResponse() }
                    }
                    hudPill("先听我说", systemName: "ear.fill", highlighted: store.forceListen) {
                        Task { try? await store.setForceListen(!store.forceListen) }
                    }
                    hudPill(store.micOn ? "静音" : "已静音", systemName: store.micOn ? "mic.fill" : "mic.slash.fill", highlighted: false) {
                        store.setMicMuted(store.micOn)
                    }
                    Spacer(minLength: 4)
                    Button {
                        Task { await store.endLiveSession() }
                    } label: {
                        Label("结束", systemImage: "xmark").font(.caption.weight(.semibold))
                    }
                    .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
                } else {
                    Button {
                        Task { try? await store.startLiveSession() }
                    } label: {
                        Label("开始实时会话", systemImage: "waveform").font(.callout.weight(.semibold)).frame(maxWidth: .infinity)
                    }
                    .minicpmProminentPill()
                    .disabled(!store.capabilities.allows(.liveVoice) || !store.isModelLoaded)
                }
            }

            // Quick screenshot + single-line input (capability-gated)
            if store.capabilities.allows(.visionStillFrame) || store.capabilities.allows(.duplexTextInject) {
                HStack(spacing: 6) {
                    if store.capabilities.allows(.visionStillFrame), let onQuickScreenshot {
                        Button(action: onQuickScreenshot) {
                            Image(systemName: "viewfinder.rectangular")
                                .font(.callout)
                                .frame(width: 28, height: 28)
                                .background(.primary.opacity(0.06), in: .circle)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.lifecycle != .active)
                        .help("截屏让它看")
                    }
                    if store.capabilities.allows(.duplexTextInject) {
                        HStack(spacing: 4) {
                            TextField("补充一句，或让它看屏幕…", text: $quickText)
                                .textFieldStyle(.plain)
                                .font(.callout)
                                .onSubmit(submitQuickText)
                            if canSubmitQuickText {
                                Button(action: submitQuickText) {
                                    Image(systemName: "arrow.up.circle.fill")
                                        .font(.callout)
                                        .foregroundStyle(theme.jade)
                                }
                                .buttonStyle(.plain)
                                .help("发送文字补充")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.primary.opacity(0.06), in: .capsule)
                        .disabled(store.lifecycle != .active || isSendingQuickText)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 392)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(borderColor, lineWidth: borderWidth)
                .allowsHitTesting(false)
        }
    }

    private var canSubmitQuickText: Bool {
        store.lifecycle == .active && !isSendingQuickText &&
            !quickText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitQuickText() {
        let trimmed = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard store.lifecycle == .active, !isSendingQuickText, !trimmed.isEmpty else { return }
        let draft = quickText
        isSendingQuickText = true
        Task {
            defer { isSendingQuickText = false }
            try? await store.injectDuplexText(trimmed)
            if quickText == draft { quickText = "" }
        }
    }

    private var borderColor: Color {
        if store.isActivelyCapturing { return theme.cinnabar.opacity(0.7) }
        if store.lifecycle == .paused { return theme.amber.opacity(0.75) }
        return Color.primary.opacity(0.12)
    }

    private var borderWidth: CGFloat {
        (store.isActivelyCapturing || store.lifecycle == .paused) ? 1.25 : 0.75
    }

    private func hudPill(_ title: String, systemName: String, highlighted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemName)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(highlighted ? theme.jadeSoft : Color.primary.opacity(0.08), in: .capsule)
                .foregroundStyle(highlighted ? theme.jade : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

private struct CompanionWaveformStrip: View {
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

private struct CompanionTurnBadge: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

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
        switch store.turnState {
        case .preparing, .paused, .restarting: theme.amber
        case .userSpeaking, .overlap: theme.ink
        case .listening, .responding, .forceListen: theme.jade
        }
    }

    private var formattedElapsed: String {
        String(format: "%02d:%02d", store.elapsedSeconds / 60, store.elapsedSeconds % 60)
    }

    var body: some View {
        HStack(spacing: 6) {
            if store.isActivelyCapturing {
                Circle().fill(theme.cinnabar).frame(width: 7, height: 7)
            }
            Circle().fill(turnLightColor).frame(width: 7, height: 7)
            Text(statusWord).font(.caption.weight(.medium)).foregroundStyle(.primary)
            if store.isLiveNonEnded {
                Text(formattedElapsed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}
