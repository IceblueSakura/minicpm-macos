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
    @Environment(\.minicpmMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding private var displayMode: WorkspaceDisplayMode
    @Binding private var showsModelSwitcher: Bool
    @State private var showsPermissionPrePrompt = false
    @State private var quotedText: String?
    @State private var failure: String?
    @State private var scrollTarget: UUID?
    @State private var lightbox: MediaLightboxSelection?

    private static let presenceStageAnchorID = "live-presence-stage"
    @Environment(\.modelDownloads) private var downloads

    private let store: DuplexSessionStore
    private let onChooseModelDirectory: () -> Void
    private let onOpenModelLibrary: (() -> Void)?
    private let onCaptureHDScreenFrame: (() async throws -> Data)?
    private let onChooseHDImageFrame: (() async throws -> Data)?
    private let replyFont: ReplyFont
    private let customReplyFontFamily: String?
    private let defaultDeepThinking: Bool
    private let liveListenMode: Binding<String>?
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

    public init(
        store: DuplexSessionStore,
        displayMode: Binding<WorkspaceDisplayMode> = .constant(.conversation),
        showsModelSwitcher: Binding<Bool> = .constant(false),
        onChooseModelDirectory: @escaping () -> Void,
        onOpenModelLibrary: (() -> Void)? = nil,
        onCaptureHDScreenFrame: (() async throws -> Data)? = nil,
        onChooseHDImageFrame: (() async throws -> Data)? = nil,
        replyFont: ReplyFont = .system,
        customReplyFontFamily: String? = nil,
        defaultDeepThinking: Bool = false,
        liveListenMode: Binding<String>? = nil,
        activePersonaTitle: String = LS("日常伴侣"),
        availablePersonaTitles: [String] = PersonaPresetItem.defaults.map(\.title),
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
        showsContextRing: Bool = false
    ) {
        self.store = store
        self._displayMode = displayMode
        self._showsModelSwitcher = showsModelSwitcher
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onOpenModelLibrary = onOpenModelLibrary
        self.onCaptureHDScreenFrame = onCaptureHDScreenFrame
        self.onChooseHDImageFrame = onChooseHDImageFrame
        self.replyFont = replyFont
        self.customReplyFontFamily = customReplyFontFamily
        self.defaultDeepThinking = defaultDeepThinking
        self.liveListenMode = liveListenMode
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
    }

    /// How a missing model is obtained: download from Settings, or (developer mode) import a local directory.
    private var acquisition: ModelAcquisition {
        let imports = store.isDeveloperMode && store.capabilities.allows(.localDirectoryImport)
        _ = downloads?.installRevision
        return ModelAcquisition(
            hasInstalledModels: savedModelFolderName != nil || !modelSwitcherDirectories.readFiles().isEmpty,
            download: onOpenModelLibrary,
            importDirectory: imports ? onChooseModelDirectory : nil,
            openSwitcher: {
                guard !store.isLiveNonEnded else { return }
                showsModelSwitcher = true
            }
        )
    }

    public var body: some View {
        let scope = WorkspaceScope(store)
        let media = WorkspaceMediaAccess(bridge: mediaBridge, store: store, scope: scope)
        let replay = WorkspaceReplayPresentation(
            bridge: replayBridge,
            progress: replayProgress,
            fallbackRecordingID: replayProgress?.recordingID ?? store.lastRecording?.id,
            fallbackSamples: replaySamples
        )

        let showsPresenceStage = store.isLiveNonEnded && !store.isViewingOtherConversationDuringLive
            && displayMode == .conversation && !LivePresenceStage.sessionHasContent(store)
        let isPushToListen = liveListenMode?.wrappedValue == "pushToListen"

        VStack(spacing: 0) {
            if showsPresenceStage, store.timeline.isEmpty {
                LivePresenceStage(store: store, isPushToListen: isPushToListen)
                    .frame(maxWidth: metrics.readingMaxWidth, maxHeight: .infinity)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            } else {
                conversationScroll(media: media, replay: replay,
                                   presenceStage: showsPresenceStage ? isPushToListen : nil).id(scope)
            }

            VStack(alignment: .leading, spacing: 8) {
                WorkspaceStatusBanner(
                    store: store,
                    failure: $failure,
                    savedModelFolderName: savedModelFolderName,
                    acquisition: acquisition,
                    onLoadSavedModel: onLoadSavedModel,
                    onReloadModel: onReloadModel
                )

                ConversationOverlayStrip(
                    store: store,
                    onFailure: { failure = $0 },
                    onOpenModelSwitcher: {
                        guard !store.isLiveNonEnded else { return }
                        showsModelSwitcher = true
                    }
                )

                if store.isViewingOtherConversationDuringLive {
                    ReadOnlyOtherLiveBar(store: store) { failure = $0 }
                } else if store.isLiveNonEnded {
                    LiveControlsBar(
                        store: store,
                        media: media,
                        liveListenMode: liveListenMode,
                        onCaptureHDScreenFrame: onCaptureHDScreenFrame,
                        onChooseHDImageFrame: onChooseHDImageFrame,
                        showsWaveform: !showsPresenceStage,
                        onFailure: { failure = $0 }
                    )
                } else if store.capabilities.allows(.turnBasedText) {
                    TurnComposerView(
                        store: store,
                        media: media,
                        showImage: { openLightbox($0, in: media) },
                        defaultDeepThinking: defaultDeepThinking,
                        showsContextRing: showsContextRing,
                        quotedText: $quotedText,
                        onFailure: { failure = $0 }
                    )
                } else {
                    LiveLaunchBar(
                        store: store,
                        savedModelFolderName: savedModelFolderName,
                        acquisition: acquisition,
                        onLoadSavedModel: onLoadSavedModel,
                        onFailure: { failure = $0 }
                    )
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 14)
            .frame(maxWidth: metrics.readingMaxWidth)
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
        .sheet(isPresented: $showsPermissionPrePrompt) {
            PermissionPrePromptSheet()
        }
        .sheet(item: $lightbox) { selection in
            MediaLightboxView(selection: selection, media: .init(bridge: mediaBridge, store: store, scope: selection.scope))
        }
        .onChange(of: scope) {
            lightbox = nil
            quotedText = nil
            displayMode = .conversation
            scrollTarget = nil
            failure = nil
            replayBridge.stopReplay?()
        }
        .onChange(of: store.isLiveNonEnded) { _, live in
            if live { replayBridge.stopReplay?() }
        }
    }

    /// - Parameter presenceStage: push-to-listen flag when the live presence stage follows earlier content; `nil` hides it.
    private func conversationScroll(media: WorkspaceMediaAccess, replay: WorkspaceReplayPresentation,
                                    presenceStage: Bool?) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                Group {
                    if displayMode == .flow, hasFlowHistory {
                        ConversationFlowTraceView(
                            timeline: store.timeline,
                            recordings: store.recordings,
                            media: media,
                            replay: replay,
                            isLive: store.isLiveNonEnded,
                            isDeveloperMode: store.isDeveloperMode
                        ) { id in
                            displayMode = .conversation
                            scrollTarget = id
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            LiveConversationTimeline(
                                store: store,
                                acquisition: acquisition,
                                onOpenModelSwitcher: {
                                    guard !store.isLiveNonEnded else { return }
                                    showsModelSwitcher = true
                                },
                                onQuoteText: { text in
                                    quotedText = text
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
                            if let isPushToListen = presenceStage {
                                LivePresenceStage(store: store, isPushToListen: isPushToListen)
                                    .padding(.vertical, 40)
                                    .id(Self.presenceStageAnchorID)
                                    .transition(.opacity)
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: metrics.readingMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .task(id: scrollTarget) {
                guard let target = scrollTarget, displayMode == .conversation else { return }
                await Task.yield()
                guard !Task.isCancelled, media.isCurrent else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { reader.scrollTo(target, anchor: .top) }
                scrollTarget = nil
            }
            .task(id: presenceStage != nil) {
                guard presenceStage != nil, displayMode == .conversation else { return }
                await Task.yield()
                guard !Task.isCancelled, media.isCurrent else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    reader.scrollTo(Self.presenceStageAnchorID, anchor: .bottom)
                }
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
}

/// Complete priority status banner (`docs/product/state-and-invariants.md`), showing strictly one top item.
private struct WorkspaceStatusBanner: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    @Binding var failure: String?
    let savedModelFolderName: String?
    let acquisition: ModelAcquisition
    let onLoadSavedModel: (() -> Void)?
    let onReloadModel: (() -> Void)?

    var body: some View {
        if store.isViewingOtherConversationDuringLive {
            bannerRow(
                icon: "waveform",
                tint: theme.jade,
                background: theme.jadeSoft,
                border: theme.jade.opacity(0.35),
                text: LS("另一个对话正在实时通话。切换模型前请先结束原通话。")
            ) {
                Button(L("返回通话")) { try? store.returnToLiveConversation() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button(L("结束原通话并切换")) {
                    Task { await store.endLiveSession() }
                }
                .minicpmDangerPill()
                .controlSize(.small)
            }
        } else if case .quarantined(let reason, let waiting) = store.bundleState {
            // Amber: recoverable faults; cinnabar stays reserved for capture (`L1`).
            bannerRow(
                icon: "exclamationmark.triangle.fill",
                tint: theme.amber,
                background: theme.amberSoft,
                border: theme.amber.opacity(0.4),
                text: waiting
                    ? LS("模型服务正在重启（\(RuntimeCopy.faultReason(reason, technical: store.isDeveloperMode))）…")
                    : LS("模型服务已重启，请重新载入模型。")
            ) {
                if !waiting {
                    Button(L("重新载入"), action: onLoadSavedModel ?? acquisition.openSwitcher)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        } else if let err = failure ?? store.lastRuntimeError {
            bannerRow(
                icon: "exclamationmark.triangle",
                tint: theme.amber,
                background: theme.amberSoft,
                border: theme.amber.opacity(0.4),
                text: err
            ) {
                Button(L("知道了")) {
                    failure = nil
                    store.dismissRuntimeError()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if case .failed(let reason) = store.bundleState, !store.timeline.isEmpty {
            bannerRow(
                icon: "exclamationmark.triangle",
                tint: theme.amber,
                background: theme.amberSoft,
                border: theme.amber.opacity(0.4),
                text: RuntimeCopy.faultReason(reason, technical: store.isDeveloperMode)
            ) {
                Button(L("重新载入"), action: onLoadSavedModel ?? acquisition.openSwitcher)
                    .minicpmProminentPill()
                    .controlSize(.small)
            }
        } else if case .loading(let stage, let progress) = store.bundleState, !store.timeline.isEmpty {
            HStack(spacing: 10) {
                ProgressView(value: progress).frame(width: 96)
                Text("\(RuntimeCopy.loadingStage(stage, technical: store.isDeveloperMode))…")
                    .font(.caption).foregroundStyle(theme.ink2)
                Spacer()
            }
            .padding(10)
            .sidebandCard()
        } else if case .unloading = store.bundleState, !store.timeline.isEmpty {
            bannerRow(icon: "arrow.triangle.2.circlepath", tint: theme.ink2, background: theme.raised, border: theme.line, text: LS("正在释放模型内存…")) {
                EmptyView()
            }
        } else if let remaining = store.idleCountdownSeconds, store.lifecycle == .active {
            bannerRow(
                icon: "clock",
                tint: theme.amber,
                background: theme.amberSoft,
                border: theme.amber.opacity(0.4),
                text: LS("长时间未听到声音，将在 \(remaining) 秒后自动暂停。")
            ) {
                Button(L("继续聊")) { store.keepLiveSessionAlive() }
                    .minicpmProminentPill()
                    .controlSize(.small)
            }
        } else if !store.isModelLoaded, store.capabilities.allows(.turnBasedText), !store.timeline.isEmpty, !store.isLiveNonEnded {
            bannerRow(icon: "cube", tint: theme.ink2, background: theme.raised, border: theme.line, text: LS("当前未载入模型，草稿已保留。")) {
                if let folder = savedModelFolderName, let load = onLoadSavedModel {
                    Button(L("载入上次模型（\(folder)）"), action: load)
                        .minicpmProminentPill()
                        .controlSize(.small)
                } else {
                    acquisition.primaryButton()
                        .minicpmProminentPill()
                        .controlSize(.small)
                }
            }
        } else if store.pendingReloadRequired, !store.isLiveNonEnded {
            bannerRow(icon: "arrow.clockwise", tint: theme.amber, background: theme.amberSoft, border: theme.amber.opacity(0.4), text: LS("参数已改动，将在重新载入模型后生效。")) {
                if let reload = onReloadModel {
                    Button(L("立即重载"), action: reload)
                        .minicpmProminentPill()
                        .controlSize(.small)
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
        .sidebandCard(fill: background, borderColor: border)
    }
}

private struct LiveLaunchBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let savedModelFolderName: String?
    let acquisition: ModelAcquisition
    let onLoadSavedModel: (() -> Void)?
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
                    Label(L("开始实时语音"), systemImage: "waveform")
                }
                .minicpmProminentPill()
                .disabled(!store.canReloadOrStartModel || store.currentPressure == .critical)

                Spacer(minLength: 8)
                if showsHint {
                    Text(L("语音对话中支持文字补充与看图"))
                        .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                }
            } else if let folder = savedModelFolderName, let loadSaved = onLoadSavedModel {
                Button(L("载入模型（\(folder)）"), action: loadSaved)
                    .minicpmProminentPill()
                    .disabled(!store.canReloadOrStartModel)
                if let importDirectory = acquisition.importDirectory {
                    Button(L("更换目录"), action: importDirectory)
                        .buttonStyle(.bordered)
                        .disabled(!store.canReloadOrStartModel)
                }
                Spacer(minLength: 8)
                if showsHint {
                    Text(L("就绪后即可开始实时对话"))
                        .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                }
            } else {
                acquisition.primaryButton()
                    .minicpmProminentPill()
                    .disabled(!store.canReloadOrStartModel)
                Spacer(minLength: 8)
                if showsHint {
                    Text(L("载入模型后即可开始实时对话"))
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
            Button(L("返回实时通话")) {
                do { try store.returnToLiveConversation() }
                catch { onFailure(error.localizedDescription) }
            }
            .minicpmProminentPill()
            Button(L("结束")) {
                Task { await store.endLiveSession() }
            }
            .minicpmDangerPill()
        }
        .controlSize(.small)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
    }
}

#if DEBUG
#Preview("主窗口 · 今日流", traits: .fixedLayout(width: 1180, height: 760)) {
    PreviewStage(.conversation) { PreviewMainWindow(store: $0) }
}

#Preview("主窗口 · 首次启动（未加载模型）", traits: .fixedLayout(width: 1180, height: 760)) {
    PreviewStage(.noModel) { PreviewMainWindow(store: $0) }
}

#Preview("主窗口 · 就绪空态", traits: .fixedLayout(width: 1180, height: 760)) {
    PreviewStage(.ready) { PreviewMainWindow(store: $0) }
}

#Preview("主窗口 · 回复生成中", traits: .fixedLayout(width: 1180, height: 760)) {
    PreviewStage(.generating) { PreviewMainWindow(store: $0) }
}

#Preview("主窗口 · 实时语音", traits: .fixedLayout(width: 1180, height: 760)) {
    PreviewStage(.live) { PreviewMainWindow(store: $0) }
}

#Preview("主窗口 · 宣纸 × 靛蓝 · 深色", traits: .fixedLayout(width: 1180, height: 760)) {
    PreviewStage(.conversation, surface: "xuan", accent: "indigo", appearance: .dark) { PreviewMainWindow(store: $0) }
}
#endif

/// How the workspace offers a missing model: 「下载模型」 opens Settings › 模型与运行; developer mode adds
/// local directory import; installed-but-unloaded models open the model panel instead.
struct ModelAcquisition {
    let hasInstalledModels: Bool
    let download: (() -> Void)?
    let importDirectory: (() -> Void)?
    let openSwitcher: () -> Void

    /// The one primary action: 载入… when files are on this Mac, else 下载模型 (or 选择模型目录… without Settings).
    @ViewBuilder
    func primaryButton() -> some View {
        if hasInstalledModels {
            Button(L("载入…"), action: openSwitcher)
        } else if let download {
            Button(L("下载模型"), action: download)
        } else if let importDirectory {
            Button(L("选择模型目录…"), action: importDirectory)
        } else {
            Button(L("选择模型…"), action: openSwitcher)
        }
    }
}
