import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// The main conversation surface; window and Inspector ownership remain with the app shell.
public struct LiveWorkspaceView: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var showsModelSwitcher = false
    @State private var failure: String?
    @State private var liveTextDraft = ""
    @State private var isSendingLiveText = false
    @State private var isSendingHDFrame = false
    private let store: DuplexSessionStore
    private let onChooseModelDirectory: () -> Void
    private let onToggleCompanionHUD: () -> Void
    private let onOpenModelSwitcher: (() -> Void)?
    private let onOpenPerformanceMonitor: (() -> Void)?
    private let onCaptureHDScreenFrame: (() async throws -> Data)?
    private let onChooseHDImageFrame: (() async throws -> Data)?
    private let replyFont: ReplyFont
    private let savedModelFolderName: String?
    private let onLoadSavedModel: (() -> Void)?
    private let onReloadModel: (() -> Void)?
    private let replayProgress: RecordingPlaybackProgress?
    private let replaySamples: [WaveBarSample]
    private let onToggleReplay: ((DualTrackRecordingRef) -> Void)?
    private let onStopReplay: (() -> Void)?

    public init(
        store: DuplexSessionStore,
        onChooseModelDirectory: @escaping () -> Void,
        onToggleCompanionHUD: @escaping () -> Void,
        onOpenModelSwitcher: (() -> Void)? = nil,
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        onCaptureHDScreenFrame: (() async throws -> Data)? = nil,
        onChooseHDImageFrame: (() async throws -> Data)? = nil,
        replyFont: ReplyFont = .system,
        savedModelFolderName: String? = nil,
        onLoadSavedModel: (() -> Void)? = nil,
        onReloadModel: (() -> Void)? = nil,
        replayProgress: RecordingPlaybackProgress? = nil,
        replaySamples: [WaveBarSample] = [],
        onToggleReplay: ((DualTrackRecordingRef) -> Void)? = nil,
        onStopReplay: (() -> Void)? = nil
    ) {
        self.store = store
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onToggleCompanionHUD = onToggleCompanionHUD
        self.onOpenModelSwitcher = onOpenModelSwitcher
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.onCaptureHDScreenFrame = onCaptureHDScreenFrame
        self.onChooseHDImageFrame = onChooseHDImageFrame
        self.replyFont = replyFont
        self.savedModelFolderName = savedModelFolderName
        self.onLoadSavedModel = onLoadSavedModel
        self.onReloadModel = onReloadModel
        self.replayProgress = replayProgress
        self.replaySamples = replaySamples
        self.onToggleReplay = onToggleReplay
        self.onStopReplay = onStopReplay
    }

    public var body: some View {
        VStack(spacing: 0) {
            quietBar
            InstrumentHairline()
            ScrollView {
                LiveConversationTimeline(
                    store: store,
                    onChooseModelDirectory: onChooseModelDirectory,
                    onToggleCompanionHUD: onToggleCompanionHUD,
                    onOpenModelSwitcher: openModelSwitcher,
                    replyFont: replyFont,
                    savedModelFolderName: savedModelFolderName,
                    onLoadSavedModel: onLoadSavedModel,
                    replayProgress: replayProgress,
                    replaySamples: replaySamples,
                    onToggleReplay: onToggleReplay,
                    onStopReplay: onStopReplay
                )
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 10) {
                WorkspaceStatusBanner(
                    store: store,
                    failure: $failure,
                    savedModelFolderName: savedModelFolderName,
                    onChooseModelDirectory: onChooseModelDirectory,
                    onLoadSavedModel: onLoadSavedModel,
                    onReloadModel: onReloadModel
                )
                if store.isViewingOtherConversationDuringLive {
                    ReadOnlyOtherLiveBar(store: store) { failure = $0 }
                } else if store.isLiveNonEnded {
                    LiveControlsBar(
                        store: store,
                        liveTextDraft: $liveTextDraft,
                        isSendingLiveText: $isSendingLiveText,
                        isSendingHDFrame: $isSendingHDFrame,
                        onCaptureHDScreenFrame: onCaptureHDScreenFrame,
                        onChooseHDImageFrame: onChooseHDImageFrame,
                        onFailure: { failure = $0 }
                    )
                } else if store.capabilities.allows(.turnBasedText) {
                    TurnComposerView(store: store) { failure = $0 }
                } else {
                    LiveLaunchBar(
                        store: store,
                        savedModelFolderName: savedModelFolderName,
                        onChooseModelDirectory: onChooseModelDirectory,
                        onLoadSavedModel: onLoadSavedModel,
                        onToggleCompanionHUD: onToggleCompanionHUD,
                        onFailure: { failure = $0 }
                    )
                }
            }
            .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 14)
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .minicpmPaperBackground()
        .sheet(isPresented: $showsModelSwitcher) {
            ModelSwitcherSheet(store: store, onChooseModelDirectory: onChooseModelDirectory)
        }
    }

    private var quietBar: some View {
        HStack(spacing: 10) {
            ModelInlinePill(store: store, action: openModelSwitcher)
            Spacer(minLength: 8)
            Label(privacyLabel, systemImage: "shield")
                .font(.caption).foregroundStyle(theme.ink2).lineLimit(1).help(privacyLabel)
            if let openPerf = onOpenPerformanceMonitor {
                Button(action: openPerf) {
                    Label("打开性能监测窗", systemImage: "chart.xyaxis.line").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain).foregroundStyle(theme.ink2)
                .help("打开性能监测窗 (⌥⌘P)")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }

    private var privacyLabel: String {
        switch store.privacyStatement {
        case .onDevice: "本机处理 · 不离开设备"
        case .onDeviceBackedUp: "本机处理 · 已开启备份"
        case .remoteNotSet: "远程地址未设置"
        case .offlineBlocksRemote: "离线模式 · 已阻止远程处理"
        case .sendingTo(let host): "远程处理 · \(host)"
        }
    }

    private func openModelSwitcher() {
        guard !store.isLiveNonEnded else { return }
        failure = nil
        if let onOpenModelSwitcher { onOpenModelSwitcher() }
        else { showsModelSwitcher = true }
    }
}

private struct WorkspaceStatusBanner: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    @Binding var failure: String?
    let savedModelFolderName: String?
    let onChooseModelDirectory: () -> Void
    let onLoadSavedModel: (() -> Void)?
    let onReloadModel: (() -> Void)?

    var body: some View {
        if store.isViewingOtherConversationDuringLive {
            bannerRow(
                icon: "waveform",
                tint: theme.jade,
                background: theme.jadeSoft,
                text: "正在另一个对话中进行实时通话，当前历史对话为只读浏览。"
            ) {
                Button("返回通话") {
                    try? store.returnToLiveConversation()
                }
                .minicpmProminentPill()
            }
        } else if case .quarantined(let reason, let waiting) = store.bundleState {
            bannerRow(
                icon: "exclamationmark.triangle.fill",
                tint: theme.cinnabar,
                background: theme.cinnabarSoft,
                text: waiting
                    ? "后台推理服务正在重置（\(RuntimeCopy.faultReason(reason, technical: store.showsTechInfo))）…"
                    : "后台推理服务已重置，请重新载入模型。"
            ) {
                if !waiting {
                    Button("重新选择目录…", action: onChooseModelDirectory).buttonStyle(.link)
                }
            }
        } else if let err = failure ?? store.lastRuntimeError {
            bannerRow(
                icon: "exclamationmark.triangle",
                tint: theme.cinnabar,
                background: theme.cinnabarSoft,
                text: err
            ) {
                Button("知道了") {
                    failure = nil
                    store.dismissRuntimeError()
                }
                .buttonStyle(.link)
            }
        } else if case .failed(let reason) = store.bundleState, !store.timeline.isEmpty {
            bannerRow(
                icon: "exclamationmark.triangle",
                tint: theme.cinnabar,
                background: theme.cinnabarSoft,
                text: RuntimeCopy.faultReason(reason, technical: store.showsTechInfo)
            ) {
                Button("重新载入", action: onLoadSavedModel ?? onChooseModelDirectory).buttonStyle(.link)
            }
        } else if case .loading(let stage, let progress) = store.bundleState, !store.timeline.isEmpty {
            HStack(spacing: 10) {
                ProgressView(value: progress).frame(width: 96)
                Text("\(RuntimeCopy.loadingStage(stage, technical: store.showsTechInfo))…")
                    .font(.caption).foregroundStyle(theme.ink2)
                Spacer()
            }
            .padding(10).background(theme.raised, in: .rect(cornerRadius: 10))
        } else if case .unloading = store.bundleState, !store.timeline.isEmpty {
            bannerRow(icon: "arrow.triangle.2.circlepath", tint: theme.ink2, background: theme.raised, text: "正在释放模型内存…") {
                EmptyView()
            }
        } else if let remaining = store.idleCountdownSeconds, store.lifecycle == .active {
            bannerRow(
                icon: "clock",
                tint: theme.amber,
                background: theme.amberSoft,
                text: "长时间未听到声音，将在 \(remaining) 秒后自动暂停。"
            ) {
                Button("继续聊") { store.keepLiveSessionAlive() }.minicpmProminentPill()
            }
        } else if !store.isModelLoaded, store.capabilities.allows(.turnBasedText), !store.timeline.isEmpty, !store.isLiveNonEnded {
            bannerRow(icon: "cube", tint: theme.ink2, background: theme.raised, text: "当前未载入模型。") {
                if let folder = savedModelFolderName, let load = onLoadSavedModel {
                    Button("载入上次模型（\(folder)）", action: load).buttonStyle(.link)
                } else {
                    Button("选择模型目录…", action: onChooseModelDirectory).buttonStyle(.link)
                }
            }
        } else if store.pendingReloadRequired, !store.isLiveNonEnded {
            bannerRow(icon: "arrow.clockwise", tint: theme.amber, background: theme.amberSoft, text: "参数已改动，将在重新载入模型后生效。") {
                if let reload = onReloadModel {
                    Button("立即重载", action: reload).buttonStyle(.link)
                        .disabled(store.isGeneratingTurn)
                }
            }
        } else if !store.isLiveNonEnded {
            CapabilityGapBanner(store: store) { failure = $0 }
        }
    }

    private func bannerRow<Trailing: View>(
        icon: String,
        tint: Color,
        background: Color,
        text: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.caption).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            trailing()
        }
        .padding(10)
        .background(background, in: .rect(cornerRadius: 10))
    }
}

