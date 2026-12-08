import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

public enum WorkspaceDisplayMode: String, Hashable, Sendable {
    case conversation
    case flow
}

/// The main minimalist two-column conversation workspace (no right-side inspector, no duplicate second header bar;
/// single native macOS 26 Toolbar lives in `MacMainWindowView`, deep metrics live in `⌥⌘P`).
public struct LiveWorkspaceView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding private var displayMode: WorkspaceDisplayMode
    @Binding private var showsModelSwitcher: Bool
    @State private var showsLocalRedaction = false
    @State private var showsPermissionPrePrompt = false
    @State private var annotateTitle: String?
    @State private var videoTimestampTitle: String?
    @State private var failure: String?
    @State private var scrollTarget: UUID?
    @State private var lightbox: MediaLightboxSelection?

    private let store: DuplexSessionStore
    private let onChooseModelDirectory: () -> Void
    private let onToggleCompanionHUD: () -> Void
    private let onOpenModelLibrary: (() -> Void)?
    private let onOpenLocalRedaction: (() -> Void)?
    private let onCaptureHDScreenFrame: (() async throws -> Data)?
    private let onChooseHDImageFrame: (() async throws -> Data)?
    private let replyFont: ReplyFont
    private let customReplyFontFamily: String?
    private let isDeepThinking: Binding<Bool>?
    private let activePersonaTitle: String
    private let availablePersonaTitles: [String]
    private let onSelectPersona: ((String) -> Void)?
    private let savedModelFolderName: String?
    private let onLoadSavedModel: (() -> Void)?
    private let onReloadModel: (() -> Void)?
    private let replayProgress: RecordingPlaybackProgress?
    private let replaySamples: [WaveBarSample]
    private let mediaBridge: WorkspaceMediaBridge
    private let replayBridge: WorkspaceReplayBridge
    private let modelSwitcherDirectories: ModelSwitcherDirectoryAccess
    private let showsContextRing: Bool
    private let showsLoadHairline: Bool
    private let retainUserMicAudio: Bool
    private let retainModelVoiceAudio: Bool
    private let retainSystemCoListenAudio: Bool
    private let showcase: ReviewShowcaseState

    public init(
        store: DuplexSessionStore,
        displayMode: Binding<WorkspaceDisplayMode> = .constant(.conversation),
        showsModelSwitcher: Binding<Bool> = .constant(false),
        onChooseModelDirectory: @escaping () -> Void,
        onToggleCompanionHUD: @escaping () -> Void,
        onOpenModelLibrary: (() -> Void)? = nil,
        onOpenLocalRedaction: (() -> Void)? = nil,
        onCaptureHDScreenFrame: (() async throws -> Data)? = nil,
        onChooseHDImageFrame: (() async throws -> Data)? = nil,
        replyFont: ReplyFont = .system,
        customReplyFontFamily: String? = nil,
        isDeepThinking: Binding<Bool>? = nil,
        activePersonaTitle: String = "日常伴侣",
        availablePersonaTitles: [String] = ["日常伴侣", "口语陪练", "文档导读", "看屏讨论搭档", "简洁直答"],
        onSelectPersona: ((String) -> Void)? = nil,
        savedModelFolderName: String? = nil,
        onLoadSavedModel: (() -> Void)? = nil,
        onReloadModel: (() -> Void)? = nil,
        replayProgress: RecordingPlaybackProgress? = nil,
        replaySamples: [WaveBarSample] = [],
        onToggleReplay: (@MainActor (DualTrackRecordingRef) -> Void)? = nil,
        mediaBridge: WorkspaceMediaBridge = .init(),
        replayBridge: WorkspaceReplayBridge = .init(),
        modelSwitcherDirectories: ModelSwitcherDirectoryAccess = .init(),
        showsContextRing: Bool = false,
        showsLoadHairline: Bool = false,
        retainUserMicAudio: Bool = true,
        retainModelVoiceAudio: Bool = true,
        retainSystemCoListenAudio: Bool = true,
        showcase: ReviewShowcaseState = ReviewShowcaseState()
    ) {
        self.store = store
        self._displayMode = displayMode
        self._showsModelSwitcher = showsModelSwitcher
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onToggleCompanionHUD = onToggleCompanionHUD
        self.onOpenModelLibrary = onOpenModelLibrary
        self.onOpenLocalRedaction = onOpenLocalRedaction
        self.onCaptureHDScreenFrame = onCaptureHDScreenFrame
        self.onChooseHDImageFrame = onChooseHDImageFrame
        self.replyFont = replyFont
        self.customReplyFontFamily = customReplyFontFamily
        self.isDeepThinking = isDeepThinking
        self.activePersonaTitle = activePersonaTitle
        self.availablePersonaTitles = availablePersonaTitles
        self.onSelectPersona = onSelectPersona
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
        self.showsContextRing = showsContextRing
        self.showsLoadHairline = showsLoadHairline
        self.retainUserMicAudio = retainUserMicAudio
        self.retainModelVoiceAudio = retainModelVoiceAudio
        self.retainSystemCoListenAudio = retainSystemCoListenAudio
        self.showcase = showcase
    }

    public var body: some View {
        let scope = WorkspaceScope(store)
        let media = WorkspaceMediaAccess(bridge: mediaBridge, store: store, scope: scope)
        let replay = WorkspaceReplayPresentation(
            bridge: replayBridge,
            progress: replayProgress,
            fallbackRecordingID: replayProgress?.recordingID ?? store.lastRecording?.id,
            fallbackSamples: replaySamples,
            retainUserMic: retainUserMicAudio,
            retainModelVoice: retainModelVoiceAudio,
            retainSystemAudio: retainSystemCoListenAudio
        )

        VStack(spacing: 0) {
            conversationScroll(media: media, replay: replay).id(scope)

            VStack(alignment: .leading, spacing: 8) {
                WorkspaceStatusBanner(
                    store: store,
                    showcase: showcase,
                    failure: $failure,
                    savedModelFolderName: savedModelFolderName,
                    onChooseModelDirectory: onChooseModelDirectory,
                    onLoadSavedModel: onLoadSavedModel,
                    onReloadModel: onReloadModel,
                    onOpenPermissionPrePrompt: { showsPermissionPrePrompt = true }
                )

                if store.isViewingOtherConversationDuringLive {
                    ReadOnlyOtherLiveBar(store: store) { failure = $0 }
                } else if store.isLiveNonEnded {
                    if showcase.showsLiveHandoffSuggestion, store.lifecycle == .active {
                        LiveHandoffSuggestionBar(
                            targetModelName: ModelCatalog.text15B.displayName,
                            reason: "长文档与精细文字处理",
                            onHandoff: {
                                showcase.showsLiveHandoffSuggestion = false
                                Task {
                                    await store.endLiveSession()
                                    try? await store.switchModel(to: ModelCatalog.text15B)
                                }
                            },
                            onDismiss: { showcase.showsLiveHandoffSuggestion = false }
                        )
                    }
                    LiveControlsBar(
                        store: store,
                        media: media,
                        showcase: showcase,
                        onCaptureHDScreenFrame: onCaptureHDScreenFrame,
                        onChooseHDImageFrame: onChooseHDImageFrame,
                        onOpenAnnotate: { annotateTitle = "实时画面 · 圈注" },
                        onFailure: { failure = $0 }
                    )
                } else if store.capabilities.allows(.turnBasedText) {
                    TurnComposerView(
                        store: store,
                        media: media,
                        showImage: { openLightbox($0, in: media) },
                        onOpenAnnotate: { attachment in annotateTitle = "圈注：\(attachment.filename)" },
                        onOpenLocalRedaction: {
                            if let onOpenLocalRedaction { onOpenLocalRedaction() }
                            else { showsLocalRedaction = true }
                        },
                        onOpenVideoPreview: { videoName in videoTimestampTitle = videoName },
                        isDeepThinking: isDeepThinking,
                        showsContextRing: showsContextRing,
                        showsLoadHairline: showsLoadHairline,
                        quotedText: Bindable(showcase).quotedText,
                        onFailure: { failure = $0 }
                    )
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
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 14)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .id(scope)
        }
        .minicpmPaperBackground()
        .sheet(isPresented: $showsModelSwitcher) {
            ModelSwitcherSheet(
                store: store,
                directoryAccess: modelSwitcherDirectories,
                onChooseModelDirectory: onChooseModelDirectory,
                onOpenModelLibrary: onOpenModelLibrary
            )
        }
        .sheet(isPresented: $showsLocalRedaction) {
            LocalRedactionView(isStandaloneWindow: false, isTemporaryContext: store.isTemporary)
        }
        .sheet(isPresented: $showsPermissionPrePrompt) {
            PermissionPrePromptSheet()
        }
        .sheet(isPresented: Binding(get: { annotateTitle != nil }, set: { if !$0 { annotateTitle = nil } })) {
            AnnotateSheetView(title: annotateTitle ?? "极简圈注指代") { count in
                if count > 0 {
                    failure = "已在预览图上标出 \(count) 处圈注重点（仅驻留当前内存）。"
                }
            }
        }
        .sheet(isPresented: Binding(get: { videoTimestampTitle != nil }, set: { if !$0 { videoTimestampTitle = nil } })) {
            videoTimestampPreviewSheet(title: videoTimestampTitle ?? "本地视频时间戳精看")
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
                        ConversationFlowTraceView(
                            timeline: store.timeline,
                            recordings: store.recordings,
                            media: media,
                            replay: replay,
                            isLive: store.isLiveNonEnded
                        ) { id in
                            displayMode = .conversation
                            scrollTarget = id
                        }
                    } else {
                        LiveConversationTimeline(
                            store: store,
                            showcase: showcase,
                            onChooseModelDirectory: onChooseModelDirectory,
                            onToggleCompanionHUD: onToggleCompanionHUD,
                            onOpenModelSwitcher: {
                                guard !store.isLiveNonEnded else { return }
                                showsModelSwitcher = true
                            },
                            onQuoteText: { text in
                                showcase.quotedText = text
                            },
                            replyFont: replyFont,
                            customReplyFontFamily: customReplyFontFamily,
                            activePersonaTitle: activePersonaTitle,
                            availablePersonaTitles: availablePersonaTitles,
                            onSelectPersona: onSelectPersona,
                            savedModelFolderName: savedModelFolderName,
                            onLoadSavedModel: onLoadSavedModel,
                            replay: replay,
                            media: media,
                            showImage: { openLightbox($0, in: media) },
                            onFailure: { failure = $0 }
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .task(id: scrollTarget) {
                guard let target = scrollTarget, displayMode == .conversation else { return }
                await Task.yield()
                guard !Task.isCancelled, media.isCurrent else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { reader.scrollTo(target, anchor: .top) }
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

    private func videoTimestampPreviewSheet(title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: "film")
                    .font(.headline)
                Spacer()
                Button("关闭") { videoTimestampTitle = nil }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            Text("仅归档关键帧缩略图与时间戳摘要，不拷贝原视频；临时对话全部帧仅驻内存。")
                .font(.caption)
                .foregroundStyle(theme.ink2)
            VStack(alignment: .leading, spacing: 8) {
                timestampRow("00:08", "出现启动日志与错误弹窗（点击可查看高清原帧或 OCR 提字）")
                timestampRow("00:24", "在终端切换配置并复现错误")
                timestampRow("00:41", "恢复完成，状态栏恢复正常")
            }
            .padding(12)
            .sidebandCard(cornerRadius: 10)

            HStack(spacing: 8) {
                Spacer()
                Button("隐私脱敏") {
                    videoTimestampTitle = nil
                    if let onOpenLocalRedaction { onOpenLocalRedaction() }
                    else { showsLocalRedaction = true }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                Button("圈注原帧") {
                    videoTimestampTitle = nil
                    annotateTitle = "视频原帧圈注：\(title)"
                }
                .minicpmProminentPill()
                .controlSize(.regular)
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
    }

    private func timestampRow(_ time: String, _ desc: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(time)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(theme.jade)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(theme.jadeSoft, in: .capsule)
            Text(desc)
                .font(.caption)
                .foregroundStyle(theme.ink)
        }
    }
}

/// Complete 11-level priority status banner (`docs/product/state-and-invariants.md`), showing strictly one top item.
private struct WorkspaceStatusBanner: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    @Bindable var showcase: ReviewShowcaseState
    @Binding var failure: String?
    let savedModelFolderName: String?
    let onChooseModelDirectory: () -> Void
    let onLoadSavedModel: (() -> Void)?
    let onReloadModel: (() -> Void)?
    let onOpenPermissionPrePrompt: () -> Void

    var body: some View {
        if showcase.activeBannerDemo != .none {
            demoBanner(showcase.activeBannerDemo)
        } else if store.isViewingOtherConversationDuringLive {
            bannerRow(
                icon: "waveform",
                tint: theme.jade,
                background: theme.jadeSoft,
                border: theme.jade.opacity(0.35),
                text: "正在另一个对话中进行实时通话。切换或新请求专才前须先确认结束原实时会话（L4）。"
            ) {
                Button("返回通话") { try? store.returnToLiveConversation() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("结束原实时并切模") {
                    Task { await store.endLiveSession() }
                }
                .minicpmDangerPill()
                .controlSize(.small)
            }
        } else if case .quarantined(let reason, let waiting) = store.bundleState {
            bannerRow(
                icon: "exclamationmark.triangle.fill",
                tint: theme.cinnabar,
                background: theme.cinnabarSoft,
                border: theme.cinnabar.opacity(0.35),
                text: waiting
                    ? "后台推理服务正在重置（\(RuntimeCopy.faultReason(reason, technical: store.showsTechInfo))）…"
                    : "后台推理服务已重置，请重新载入模型。"
            ) {
                if !waiting {
                    Button("重新选择目录…", action: onChooseModelDirectory)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        } else if let err = failure ?? store.lastRuntimeError {
            bannerRow(
                icon: "exclamationmark.triangle",
                tint: theme.cinnabar,
                background: theme.cinnabarSoft,
                border: theme.cinnabar.opacity(0.35),
                text: err
            ) {
                Button("知道了") {
                    failure = nil
                    store.dismissRuntimeError()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if case .failed(let reason) = store.bundleState, !store.timeline.isEmpty {
            bannerRow(
                icon: "exclamationmark.triangle",
                tint: theme.cinnabar,
                background: theme.cinnabarSoft,
                border: theme.cinnabar.opacity(0.35),
                text: RuntimeCopy.faultReason(reason, technical: store.showsTechInfo)
            ) {
                Button("重新载入", action: onLoadSavedModel ?? onChooseModelDirectory)
                    .minicpmProminentPill()
                    .controlSize(.small)
            }
        } else if case .loading(let stage, let progress) = store.bundleState, !store.timeline.isEmpty {
            HStack(spacing: 10) {
                ProgressView(value: progress).frame(width: 96)
                Text("\(RuntimeCopy.loadingStage(stage, technical: store.showsTechInfo))…")
                    .font(.caption).foregroundStyle(theme.ink2)
                Spacer()
            }
            .padding(10)
            .sidebandCard(cornerRadius: 10)
        } else if case .unloading = store.bundleState, !store.timeline.isEmpty {
            bannerRow(icon: "arrow.triangle.2.circlepath", tint: theme.ink2, background: theme.raised, border: theme.line, text: "正在释放模型内存…") {
                EmptyView()
            }
        } else if let remaining = store.idleCountdownSeconds, store.lifecycle == .active {
            bannerRow(
                icon: "clock",
                tint: theme.amber,
                background: theme.amberSoft,
                border: theme.amber.opacity(0.4),
                text: "长时间未听到声音，将在 \(remaining) 秒后自动暂停。"
            ) {
                Button("继续聊") { store.keepLiveSessionAlive() }
                    .minicpmProminentPill()
                    .controlSize(.small)
            }
        } else if !store.isModelLoaded, store.capabilities.allows(.turnBasedText), !store.timeline.isEmpty, !store.isLiveNonEnded {
            bannerRow(icon: "cube", tint: theme.ink2, background: theme.raised, border: theme.line, text: "当前未载入模型，草稿已保留。") {
                if let folder = savedModelFolderName, let load = onLoadSavedModel {
                    Button("载入上次模型（\(folder)）", action: load)
                        .minicpmProminentPill()
                        .controlSize(.small)
                } else {
                    Button("选择模型目录…", action: onChooseModelDirectory)
                        .minicpmProminentPill()
                        .controlSize(.small)
                }
            }
        } else if store.pendingReloadRequired, !store.isLiveNonEnded {
            bannerRow(icon: "arrow.clockwise", tint: theme.amber, background: theme.amberSoft, border: theme.amber.opacity(0.4), text: "参数已改动，将在重新载入模型后生效。") {
                if let reload = onReloadModel {
                    Button("立即重载", action: reload)
                        .minicpmProminentPill()
                        .controlSize(.small)
                        .disabled(store.isGeneratingTurn)
                }
            }
        } else if !store.isLiveNonEnded {
            CapabilityGapBanner(store: store) { failure = $0 }
        }
    }

    @ViewBuilder
    private func demoBanner(_ demo: ReviewShowcaseState.BannerDemo) -> some View {
        let dismissButton = Button("关闭演示") { showcase.activeBannerDemo = .none }
            .buttonStyle(.bordered)
            .controlSize(.small)
        switch demo {
        case .none:
            EmptyView()
        case .permissionDenied:
            bannerRow(icon: "hand.raised.fill", tint: theme.cinnabar, background: theme.cinnabarSoft, border: theme.cinnabar.opacity(0.35),
                      text: "#1 屏幕录制权限未开启。当前无法看屏幕，其余纯文字与语音对话照常可用。") {
                Button("查看权限说明", action: onOpenPermissionPrePrompt)
                    .minicpmProminentPill().controlSize(.small)
                dismissButton
            }
        case .offlineBlocked:
            bannerRow(icon: "wifi.slash", tint: theme.amber, background: theme.amberSoft, border: theme.amber.opacity(0.4),
                      text: "#2 当前处于离线模式，已阻断本次外网请求（I3）；本机推理与本地功能照常可用。") {
                dismissButton
            }
        case .engineUnresponsive:
            bannerRow(icon: "exclamationmark.triangle", tint: theme.cinnabar, background: theme.cinnabarSoft, border: theme.cinnabar.opacity(0.35),
                      text: "#3 连不上本机模型。它没有响应，你写的内容和附件会留在这里。") {
                Button("重试连接") { showcase.activeBannerDemo = .none }
                    .minicpmProminentPill().controlSize(.small)
                dismissButton
            }
        case .modelDownloading:
            bannerRow(icon: "arrow.down.circle", tint: theme.jade, background: theme.jadeSoft, border: theme.jade.opacity(0.35),
                      text: "#4 正在下载并校验 MiniCPM5（LES 闪存流式）· 62%（可先浏览历史对话）。") {
                dismissButton
            }
        case .swapFailed:
            bannerRow(icon: "exclamationmark.circle", tint: theme.cinnabar, background: theme.cinnabarSoft, border: theme.cinnabar.opacity(0.35),
                      text: "#5 目标模型超出当前设备可用统一内存，已安全回退到 MiniCPM-o，草稿未丢失。") {
                dismissButton
            }
        case .crashedLoading:
            bannerRow(icon: "arrow.uturn.backward.circle", tint: theme.amber, background: theme.amberSoft, border: theme.amber.opacity(0.4),
                      text: "#6 上次载入模型时应用意外退出（I6）。本次已跳过自动载入，等你决定重试或换模型。") {
                Button("换个规格") { showcase.activeBannerDemo = .none }
                    .minicpmProminentPill().controlSize(.small)
                dismissButton
            }
        case .preparing:
            bannerRow(icon: "hourglass", tint: theme.ink2, background: theme.raised, border: theme.line,
                      text: "#7 正在冷启动准备 MiniCPM-o（你可以继续在下方编辑问题，排队最多 1 条）。") {
                dismissButton
            }
        case .switchingModel:
            bannerRow(icon: "arrow.triangle.2.circlepath", tint: theme.jade, background: theme.jadeSoft, border: theme.jade.opacity(0.35),
                      text: "#8 正在按智能路由切换至 MiniCPM-V 4.7（已完成 I4 排空并打包上下文交接）。") {
                dismissButton
            }
        case .otherLiveOccupied:
            bannerRow(icon: "waveform", tint: theme.amber, background: theme.amberSoft, border: theme.amber.opacity(0.4),
                      text: "#9 「周四复盘」正在实时通话中（L4）。切换专才前须先确认结束原实时并排空。") {
                Button("确认结束并切模") { showcase.activeBannerDemo = .none }
                    .minicpmDangerPill().controlSize(.small)
                dismissButton
            }
        case .unexpectedLiveEnded:
            bannerRow(icon: "waveform.badge.exclamationmark", tint: theme.amber, background: theme.amberSoft, border: theme.amber.opacity(0.4),
                      text: "#10 上次实时会话意外结束（L5）。已保留此前转写与已存音轨，现在没有在听。") {
                dismissButton
            }
        case .crashReportOptIn:
            bannerRow(icon: "doc.badge.gearshape", tint: theme.ink2, background: theme.raised, border: theme.line,
                      text: "#11 上次发生异常退出。是否发送不含对话正文与本地路径的脱敏崩溃报告？") {
                Button("预览并发送") { showcase.activeBannerDemo = .none }
                    .minicpmProminentPill().controlSize(.small)
                dismissButton
            }
        }
    }

    private func bannerRow<Trailing: View>(
        icon: String,
        tint: Color,
        background: Color,
        border: Color,
        text: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 6)
            HStack(spacing: 6) { trailing() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .sidebandCard(cornerRadius: 10, fill: background, borderColor: border)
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
        .controlSize(.regular)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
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
                    Label("开始实时语音", systemImage: "waveform")
                }
                .minicpmProminentPill()
                .disabled(!store.canReloadOrStartModel || store.currentPressure == .critical)

                Button("桌面伴侣", systemImage: "macwindow.on.rectangle", action: onToggleCompanionHUD)
                    .buttonStyle(.bordered)
                Spacer(minLength: 8)
                if showsHint {
                    Text("语音对话中支持文字补充与看图")
                        .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                }
            } else if let folder = savedModelFolderName, let loadSaved = onLoadSavedModel {
                Button("载入模型（\(folder)）", action: loadSaved)
                    .minicpmProminentPill()
                    .disabled(!store.canReloadOrStartModel)
                Button("更换目录", action: onChooseModelDirectory)
                    .buttonStyle(.bordered)
                    .disabled(!store.canReloadOrStartModel)
                Spacer(minLength: 8)
                if showsHint {
                    Text("就绪后即可开始实时对话")
                        .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                }
            } else {
                Button("选择模型目录", action: onChooseModelDirectory)
                    .minicpmProminentPill()
                    .disabled(!store.canReloadOrStartModel)
                Spacer(minLength: 8)
                if showsHint {
                    Text("载入模型后即可开始实时对话")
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
            .minicpmDangerPill()
        }
        .controlSize(.small)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
    }
}
