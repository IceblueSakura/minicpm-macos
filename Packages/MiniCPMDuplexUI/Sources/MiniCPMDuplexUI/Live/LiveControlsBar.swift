import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveControlsBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let media: WorkspaceMediaAccess
    @Bindable var showcase: ReviewShowcaseState
    let liveListenMode: Binding<String>?
    let onCaptureHDScreenFrame: (() async throws -> Data)?
    let onChooseHDImageFrame: (() async throws -> Data)?
    let onOpenAnnotate: (() -> Void)?
    /// Off while the main window's presence stage already draws the large waveform.
    let showsWaveform: Bool
    let onFailure: (String?) -> Void
    @FocusState private var editorFocused: Bool
    @State private var localListenMode = "freeTalk"
    @State private var isHoldingPushToListen = false
    @State private var liveTextDraft = ""
    @State private var showsTextInput = false
    @State private var isSendingLiveText = false
    @State private var frameTask: Task<Void, Never>?
    @State private var pending: PendingFrame?

    init(
        store: DuplexSessionStore,
        media: WorkspaceMediaAccess,
        showcase: ReviewShowcaseState = ReviewShowcaseState(),
        liveListenMode: Binding<String>? = nil,
        onCaptureHDScreenFrame: (() async throws -> Data)?,
        onChooseHDImageFrame: (() async throws -> Data)?,
        onOpenAnnotate: (() -> Void)? = nil,
        showsWaveform: Bool = true,
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.showcase = showcase
        self.liveListenMode = liveListenMode
        self.onCaptureHDScreenFrame = onCaptureHDScreenFrame
        self.onChooseHDImageFrame = onChooseHDImageFrame
        self.onOpenAnnotate = onOpenAnnotate
        self.showsWaveform = showsWaveform
        self.onFailure = onFailure
    }

    private var listenModeBinding: Binding<String> {
        liveListenMode ?? $localListenMode
    }

    private var isPushToListenMode: Bool {
        listenModeBinding.wrappedValue == "pushToListen"
    }

    private struct PendingFrame {
        let bytes: Data
        let name: String
        let preview: NSImage
        let isJPEG: Bool
    }

    private var activeChannels: [CaptureChannel] {
        guard store.lifecycle == .active else { return [] }
        var channels: [CaptureChannel] = []
        if store.hardwareCapture.micCapturing { channels.append(.microphone) }
        if store.hardwareCapture.cameraSending { channels.append(.camera) }
        if store.hardwareCapture.screenSending || store.l1VisionStatus?.isModelSeeingFrames == true || showsViewfinderDemo {
            channels.append(.screen)
        }
        return channels
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                LiveTurnBadge(store: store, showsCaptureDot: activeChannels.isEmpty)
                L1CapturePill(channels: activeChannels)
                if showsWaveform {
                    LiveWaveformStrip(store: store, style: .regular)
                } else {
                    Spacer(minLength: 0)
                }
            }

            if showsViewfinderDemo {
                liveViewfinderStrip
            }

            if store.lifecycle == .paused {
                LivePauseBanner(store: store, compact: false) { onFailure($0) }
            }

            if let pending { pendingCard(pending) }

            // Text supplement is revealed on demand (打字 button) or for a pending frame's note.
            if store.capabilities.allows(.duplexTextInject), showsTextInput || pending != nil {
                TextField(pending == nil ? "输入文字补充，回车发送" : "补充说明（可选），回车发送", text: $liveTextDraft)
                    .textFieldStyle(.plain).focused($editorFocused)
                    .onSubmit { if pending == nil { sendLiveText() } else { sendPendingFrame() } }
                    .onExitCommand { setTextInput(false) }
                    .disabled(store.lifecycle != .active)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(theme.sunken.opacity(0.6), in: .rect(cornerRadius: 8, style: .continuous))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    voiceControls
                    liveFrameControls
                    Spacer(minLength: 8)
                    endLiveButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { voiceControls }
                    HStack(spacing: 8) {
                        liveFrameControls
                        Spacer(minLength: 8)
                        endLiveButton
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: showsTextInput)
        .animation(.snappy(duration: 0.2), value: pending == nil)
        .controlSize(.small)
        .padding(12)
        // macOS 26+ Liquid Glass rule: never overlay an outer hard cinnabar stroke border on glass;
        // L1 capture state is communicated cleanly via interior L1CapturePill + solid cinnabar End button.
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
        .background {
            WorkspaceImagePaste(composerHasFocus: editorFocused) { bytes in
                guard canPrepareFrame else { return false }
                stage(bytes, name: "粘贴图片")
                return true
            }
        }
        .onChange(of: store.activeLiveSessionUUID) { clearPending() }
        // Appearing (e.g. returning from another conversation) must not undo a mute made elsewhere;
        // only push-to-listen needs the mic closed up front. Real mode changes apply the mode's mic state.
        .onAppear { if isPushToListenMode { store.setMicMuted(true) } }
        .onChange(of: listenModeBinding.wrappedValue) { _, mode in
            isHoldingPushToListen = false
            store.setMicMuted(mode == "pushToListen")
        }
        .onDisappear { clearPending() }
    }

    private var liveViewfinderStrip: some View {
        HStack(spacing: 12) {
            ZStack {
                if showcase.simulatesSensitiveMask {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.86))
                    VStack(spacing: 4) {
                        Image(systemName: "eye.slash.fill")
                            .font(.callout)
                            .foregroundStyle(theme.amber)
                        Text("已自动遮蔽敏感画面")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.sunken)
                    VStack(spacing: 3) {
                        Image(systemName: "macwindow")
                            .font(.callout)
                            .foregroundStyle(theme.jade)
                        Text("选定窗口 · 1 fps")
                            .font(.caption2)
                            .foregroundStyle(theme.ink2)
                    }
                }
            }
            .frame(width: 148, height: 64)
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(showcase.simulatesSensitiveMask ? theme.amber : theme.line, lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(showcase.simulatesSensitiveMask ? "检测到敏感窗口，已自动遮蔽画面" : "每秒看 1 帧 · 可定格圈注")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(showcase.simulatesSensitiveMask ? theme.amber : theme.ink)
                HStack(spacing: 8) {
                    Button(showcase.simulatesSensitiveMask ? "恢复普通画面" : "模拟命中敏感窗") {
                        showcase.simulatesSensitiveMask.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    if let onOpenAnnotate {
                        Button("定格圈注", action: onOpenAnnotate)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }

                    Button("关闭画面") {
                        showcase.showsLiveViewfinderPreview = false
                        showcase.simulatesSensitiveMask = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .sidebandCard()
    }

    private func pendingCard(_ frame: PendingFrame) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: frame.preview).resizable().scaledToFill().frame(width: 54, height: 38)
                .clipShape(.rect(cornerRadius: 6, style: .continuous)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(frame.name).font(.caption.weight(.medium)).foregroundStyle(theme.ink).lineLimit(1)
                Text("待发预览 · 确认后才发送").font(.caption2).foregroundStyle(theme.ink2)
            }
            Spacer(minLength: 6)
            if frameTask != nil { ProgressView().controlSize(.small).accessibilityLabel("正在处理图片") }
            Button("发给模型", action: sendPendingFrame).minicpmProminentPill().keyboardShortcut(.defaultAction)
                .disabled(!canPrepareFrame)
            Button("取消待发图片", systemImage: "xmark") { pending = nil }
                .minicpmIconButton()
                .controlSize(.small)
                .disabled(frameTask != nil)
        }
        .padding(6)
        .sidebandCard()
    }

    private var isModelResponding: Bool { store.turnState == .responding || store.turnState == .overlap }

    @ViewBuilder private var voiceControls: some View {
        if isPushToListenMode {
            PushToListenButton(isHolding: $isHoldingPushToListen, isEnabled: store.lifecycle == .active) { holding in
                store.setMicMuted(!holding)
            }
            .help("按住按键期间才收听你说话；松开后不听，但它仍会继续说完")
        } else {
            Button(store.forceListen ? "取消先听我说" : "先听我说") {
                runLiveAction { try await store.setForceListen(!store.forceListen) }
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
        // Only meaningful while it is speaking; stays in place so the row does not jump.
        Button("停下回应") { runLiveAction { try await store.interruptResponse() } }
            .minicpmSecondaryPill()
            .disabled(store.lifecycle != .active || !isModelResponding)
    }

    private func setTextInput(_ shown: Bool) {
        showsTextInput = shown
        editorFocused = shown
        if !shown { liveTextDraft = "" }
    }

    /// Mode switch lives behind 更多: the bar itself already changes shape with the mode.
    private var moreMenu: some View {
        Menu {
            Picker("倾听方式", selection: listenModeBinding) {
                Text("自由对话（一直在听）").tag("freeTalk")
                Text("按键倾听（按住才听）").tag("pushToListen")
            }
            .pickerStyle(.inline)
        } label: {
            Label("更多", systemImage: "ellipsis")
        }
        .menuStyle(.button).menuIndicator(.hidden).minicpmSecondaryPill()
        .fixedSize()
        .help("更多")
    }

    @ViewBuilder private var liveFrameControls: some View {
        let captureScreen = store.capabilities.allows(.screenSharing) ? onCaptureHDScreenFrame : nil
        if store.capabilities.allows(.visionStillFrame), captureScreen != nil || onChooseHDImageFrame != nil {
            Menu {
                if let captureScreen {
                    Button("截取当前屏幕", systemImage: "macwindow") { acquireFrame("屏幕截图.jpg", using: captureScreen) }
                }
                if let onOpenAnnotate {
                    Button("定格并圈注…", systemImage: "pencil.tip.crop.circle", action: onOpenAnnotate)
                }
                if let onChooseHDImageFrame {
                    Button("选取图片", systemImage: "photo") { acquireFrame("高清图片.jpg", using: onChooseHDImageFrame) }
                }
                if showcase.isDemo {
                    Divider()
                    Button(showcase.showsLiveViewfinderPreview ? "停止看屏预览（演示）" : "持续看屏预览（演示）",
                           systemImage: "rectangle.inset.filled.and.person.filled") {
                        showcase.showsLiveViewfinderPreview.toggle()
                    }
                }
            } label: {
                Label("画面", systemImage: "photo.on.rectangle")
            }
            .menuStyle(.button).menuIndicator(.hidden).minicpmSecondaryPill()
            .fixedSize().disabled(!canPrepareFrame).help("给它看一张截图或图片；也可按 ⌘V 粘贴")
        }
        if store.capabilities.allows(.duplexTextInject) {
            Button { setTextInput(!showsTextInput) } label: {
                Label("打字", systemImage: "keyboard")
            }
            .minicpmSecondaryPill(highlighted: showsTextInput)
            .disabled(store.lifecycle != .active)
            .help("打字补充，回车发送，Esc 收起")
        }
        moreMenu
    }

    /// The continuous viewfinder is a review demo only; real screen capture state comes from `hardwareCapture`.
    private var showsViewfinderDemo: Bool { showcase.isDemo && showcase.showsLiveViewfinderPreview }

    private var endLiveButton: some View {
        Button("结束会话") { Task { await store.endLiveSession() } }
            .minicpmDangerPill()
    }

    private var canPrepareFrame: Bool {
        media.isCurrent && store.lifecycle == .active && store.capabilities.allows(.visionStillFrame) &&
            frameTask == nil && !isSendingLiveText
    }

    private var canSendLiveText: Bool {
        media.isCurrent && store.lifecycle == .active && !isSendingLiveText && frameTask == nil && pending == nil &&
            !liveTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendLiveText() {
        guard canSendLiveText else { return }
        let draft = liveTextDraft
        let session = store.activeLiveSessionUUID
        isSendingLiveText = true
        runLiveAction {
            defer { isSendingLiveText = false }
            try checkLiveScope(session)
            try await store.injectDuplexText(draft)
            if liveTextDraft == draft { liveTextDraft = "" }
        }
    }

    private func stage(_ bytes: Data, name: String) {
        guard bytes.count <= 64 * 1024 * 1024, let image = NSImage(data: bytes) else {
            onFailure("无法预览此图片，请选择常规图片文件。"); return
        }
        onFailure(nil)
        pending = PendingFrame(bytes: bytes, name: name, preview: image, isJPEG: bytes.starts(with: [0xff, 0xd8]))
    }

    private func acquireFrame(_ name: String, using acquire: @escaping () async throws -> Data) {
        guard canPrepareFrame else { return }
        let session = store.activeLiveSessionUUID
        frameTask = runLiveAction {
            defer { frameTask = nil }
            try checkLiveScope(session)
            let bytes = try await acquire()
            try checkLiveScope(session)
            stage(bytes, name: name)
        }
    }

    private func sendPendingFrame() {
        guard canPrepareFrame, let frame = pending, let session = store.activeLiveSessionUUID else { return }
        let draft = liveTextDraft
        let note = store.capabilities.allows(.duplexTextInject) ? draft : nil
        frameTask = runLiveAction {
            defer { frameTask = nil }
            try checkLiveScope(session)
            let jpeg: Data
            if frame.isJPEG, frame.bytes.count <= 4 * 1024 * 1024 {
                jpeg = frame.bytes
            } else if let prepare = media.bridge.prepareLiveJPEG {
                jpeg = try await prepare(frame.bytes)
            } else { throw LiveImageFailure.preparationUnavailable }
            try checkLiveScope(session)
            if let send = media.bridge.sendLiveFrame {
                try await send(jpeg, .image(frame.bytes, filename: frame.name), note, media.scope.conversationID, session)
            } else {
                try await store.sendHDVisionFrame(jpeg, maxSliceNums: 4, note: note)
            }
            pending = nil
            if note != nil, liveTextDraft == draft { liveTextDraft = "" }
        }
    }

    private func checkLiveScope(_ session: UUID?) throws {
        try Task.checkCancellation()
        guard let session, media.isCurrent, store.activeLiveSessionUUID == session, store.lifecycle == .active else {
            throw CancellationError()
        }
    }

    private func clearPending() {
        frameTask?.cancel()
        pending = nil
        liveTextDraft = ""
    }

    @discardableResult
    private func runLiveAction(_ action: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        onFailure(nil)
        return Task {
            do { try await action() } catch is CancellationError {} catch {
                if media.isCurrent { onFailure(error.localizedDescription) }
            }
        }
    }

    private enum LiveImageFailure: LocalizedError {
        case preparationUnavailable
        var errorDescription: String? { "暂时无法直接转换剪贴板图片，请改用「选取图片」。" }
    }
}

struct PushToListenButton: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Binding var isHolding: Bool
    let isEnabled: Bool
    let onHoldingChanged: (Bool) -> Void

    var body: some View {
        Button {} label: {
            Label(isHolding ? "正在倾听…" : "按住倾听", systemImage: isHolding ? "mic.fill" : "mic")
                .font(.caption.weight(.medium))
                .foregroundStyle(!isEnabled ? theme.ink3 : (isHolding ? theme.jade : theme.ink))
                .padding(.horizontal, 10)
                .frame(minHeight: 22)
                .background(isHolding ? theme.jadeSoft : Color.primary.opacity(0.06), in: .capsule)
                .overlay {
                    Capsule()
                        .strokeBorder(
                            isHolding ? theme.jade.opacity(0.45) : theme.line.opacity(0.8),
                            lineWidth: 1 / max(displayScale, 1)
                        )
                        .allowsHitTesting(false)
                }
                .contentShape(.capsule)
        }
        .buttonStyle(HoldTrackingStyle(isEnabled: isEnabled) { pressing in
            guard isHolding != pressing else { return }
            isHolding = pressing
            onHoldingChanged(pressing)
        })
        .disabled(!isEnabled)
        .accessibilityLabel(isHolding ? "正在倾听" : "按住倾听")
    }
}

private struct HoldTrackingStyle: ButtonStyle {
    let isEnabled: Bool
    let onPressingChanged: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .onChange(of: configuration.isPressed) { _, pressing in
                guard isEnabled || !pressing else { return }
                onPressingChanged(pressing)
            }
    }
}
