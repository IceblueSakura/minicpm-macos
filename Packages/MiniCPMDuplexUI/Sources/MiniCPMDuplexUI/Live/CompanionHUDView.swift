import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// Minimal non-activating Status & Capture HUD capsule (functional layer: `.ultraThinMaterial`).
/// Holds only base `L1`/`L3` live status controls and quick desktop capture triggers that hand off to the main window.
/// Zero composer input box, zero `⌘K` model switcher, zero memory/performance numbers, and zero redaction entry.
public struct CompanionHUDView: View {
    @Environment(\.minicpmTheme) private var theme
    private let store: DuplexSessionStore
    @Binding private var isExpanded: Bool
    @State private var hudNotice: String?
    @State private var isHoldingPushToListen = false

    private let isPushToListen: Bool
    private let onOpenMainWindow: () -> Void
    private let onCloseHUD: (() -> Void)?
    private let onCaptureFrame: (() -> Void)?

    public init(
        store: DuplexSessionStore,
        isExpanded: Binding<Bool>,
        isPushToListen: Bool = false,
        onOpenMainWindow: @escaping () -> Void,
        onCloseHUD: (() -> Void)? = nil,
        onCaptureFrame: (() -> Void)? = nil
    ) {
        self.store = store
        self._isExpanded = isExpanded
        self.isPushToListen = isPushToListen
        self.onOpenMainWindow = onOpenMainWindow
        self.onCloseHUD = onCloseHUD
        self.onCaptureFrame = onCaptureFrame
    }

    private var activeLiveChannels: [CaptureChannel] {
        guard store.isLiveNonEnded, store.lifecycle == .active else { return [] }
        var channels: [CaptureChannel] = []
        if store.hardwareCapture.micCapturing { channels.append(.microphone) }
        if store.hardwareCapture.cameraSending { channels.append(.camera) }
        if store.hardwareCapture.screenSending || store.l1VisionStatus?.isModelSeeingFrames == true { channels.append(.screen) }
        return channels
    }

    private var latestSubtitle: String {
        for entry in store.transcript.reversed() {
            if case .model(let text, _) = entry.kind { return text }
        }
        return "随时可以开口，或回主对话窗继续。"
    }

    private var idleStatusText: String {
        switch store.bundleState {
        case .loaded: "已就绪"
        case .loading: "加载中"
        case .unloading: "释放中"
        case .failed, .quarantined: "需处理"
        case .unloaded: "未加载"
        }
    }

    public var body: some View {
        Group {
            if isExpanded { expandedPanel } else { collapsedCapsule }
        }
        .onChange(of: store.lifecycle) { _, _ in
            hudNotice = nil
        }
    }

    /// Clicking the capsule body expands it; only "open main window" stays as a separate control.
    private var collapsedCapsule: some View {
        HStack(spacing: 10) {
            Button { isExpanded = true } label: { collapsedStatus }
                .buttonStyle(.plain)
                .help("展开伴侣浮条")
                .accessibilityLabel("展开伴侣浮条")

            Button("打开主对话窗", systemImage: "arrow.up.left.and.arrow.down.right", action: onOpenMainWindow)
                .minicpmIconButton()
                .help("打开主对话窗")
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    private var collapsedStatus: some View {
        HStack(spacing: 10) {
            if store.isLiveNonEnded {
                LiveTurnBadge(store: store, showsCaptureDot: activeLiveChannels.isEmpty)
                L1CapturePill(channels: activeLiveChannels)
                LiveWaveformStrip(store: store, style: .compact)
                    .frame(width: 78)
            } else {
                BrandMark()
                    .frame(width: 14, height: 14)
                StatusDot(store.isModelLoaded ? theme.jade : theme.ink3)
                Text(idleStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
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
                }
                subtitleSlot
                liveControlsRow.drivesStackWidth()
            } else {
                idleHeader.drivesStackWidth()
                captureActionsRow.drivesStackWidth()
            }
            hudNoticeRow
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    private var liveBoundHeader: some View {
        HStack(spacing: 8) {
            LiveTurnBadge(store: store, showsCaptureDot: activeLiveChannels.isEmpty)
            L1CapturePill(channels: activeLiveChannels)
            Spacer(minLength: 4)
            windowChromeButtons
        }
    }

    private var idleHeader: some View {
        HStack(spacing: 8) {
            BrandMark()
                .frame(width: 15, height: 15)
            StatusDot(store.isModelLoaded ? theme.jade : theme.ink3)
            Text("Sideband")
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
            Text("· \(idleStatusText)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 4)
            windowChromeButtons
        }
    }

    @ViewBuilder
    private var windowChromeButtons: some View {
        Button(action: onOpenMainWindow) {
            Label("主窗", systemImage: "macwindow")
        }
        .minicpmSecondaryPill()

        Button("收起伴侣浮条", systemImage: "chevron.up") { isExpanded = false }
            .minicpmIconButton()
            .help("收起伴侣浮条")

        if let closeHUD = onCloseHUD {
            Button("隐藏伴侣浮条", systemImage: "xmark", action: closeHUD)
                .minicpmIconButton()
                .help("隐藏伴侣浮条")
        }
    }

    private var captureActionsRow: some View {
        HStack(spacing: 6) {
            Button {
                runHUDAction { try await store.startLiveSession() }
            } label: {
                Label("实时", systemImage: "waveform")
            }
            .minicpmProminentPill()
            .disabled(!store.capabilities.allows(.liveVoice) || !store.isModelLoaded)
            .help(store.isModelLoaded ? "开始实时语音通话" : "请先在主窗载入支持实时语音的模型")

            if let onCaptureFrame {
                Button(action: onCaptureFrame) {
                    Label("附画面", systemImage: "macwindow.badge.plus")
                }
                .minicpmSecondaryPill()
                .disabled(store.isGeneratingTurn)
                .help("截取当前画面并交付主窗当前对话")
            }

        }
    }

    private var subtitleSlot: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("Sideband").font(.caption2.weight(.semibold)).foregroundStyle(theme.jade).padding(.top, 1)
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
                Label("停下", systemImage: "hand.raised.fill")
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
                    Label("先听我说", systemImage: "ear.fill")
                }
                .minicpmSecondaryPill(highlighted: store.forceListen)
                .disabled(store.lifecycle != .active)

                Button { store.setMicMuted(store.micOn) } label: {
                    Label(store.micOn ? "静音" : "取消静音", systemImage: store.micOn ? "mic" : "mic.slash.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(store.micOn ? theme.ink : theme.amber)
                }
                .minicpmSecondaryPill()
                .disabled(!store.isLiveNonEnded)
                .help(store.micOn ? "静音麦克风" : "取消静音")
            }

            if store.capabilities.allows(.visionStillFrame), let onCaptureFrame {
                Button(action: onCaptureFrame) {
                    Image(systemName: "viewfinder.rectangular")
                }
                .minicpmSecondaryPill()
                .disabled(store.lifecycle != .active)
                .help("截屏送入当前实时通话")
            }

            Spacer(minLength: 4)

            Button {
                hudNotice = nil
                Task { await store.endLiveSession() }
            } label: {
                Label("结束", systemImage: "xmark")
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

    private func runHUDAction(_ action: @escaping @MainActor () async throws -> Void) {
        hudNotice = nil
        Task {
            do { try await action() }
            catch is CancellationError {}
            catch { hudNotice = error.localizedDescription }
        }
    }
}
