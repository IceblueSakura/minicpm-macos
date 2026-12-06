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
    @State private var hudNotice: String?

    private let onOpenMainWindow: () -> Void
    private let onCloseHUD: (() -> Void)?
    private let onQuickScreenshot: (() -> Void)?
    private let onIntrinsicSizeChanged: (() -> Void)?

    public init(
        store: DuplexSessionStore,
        isExpanded: Binding<Bool>,
        onOpenMainWindow: @escaping () -> Void,
        onCloseHUD: (() -> Void)? = nil,
        onQuickScreenshot: (() -> Void)? = nil,
        onIntrinsicSizeChanged: (() -> Void)? = nil
    ) {
        self.store = store
        self._isExpanded = isExpanded
        self.onOpenMainWindow = onOpenMainWindow
        self.onCloseHUD = onCloseHUD
        self.onQuickScreenshot = onQuickScreenshot
        self.onIntrinsicSizeChanged = onIntrinsicSizeChanged
    }

    private var latestSubtitle: String {
        for entry in store.transcript.reversed() {
            if case .model(let text, _) = entry.kind { return text }
        }
        if !store.isModelLoaded && !store.isLiveNonEnded {
            return "请先在主窗载入本地模型，就绪后即可通话。"
        }
        return "随时可以开口，或展开主对话窗处理文档。"
    }

    private var channelStatusLine: String {
        let placePrefix: String = switch store.privacyStatement {
        case .onDevice: "本机处理"
        case .onDeviceBackedUp: "本机处理（含备份）"
        case .remoteNotSet: "远程未设置"
        case .offlineBlocksRemote: "离线模式"
        case .sendingTo(let host): "经 \(host)"
        }
        var channels: [String] = []
        if store.hardwareCapture.micCapturing && store.lifecycle == .active { channels.append("听声音") }
        if store.l1VisionStatus?.isModelSeeingFrames == true { channels.append("看画面") }
        if channels.isEmpty {
            if store.lifecycle == .paused { return "已暂停 · 没有在听" }
            if !store.isModelLoaded && !store.isLiveNonEnded { return "\(placePrefix) · 模型未载入" }
            return "\(placePrefix) · 待命中"
        }
        return "\(placePrefix) · \(channels.joined(separator: " · "))"
    }

    public var body: some View {
        Group {
            if isExpanded { expandedPanel } else { collapsedCapsule }
        }
        .animation(.snappy(duration: 0.2), value: isExpanded)
        .animation(.easeInOut(duration: 0.16), value: store.isActivelyCapturing)
        .onChange(of: store.lifecycle) { _, _ in
            hudNotice = nil
            onIntrinsicSizeChanged?()
        }
        .onChange(of: latestSubtitle) { _, _ in onIntrinsicSizeChanged?() }
        .onChange(of: hudNotice) { _, _ in onIntrinsicSizeChanged?() }
    }

    private var collapsedCapsule: some View {
        HStack(spacing: 10) {
            LiveTurnBadge(store: store)
            LiveWaveformStrip(store: store, style: .compact)
                .frame(width: 82)
            if store.isActivelyCapturing {
                HStack(spacing: 5) {
                    if store.hardwareCapture.micCapturing {
                        Image(systemName: "mic.fill").accessibilityLabel("正在听声音")
                    }
                    if store.hardwareCapture.screenSending || store.l1VisionStatus?.isModelSeeingFrames == true {
                        Image(systemName: "rectangle.inset.filled.and.person.filled").accessibilityLabel("正在看屏幕")
                    }
                    if store.hardwareCapture.cameraSending {
                        Image(systemName: "video.fill").accessibilityLabel("正在看摄像头")
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.cinnabar)
            }
            Button { isExpanded = true } label: {
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("展开桌面伴侣")
            Button(action: onOpenMainWindow) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption.weight(.semibold)).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("打开主对话窗")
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
                LiveTurnBadge(store: store)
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
                .help("收起为胶囊")

                if let closeHUD = onCloseHUD {
                    Button(action: closeHUD) {
                        Image(systemName: "xmark").font(.caption.weight(.semibold)).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("隐藏桌面伴侣")
                }
            }

            channelStatusHeader
                .padding(.bottom, -2)

            LiveWaveformStrip(store: store, style: .regular)

            if store.lifecycle == .paused {
                LivePauseBanner(store: store, compact: true) { hudNotice = $0 }
            }

            subtitleSlot
            expandedControlsRow
            quickInputRow
            hudNoticeRow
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

    private var channelStatusHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "shield")
                .foregroundStyle(store.place == .local ? theme.jade : theme.ink2)
            Text(channelStatusLine)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .font(.caption2)
    }

    private var subtitleSlot: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("MiniCPM").font(.caption2.weight(.semibold)).foregroundStyle(theme.jade).padding(.top, 1)
            Text(latestSubtitle)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
    }

    private var expandedControlsRow: some View {
        HStack(spacing: 6) {
            if store.isLiveNonEnded {
                hudPill("停下", systemName: "hand.raised.fill", highlighted: false) {
                    runHUDAction { try await store.interruptResponse() }
                }
                .disabled(store.lifecycle != .active)
                hudPill("先听我说", systemName: "ear.fill", highlighted: store.forceListen) {
                    runHUDAction { try await store.setForceListen(!store.forceListen) }
                }
                .disabled(store.lifecycle != .active)
                hudPill(store.micOn ? "静音麦" : "取消静音", systemName: store.micOn ? "mic.fill" : "mic.slash.fill", highlighted: false) {
                    store.setMicMuted(store.micOn)
                }
                Spacer(minLength: 4)
                Button {
                    hudNotice = nil
                    Task { await store.endLiveSession() }
                } label: {
                    Label("结束", systemImage: "xmark").font(.caption.weight(.semibold))
                }
                .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
            } else {
                Button {
                    runHUDAction { try await store.startLiveSession() }
                } label: {
                    Label("开始实时会话", systemImage: "waveform").font(.callout.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .minicpmProminentPill()
                .disabled(!store.capabilities.allows(.liveVoice) || !store.isModelLoaded)
            }
        }
    }

    @ViewBuilder
    private var quickInputRow: some View {
        if store.capabilities.allows(.visionStillFrame) || store.capabilities.allows(.duplexTextInject) {
            HStack(spacing: 6) {
                if store.capabilities.allows(.visionStillFrame), let screenshotAction = onQuickScreenshot {
                    Button {
                        hudNotice = nil
                        screenshotAction()
                    } label: {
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

    @ViewBuilder
    private var hudNoticeRow: some View {
        if let notice = hudNotice {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.amber)
                Text(notice).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 4)
                Button { hudNotice = nil } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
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
        hudNotice = nil
        Task {
            defer { isSendingQuickText = false }
            do {
                try await store.injectDuplexText(trimmed)
                if quickText == draft { quickText = "" }
            } catch {
                hudNotice = error.localizedDescription
            }
        }
    }

    private func runHUDAction(_ action: @escaping @MainActor () async throws -> Void) {
        hudNotice = nil
        Task {
            do {
                try await action()
            } catch is CancellationError {
            } catch {
                hudNotice = error.localizedDescription
            }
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