private struct LiveLaunchBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let savedModelFolderName: String?
    let onChooseModelDirectory: () -> Void
    let onLoadSavedModel: (() -> Void)?
    let onToggleCompanionHUD: () -> Void
    let onFailure: (String?) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            barRow(showsHint: true)
            barRow(showsHint: false)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }

    @ViewBuilder
    private func barRow(showsHint: Bool) -> some View {
        HStack(spacing: 10) {
            if store.isModelLoaded {
                Button {
                    onFailure(nil)
                    Task {
                        do { try await store.requestStartLiveOrPrompt() }
                        catch { onFailure(error.localizedDescription) }
                    }
                } label: {
                    Label("开始实时语音", systemImage: "waveform").font(.callout.weight(.semibold))
                }
                .minicpmProminentPill()
                .disabled(!store.canReloadOrStartModel || store.currentPressure == .critical)

                Button("桌面伴侣", systemImage: "macwindow.on.rectangle", action: onToggleCompanionHUD)
                    .buttonStyle(.bordered)
                Spacer(minLength: 8)
                if showsHint {
                    Text("全双工语音模式 · 通话中支持文字补充与高清看图")
                        .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                }
            } else if let folder = savedModelFolderName, let loadSaved = onLoadSavedModel {
                Button("载入上次模型（\(folder)）", action: loadSaved)
                    .font(.callout.weight(.semibold))
                    .minicpmProminentPill()
                    .disabled(!store.canReloadOrStartModel)
                Button("更换目录…", action: onChooseModelDirectory)
                    .buttonStyle(.bordered)
                    .disabled(!store.canReloadOrStartModel)
                Spacer(minLength: 8)
                if showsHint {
                    Text("就绪后即可开始本机实时对话")
                        .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                }
            } else {
                Button("选择本地模型目录…", action: onChooseModelDirectory)
                    .font(.callout.weight(.semibold))
                    .minicpmProminentPill()
                    .disabled(!store.canReloadOrStartModel)
                Spacer(minLength: 8)
                if showsHint {
                    Text("载入本地模型后开始全双工实时语音")
                        .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                }
            }
        }
    }
}

private struct ReadOnlyOtherLiveBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let onFailure: (String?) -> Void

    var body: some View {
        HStack(spacing: 10) {
            LiveTurnBadge(store: store)
            Spacer(minLength: 8)
            Button("返回实时通话") {
                do { try store.returnToLiveConversation() }
                catch { onFailure(error.localizedDescription) }
            }
            .minicpmProminentPill()
            Button("结束会话") {
                Task { await store.endLiveSession() }
            }
            .font(.callout.weight(.semibold))
            .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

private struct LiveControlsBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    @Binding var liveTextDraft: String
    @Binding var isSendingLiveText: Bool
    @Binding var isSendingHDFrame: Bool
    let onCaptureHDScreenFrame: (() async throws -> Data)?
    let onChooseHDImageFrame: (() async throws -> Data)?
    let onFailure: (String?) -> Void
    @State private var hdFrameTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                LiveTurnBadge(store: store)
                LiveWaveformStrip(store: store, style: .regular)
            }
            if store.lifecycle == .paused {
                LivePauseBanner(store: store, compact: false) { onFailure($0) }
            }
            if store.capabilities.allows(.duplexTextInject) {
                InstrumentHairline()
                HStack(spacing: 8) {
                    TextField("通话中发文字补充…", text: $liveTextDraft)
                        .textFieldStyle(.plain)
                        .onSubmit(sendLiveText)
                        .disabled(store.lifecycle != .active)
                    Button("发送", action: sendLiveText)
                        .buttonStyle(.bordered)
                        .disabled(!canSendLiveText)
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
        .controlSize(.small)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .overlay {
            if store.isActivelyCapturing {
                RoundedRectangle(cornerRadius: 18).strokeBorder(theme.cinnabar.opacity(0.6), lineWidth: 1.25)
                    .allowsHitTesting(false)
            }
        }
        .onDisappear { hdFrameTask?.cancel() }
    }

    @ViewBuilder
    private var voiceControls: some View {
        Button("停下回应") { runLiveAction { try await store.interruptResponse() } }
            .buttonStyle(.bordered)
            .disabled(store.lifecycle != .active)
        Button(store.forceListen ? "取消先听我说" : "先听我说") {
            runLiveAction { try await store.setForceListen(!store.forceListen) }
        }
        .buttonStyle(.bordered)
        .disabled(store.lifecycle != .active)
        Button(store.micOn ? "静音麦" : "取消静音") { store.setMicMuted(store.micOn) }
            .buttonStyle(.bordered)
            .disabled(!store.isLiveNonEnded)
    }

    @ViewBuilder
    private var liveFrameControls: some View {
        let captureScreen = store.capabilities.allows(.screenSharing) ? onCaptureHDScreenFrame : nil
        if store.capabilities.allows(.visionStillFrame), captureScreen != nil || onChooseHDImageFrame != nil {
            let suffix = store.showsTechInfo ? "（最多 4 切片）" : ""
            Menu("发图看图") {
                if let captureScreen {
                    Button("截取当前屏幕\(suffix)", systemImage: "macwindow") { sendHDFrame(using: captureScreen) }
                }
                if let onChooseHDImageFrame {
                    Button("选取本地图片\(suffix)", systemImage: "photo") { sendHDFrame(using: onChooseHDImageFrame) }
                }
            }
            .fixedSize()
            .disabled(store.lifecycle != .active || isSendingHDFrame || isSendingLiveText)
        }
    }

    private var endLiveButton: some View {
        Button("结束会话") { Task { await store.endLiveSession() } }
            .font(.callout.weight(.semibold))
            .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
    }

    private var canSendLiveText: Bool {
        store.lifecycle == .active && !isSendingLiveText && !isSendingHDFrame &&
            !liveTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendLiveText() {
        guard canSendLiveText else { return }
        let draft = liveTextDraft
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        isSendingLiveText = true
        runLiveAction {
            defer { isSendingLiveText = false }
            try await store.injectDuplexText(text)
            if liveTextDraft == draft { liveTextDraft = "" }
        }
    }

    private func sendHDFrame(using acquireJPEG: @escaping () async throws -> Data) {
        guard store.lifecycle == .active, !isSendingHDFrame, !isSendingLiveText else { return }
        let draft = liveTextDraft
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = trimmed.isEmpty || !store.capabilities.allows(.duplexTextInject) ? nil : trimmed
        isSendingHDFrame = true
        hdFrameTask = runLiveAction {
            defer {
                isSendingHDFrame = false
                hdFrameTask = nil
            }
            try Task.checkCancellation()
            let jpeg = try await acquireJPEG()
            try Task.checkCancellation()
            try await store.sendHDVisionFrame(jpeg, maxSliceNums: 4, note: note)
            if note != nil, liveTextDraft == draft { liveTextDraft = "" }
        }
    }

    @discardableResult
    private func runLiveAction(_ action: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        onFailure(nil)
        return Task {
            do { try await action() } catch is CancellationError {} catch { onFailure(error.localizedDescription) }
        }
    }
}
