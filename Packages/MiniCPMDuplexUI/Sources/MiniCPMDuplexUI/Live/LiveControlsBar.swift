import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveControlsBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let media: WorkspaceMediaAccess
    let onCaptureHDScreenFrame: (() async throws -> Data)?
    let onChooseHDImageFrame: (() async throws -> Data)?
    let onOpenAnnotate: (() -> Void)?
    let onFailure: (String?) -> Void
    @FocusState private var editorFocused: Bool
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
        onCaptureHDScreenFrame: (() async throws -> Data)?,
        onChooseHDImageFrame: (() async throws -> Data)?,
        onOpenAnnotate: (() -> Void)? = nil,
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.onCaptureHDScreenFrame = onCaptureHDScreenFrame
        self.onChooseHDImageFrame = onChooseHDImageFrame
        self.onOpenAnnotate = onOpenAnnotate
        self.onFailure = onFailure
    }

    private struct PendingFrame {
        let bytes: Data
        let name: String
        let preview: NSImage
        let isJPEG: Bool
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                LiveTurnBadge(store: store)
                LiveWaveformStrip(store: store, style: .regular)
            }
            if store.lifecycle == .paused {
                LivePauseBanner(store: store, compact: false) { onFailure($0) }
            }
            if showsCoListenNotice {
                HStack(spacing: 8) {
                    Image(systemName: "ear.badge.checkmark").foregroundStyle(theme.cinnabar)
                    Text("已开启系统音频共听预览（\(coListenSource.rawValue)）：所有音频仅在这台设备处理；共听会议或通话内容时请注意遵守各方知情同意（Process Taps 待实测接入）。")
                        .font(.caption2).foregroundStyle(theme.ink)
                    Spacer()
                    Button("知道了") { showsCoListenNotice = false }.font(.caption2).buttonStyle(.bordered)
                }
                .padding(8).background(theme.cinnabarSoft.opacity(0.6), in: .rect(cornerRadius: 8))
            }
            if let pending { pendingCard(pending) }
            if store.capabilities.allows(.duplexTextInject) {
                InstrumentHairline()
                HStack(spacing: 8) {
                    TextField(pending == nil ? "通话中发文字补充…" : "补充说明（可选）", text: $liveTextDraft)
                        .textFieldStyle(.plain).focused($editorFocused)
                        .onSubmit { if pending == nil { sendLiveText() } else { sendPendingFrame() } }
                        .disabled(store.lifecycle != .active)
                    if pending == nil {
                        Button("发送", action: sendLiveText).buttonStyle(.bordered).disabled(!canSendLiveText)
                    }
                }
            }
            InstrumentHairline()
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
        .controlSize(.small).padding(12).glassEffect(.regular, in: .rect(cornerRadius: 18))
        .background {
            WorkspaceImagePaste(composerHasFocus: editorFocused) { bytes in
                guard canPrepareFrame else { return false }
                stage(bytes, name: "粘贴图片")
                return true
            }
        }
        .overlay {
            if store.isActivelyCapturing {
                RoundedRectangle(cornerRadius: 18).strokeBorder(theme.cinnabar.opacity(0.6), lineWidth: 1.25)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: store.activeLiveSessionUUID) { clearPending() }
        .onDisappear { clearPending() }
    }

    private func pendingCard(_ frame: PendingFrame) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: frame.preview).resizable().scaledToFill().frame(width: 54, height: 38)
                .clipShape(.rect(cornerRadius: 6)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(frame.name).font(.caption.weight(.medium)).foregroundStyle(theme.ink).lineLimit(1)
                Text("待发预览 · 确认后才发送").font(.caption2).foregroundStyle(theme.ink2)
            }
            Spacer(minLength: 6)
            if frameTask != nil { ProgressView().controlSize(.small).accessibilityLabel("正在处理图片") }
            Button("发给模型", action: sendPendingFrame).minicpmProminentPill().keyboardShortcut(.defaultAction)
                .disabled(!canPrepareFrame)
            Button { pending = nil } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundStyle(theme.ink2).accessibilityLabel("取消待发图片").disabled(frameTask != nil)
        }
        .padding(6).background(theme.raised, in: .rect(cornerRadius: 9))
    }

    @ViewBuilder private var voiceControls: some View {
        Button("停下回应") { runLiveAction { try await store.interruptResponse() } }
            .buttonStyle(.bordered).disabled(store.lifecycle != .active)
        Button(store.forceListen ? "取消先听我说" : "先听我说") {
            runLiveAction { try await store.setForceListen(!store.forceListen) }
        }
        .buttonStyle(.bordered).disabled(store.lifecycle != .active)
        Button(store.micOn ? "静音麦" : "取消静音") { store.setMicMuted(store.micOn) }
            .buttonStyle(.bordered).disabled(!store.isLiveNonEnded)
    }

    @ViewBuilder private var liveFrameControls: some View {
        let captureScreen = store.capabilities.allows(.screenSharing) ? onCaptureHDScreenFrame : nil
        if store.capabilities.allows(.visionStillFrame), captureScreen != nil || onChooseHDImageFrame != nil {
            Menu("画面 / 圈注 / 相机") {
                if let captureScreen {
                    Button("截取当前屏幕（待发预览）", systemImage: "macwindow") { acquireFrame("屏幕截图.jpg", using: captureScreen) }
                }
                if let onOpenAnnotate {
                    Button("定格并极简圈注…", systemImage: "pencil.tip.crop.circle", action: onOpenAnnotate)
                }
                if let onChooseHDImageFrame {
                    Button("选取本地图片", systemImage: "photo") { acquireFrame("高清图片.jpg", using: onChooseHDImageFrame) }
                }
                Divider()
                Button("窗口/区域持续看屏（待接入）", systemImage: "rectangle.inset.filled.and.person.filled") {
                    onFailure("持续看屏区域选择与敏感窗遮蔽正在适配 ScreenCaptureKit 实测链。")
                }
                Button("iPhone Continuity Camera（待实测）", systemImage: "iphone.rear.camera") {
                    onFailure("Continuity Camera 一键切流将在目标 Apple Silicon 真机实测后启用。")
                }
            }
            .fixedSize().disabled(!canPrepareFrame).help("也可按 ⌘V 粘贴图片并先预览或圈注")
        }

        Menu {
            Button("关闭系统音频共听") {
                coListenSource = .off
                showsCoListenNotice = false
            }
            Button("仅听指定应用（演示）") {
                coListenSource = .singleApp
                showsCoListenNotice = true
            }
            Button("系统全部输出（排除 Sideband）") {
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
        .help("用户主动发起的系统音频共听（仅本机实时处理，[待实测]）")
    }

    private var endLiveButton: some View {
        Button("结束会话") { Task { await store.endLiveSession() } }
            .font(.callout.weight(.semibold))
            .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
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
            // The host archives only after explicit confirmation, using this captured session identity.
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
        var errorDescription: String? { "当前未接入剪贴板图片转换。可改用「选取本地图片」。" }
    }
}
