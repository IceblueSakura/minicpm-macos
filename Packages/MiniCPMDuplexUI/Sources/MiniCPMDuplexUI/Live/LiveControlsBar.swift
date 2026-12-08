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
    let onFailure: (String?) -> Void
    @FocusState private var editorFocused: Bool
    @State private var localListenMode = "freeTalk"
    @State private var isHoldingPushToListen = false
    @State private var liveTextDraft = ""
    @State private var isSendingLiveText = false
    @State private var frameTask: Task<Void, Never>?
    @State private var pending: PendingFrame?
    @State private var coListenSource: CoListenSource = .off
    @State private var showsCoListenNotice = false

    private enum CoListenSource: String {
        case off = "关闭"
        case singleApp = "指定应用音"
        case systemOutput = "系统输出（排除自身）"
    }

    init(
        store: DuplexSessionStore,
        media: WorkspaceMediaAccess,
        showcase: ReviewShowcaseState = ReviewShowcaseState(),
        liveListenMode: Binding<String>? = nil,
        onCaptureHDScreenFrame: (() async throws -> Data)?,
        onChooseHDImageFrame: (() async throws -> Data)?,
        onOpenAnnotate: (() -> Void)? = nil,
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.showcase = showcase
        self.liveListenMode = liveListenMode
        self.onCaptureHDScreenFrame = onCaptureHDScreenFrame
        self.onChooseHDImageFrame = onChooseHDImageFrame
        self.onOpenAnnotate = onOpenAnnotate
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

    private var activeChannelNames: [String] {
        guard store.lifecycle == .active else { return [] }
        var channels: [String] = []
        if store.hardwareCapture.micCapturing { channels.append("麦") }
        if store.hardwareCapture.cameraSending { channels.append("摄像头") }
        if store.hardwareCapture.screenSending || store.l1VisionStatus?.isModelSeeingFrames == true || showcase.showsLiveViewfinderPreview {
            channels.append("看屏")
        }
        if coListenSource != .off { channels.append("系统音") }
        return channels
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                LiveTurnBadge(store: store, showsCaptureDot: activeChannelNames.isEmpty)
                if !activeChannelNames.isEmpty {
                    L1CapturePill(channels: activeChannelNames)
                }
                LiveWaveformStrip(store: store, style: .regular)
                Picker("倾听模式", selection: listenModeBinding) {
                    Text("自由对话").tag("freeTalk")
                    Text("按键倾听").tag("pushToListen")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("按键倾听只在按下按键时听你说，松开后它仍会继续说完；自由对话全程连续收听")
            }

            if showcase.showsLiveViewfinderPreview {
                liveViewfinderStrip
            }

            if store.lifecycle == .paused {
                LivePauseBanner(store: store, compact: false) { onFailure($0) }
            }

            if showsCoListenNotice {
                HStack(spacing: 8) {
                    Image(systemName: "ear.badge.checkmark").foregroundStyle(theme.cinnabar)
                    Text("正在一起听系统声音（\(coListenSource.rawValue)），共听会议或通话时请确认各方知情同意。")
                        .font(.caption2).foregroundStyle(theme.ink)
                    Spacer()
                    Button("知道了") { showsCoListenNotice = false }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .sidebandCard(cornerRadius: 8, fill: theme.cinnabarSoft.opacity(0.65), borderColor: theme.cinnabar.opacity(0.3))
            }

            if let pending { pendingCard(pending) }

            if store.capabilities.allows(.duplexTextInject) {
                SidebandHairline()
                HStack(spacing: 8) {
                    TextField(pending == nil ? "通话中发文字补充…" : "补充说明（可选）", text: $liveTextDraft)
                        .textFieldStyle(.plain).focused($editorFocused)
                        .onSubmit { if pending == nil { sendLiveText() } else { sendPendingFrame() } }
                        .disabled(store.lifecycle != .active)
                    if pending == nil {
                        Button("发送", action: sendLiveText)
                            .buttonStyle(.bordered)
                            .disabled(!canSendLiveText)
                    }
                }
            }

            SidebandHairline()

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
        .onChange(of: listenModeBinding.wrappedValue, initial: true) { _, mode in
            isHoldingPushToListen = false
            if mode == "pushToListen" {
                store.setMicMuted(true)
            } else {
                store.setMicMuted(false)
            }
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
        .sidebandCard(cornerRadius: 10)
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
            Button { pending = nil } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
                .buttonStyle(.plain).foregroundStyle(theme.ink2).accessibilityLabel("取消待发图片").disabled(frameTask != nil)
        }
        .padding(6)
        .sidebandCard(cornerRadius: 9)
    }

    @ViewBuilder private var voiceControls: some View {
        if isPushToListenMode {
            PushToListenButton(isHolding: $isHoldingPushToListen, isEnabled: store.lifecycle == .active) { holding in
                store.setMicMuted(!holding)
            }
            .help("按住按键期间才收听你说话；松开后不听，但它仍会继续说完")
        }
        Button("停下回应") { runLiveAction { try await store.interruptResponse() } }
            .buttonStyle(.bordered).disabled(store.lifecycle != .active)
        if !isPushToListenMode {
            Button(store.forceListen ? "取消先听我说" : "先听我说") {
                runLiveAction { try await store.setForceListen(!store.forceListen) }
            }
            .minicpmSecondaryPill(highlighted: store.forceListen)
            .disabled(store.lifecycle != .active)
            Button(store.micOn ? "静音麦" : "取消静音") { store.setMicMuted(store.micOn) }
                .buttonStyle(.bordered).disabled(!store.isLiveNonEnded)
        }
    }

    @ViewBuilder private var liveFrameControls: some View {
        let captureScreen = store.capabilities.allows(.screenSharing) ? onCaptureHDScreenFrame : nil
        if store.capabilities.allows(.visionStillFrame), captureScreen != nil || onChooseHDImageFrame != nil {
            Menu("画面 / 圈注") {
                if let captureScreen {
                    Button("截取当前屏幕（待发预览）", systemImage: "macwindow") { acquireFrame("屏幕截图.jpg", using: captureScreen) }
                }
                if let onOpenAnnotate {
                    Button("定格并圈注…", systemImage: "pencil.tip.crop.circle", action: onOpenAnnotate)
                }
                if let onChooseHDImageFrame {
                    Button("选取图片", systemImage: "photo") { acquireFrame("高清图片.jpg", using: onChooseHDImageFrame) }
                }
                Divider()
                Button(showcase.showsLiveViewfinderPreview ? "停止看屏预览" : "窗口/区域持续看屏预览",
                       systemImage: "rectangle.inset.filled.and.person.filled") {
                    showcase.showsLiveViewfinderPreview.toggle()
                }
                Button("使用 iPhone 相机", systemImage: "iphone.rear.camera") {
                    onFailure("iPhone 相机暂未开放，请先使用 Mac 内置摄像头。")
                }
            }
            .fixedSize().disabled(!canPrepareFrame).help("也可按 ⌘V 粘贴图片并先预览或圈注")
        }

        Menu {
            Button("关闭系统音频共听") {
                coListenSource = .off
                showsCoListenNotice = false
            }
            Button("仅听指定应用") {
                coListenSource = .singleApp
                showsCoListenNotice = true
            }
            Button("系统全部声音（排除 Sideband）") {
                coListenSource = .systemOutput
                showsCoListenNotice = true
            }
        } label: {
            Label(coListenSource == .off ? "共听系统音" : "共听：\(coListenSource.rawValue)",
                  systemImage: coListenSource == .off ? "speaker.wave.2" : "speaker.wave.2.fill")
                .foregroundStyle(coListenSource == .off ? theme.ink : theme.cinnabar)
        }
        .fixedSize()
        .disabled(!store.isLiveNonEnded)
        .help("开启后可一起听选定应用或系统的声音")
    }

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

private struct PushToListenButton: View {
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
