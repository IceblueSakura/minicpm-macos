import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// The main conversation surface; window and Inspector ownership remain with the app shell.
public struct LiveWorkspaceView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsModelSwitcher = false
    @State private var failure: String?
    @State private var displayMode: DisplayMode = .conversation
    @State private var scrollTarget: UUID?
    @State private var lightbox: MediaLightboxSelection?
    private enum DisplayMode: Hashable { case conversation, flow }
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
    private let mediaBridge: WorkspaceMediaBridge
    private let replayBridge: WorkspaceReplayBridge
    private let modelSwitcherDirectories: ModelSwitcherDirectoryAccess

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
        onToggleReplay: (@MainActor (DualTrackRecordingRef) -> Void)? = nil,
        mediaBridge: WorkspaceMediaBridge = .init(),
        replayBridge: WorkspaceReplayBridge = .init(),
        modelSwitcherDirectories: ModelSwitcherDirectoryAccess = .init()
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
        self.mediaBridge = mediaBridge
        var replay = replayBridge
        if replay.toggleReplay == nil { replay.toggleReplay = onToggleReplay }
        self.replayBridge = replay
        self.modelSwitcherDirectories = modelSwitcherDirectories
    }

    public var body: some View {
        let scope = WorkspaceScope(store)
        let media = WorkspaceMediaAccess(bridge: mediaBridge, store: store, scope: scope)
        let replay = WorkspaceReplayPresentation(bridge: replayBridge, progress: replayProgress,
                                                  fallbackRecordingID: replayProgress?.recordingID ?? store.lastRecording?.id,
                                                  fallbackSamples: replaySamples)
        VStack(spacing: 0) {
            quietBar
            InstrumentHairline()
            conversationScroll(media: media, replay: replay).id(scope)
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
                        media: media,
                        onCaptureHDScreenFrame: onCaptureHDScreenFrame,
                        onChooseHDImageFrame: onChooseHDImageFrame,
                        onFailure: { failure = $0 }
                    )
                } else if store.capabilities.allows(.turnBasedText) {
                    TurnComposerView(store: store, media: media, showImage: { openLightbox($0, in: media) }) { failure = $0 }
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
            .id(scope)
        }
        .minicpmPaperBackground()
        .sheet(isPresented: $showsModelSwitcher) {
            ModelSwitcherSheet(store: store, directoryAccess: modelSwitcherDirectories, onChooseModelDirectory: onChooseModelDirectory)
        }
        .sheet(item: $lightbox) { selection in
            MediaLightboxView(selection: selection, media: .init(bridge: mediaBridge, store: store, scope: selection.scope))
        }
        .onChange(of: scope) {
            lightbox = nil
            displayMode = .conversation
            scrollTarget = nil
            failure = nil
            replayBridge.stopReplay?()
        }
        .onChange(of: store.isLiveNonEnded) { _, live in
            if live { replayBridge.stopReplay?() }
        }
    }

    private func conversationScroll(media: WorkspaceMediaAccess, replay: WorkspaceReplayPresentation) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                Group {
                    if displayMode == .flow, hasFlowHistory {
                        ConversationFlowTraceView(timeline: store.timeline, recordings: store.recordings, media: media,
                                                  replay: replay, isLive: store.isLiveNonEnded) { id in
                            displayMode = .conversation
                            scrollTarget = id
                        }
                    } else {
                        LiveConversationTimeline(store: store, onChooseModelDirectory: onChooseModelDirectory,
                                                 onToggleCompanionHUD: onToggleCompanionHUD, onOpenModelSwitcher: openModelSwitcher,
                                                 replyFont: replyFont, savedModelFolderName: savedModelFolderName,
                                                 onLoadSavedModel: onLoadSavedModel, replay: replay, media: media,
                                                 showImage: { openLightbox($0, in: media) }, onFailure: { failure = $0 })
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
            }
            .task(id: scrollTarget) {
                guard let target = scrollTarget, displayMode == .conversation else { return }
                await Task.yield()
                guard !Task.isCancelled, media.isCurrent else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { reader.scrollTo(target, anchor: .top) }
                scrollTarget = nil
            }
        }
    }

    private func openLightbox(_ asset: MediaAssetRef, in media: WorkspaceMediaAccess) {
        guard media.isCurrent else { return }
        let history = store.timeline.flatMap { entry -> [MediaAssetRef] in
            switch entry {
            case .turnMessage(let message): message.attachments.compactMap(\.asset)
            case .liveEntry(let live):
                if case .userNote(_, _, _, let asset?) = live.kind { [asset] } else { [] }
            case .liveSessionCard, .modelSwitch: []
            }
        }
        var seen: Set<UUID> = []
        let assets = (history + store.draftAttachments.compactMap(\.asset) + [asset])
            .filter { $0.kind == .image && seen.insert($0.id).inserted }
        guard !assets.isEmpty else { return }
        lightbox = .init(scope: media.scope, assets: assets, initiallySelected: asset.id)
    }

    private var hasFlowHistory: Bool { !store.timeline.isEmpty || !store.recordings.isEmpty }

    private var quietBar: some View {
        HStack(spacing: 10) {
            ModelInlinePill(store: store, action: openModelSwitcher)
            if hasFlowHistory {
                Picker("工作区视图", selection: $displayMode) {
                    Text("对话").tag(DisplayMode.conversation)
                    Text("流图").tag(DisplayMode.flow)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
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
                    Button("重新选择目录…", action: onChooseModelDirectory).minicpmTextAction(theme.jade)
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
                .minicpmTextAction(theme.ink2)
            }
        } else if case .failed(let reason) = store.bundleState, !store.timeline.isEmpty {
            bannerRow(
                icon: "exclamationmark.triangle",
                tint: theme.cinnabar,
                background: theme.cinnabarSoft,
                text: RuntimeCopy.faultReason(reason, technical: store.showsTechInfo)
            ) {
                Button("重新载入", action: onLoadSavedModel ?? onChooseModelDirectory).minicpmTextAction(theme.jade)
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
                    Button("载入上次模型（\(folder)）", action: load).minicpmTextAction(theme.jade)
                } else {
                    Button("选择模型目录…", action: onChooseModelDirectory).minicpmTextAction(theme.jade)
                }
            }
        } else if store.pendingReloadRequired, !store.isLiveNonEnded {
            bannerRow(icon: "arrow.clockwise", tint: theme.amber, background: theme.amberSoft, text: "参数已改动，将在重新载入模型后生效。") {
                if let reload = onReloadModel {
                    Button("立即重载", action: reload).minicpmTextAction(theme.jade)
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
