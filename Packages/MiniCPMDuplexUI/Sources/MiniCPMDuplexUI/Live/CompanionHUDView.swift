import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// Desktop Companion HUD (functional layer: `.ultraThinMaterial`, zero performance numbers, strict L1 cinnabar border).
/// Supports two explicit modes:
/// 1) Fresh quick-chat when no live session is non-ended (prevents polluting main window context);
/// 2) Live-bound companion controls whenever any conversation has an active/paused live session (`L1` / `L4`).
public struct CompanionHUDView: View {
    private struct HUDChip: Identifiable, Equatable {
        let id = UUID()
        let symbolName: String
        let title: String
        let isScreenSnapshot: Bool
    }

    @Environment(\.minicpmTheme) private var theme
    private let store: DuplexSessionStore
    @Binding private var isExpanded: Bool
    @State private var quickText = ""
    @State private var lastQuickPrompt = ""
    @State private var isSendingQuickText = false
    @State private var hudNotice: String?

    // Fresh quick-chat state (no automatic capture until explicitly attached).
    @State private var isTemporaryQuickChat = false
    @State private var appendToCurrentConversation = false
    @State private var quickChips: [HUDChip] = []
    @State private var quickReplyPreview: String?
    @State private var showsAnnotateSheet = false

    private let onOpenMainWindow: () -> Void
    private let onCloseHUD: (() -> Void)?
    private let onQuickScreenshot: (() -> Void)?
    private let onIntrinsicSizeChanged: (() -> Void)?
    private let onOpenLocalRedaction: (() -> Void)?
    private let onExpandDraftToMain: ((String, Bool) -> Void)?
    private let onAppendDraftToCurrent: ((String) -> Void)?
    private let rollingReplayEnabled: Bool
    private let rollingReplayWindowSec: Int
    private let onTriggerRollingReplay: (() -> Void)?
    private let onEndLiveAndNewQuickChat: (() -> Void)?
    private let iCloudSyncEnabled: Bool

    public init(
        store: DuplexSessionStore,
        isExpanded: Binding<Bool>,
        onOpenMainWindow: @escaping () -> Void,
        onCloseHUD: (() -> Void)? = nil,
        onQuickScreenshot: (() -> Void)? = nil,
        onIntrinsicSizeChanged: (() -> Void)? = nil,
        onOpenLocalRedaction: (() -> Void)? = nil,
        onExpandDraftToMain: ((String, Bool) -> Void)? = nil,
        onAppendDraftToCurrent: ((String) -> Void)? = nil,
        rollingReplayEnabled: Bool = false,
        rollingReplayWindowSec: Int = 30,
        onTriggerRollingReplay: (() -> Void)? = nil,
        onEndLiveAndNewQuickChat: (() -> Void)? = nil,
        iCloudSyncEnabled: Bool = false
    ) {
        self.store = store
        self._isExpanded = isExpanded
        self.onOpenMainWindow = onOpenMainWindow
        self.onCloseHUD = onCloseHUD
        self.onQuickScreenshot = onQuickScreenshot
        self.onIntrinsicSizeChanged = onIntrinsicSizeChanged
        self.onOpenLocalRedaction = onOpenLocalRedaction
        self.onExpandDraftToMain = onExpandDraftToMain
        self.onAppendDraftToCurrent = onAppendDraftToCurrent
        self.rollingReplayEnabled = rollingReplayEnabled
        self.rollingReplayWindowSec = rollingReplayWindowSec
        self.onTriggerRollingReplay = onTriggerRollingReplay
        self.onEndLiveAndNewQuickChat = onEndLiveAndNewQuickChat
        self.iCloudSyncEnabled = iCloudSyncEnabled
    }

    private var hasCinnabarSignal: Bool {
        store.isActivelyCapturing || (rollingReplayEnabled && !store.isLiveNonEnded)
    }

    private var latestSubtitle: String {
        for entry in store.transcript.reversed() {
            if case .model(let text, _) = entry.kind { return text }
        }
        if !store.isModelLoaded && !store.isLiveNonEnded {
            return "可先写问题或附现场预览，需要回答时请先在主窗或 ⌘K 载入本机模型。"
        }
        return "随时可以开口，或展开进主对话窗继续。"
    }

    private var channelStatusLine: String {
        let placePrefix: String = if store.offlineMode {
            "离线模式 · 本机可用"
        } else if iCloudSyncEnabled {
            "本机处理 · 同步到 iCloud"
        } else {
            "本机处理 · 不离开设备"
        }
        if !store.isLiveNonEnded {
            if rollingReplayEnabled {
                return "\(placePrefix) · 回录待命中（最近 \(rollingReplayWindowSec)s）"
            }
            return "\(placePrefix) · 干净新速问（零自动抓取）"
        }
        var channels: [String] = []
        if store.hardwareCapture.micCapturing && store.lifecycle == .active { channels.append("听声音") }
        if store.l1VisionStatus?.isModelSeeingFrames == true { channels.append("看画面") }
        if channels.isEmpty {
            if store.lifecycle == .paused { return "已暂停 · 没有在听" }
            return "\(placePrefix) · 实时待命中"
        }
        return "\(placePrefix) · \(channels.joined(separator: " · "))"
    }

    public var body: some View {
        Group {
            if isExpanded { expandedPanel } else { collapsedCapsule }
        }
        .animation(.snappy(duration: 0.2), value: isExpanded)
        .animation(.easeInOut(duration: 0.16), value: hasCinnabarSignal)
        .onChange(of: store.lifecycle) { _, _ in
            hudNotice = nil
            onIntrinsicSizeChanged?()
        }
        .onChange(of: latestSubtitle) { _, _ in onIntrinsicSizeChanged?() }
        .onChange(of: quickReplyPreview) { _, _ in onIntrinsicSizeChanged?() }
        .onChange(of: quickChips) { _, _ in onIntrinsicSizeChanged?() }
        .onChange(of: hudNotice) { _, _ in onIntrinsicSizeChanged?() }
        .sheet(isPresented: $showsAnnotateSheet) {
            AnnotateSheetView(title: "伴侣浮条 · 圈注当前现场") { count in
                if count > 0 {
                    hudNotice = "已在内存现场芯片标出 \(count) 处重点（仅本轮有效）。"
                }
            }
        }
    }

    private var collapsedCapsule: some View {
        HStack(spacing: 10) {
            if !store.isLiveNonEnded && rollingReplayEnabled {
                Circle().fill(theme.cinnabar).frame(width: 7, height: 7)
                Text("回录待命 \(rollingReplayWindowSec)s")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
            } else {
                LiveTurnBadge(store: store)
                LiveWaveformStrip(store: store, style: .compact)
                    .frame(width: 82)
            }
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
            if store.isLiveNonEnded {
                liveBoundHeader
                channelStatusHeader.padding(.bottom, -2)
                LiveWaveformStrip(store: store, style: .regular)
                if store.lifecycle == .paused {
                    LivePauseBanner(store: store, compact: true) { hudNotice = $0 }
                }
                subtitleSlot
                liveControlsRow
                liveQuickInputRow
            } else {
                quickChatHeader
                channelStatusHeader.padding(.bottom, -2)
                if rollingReplayEnabled {
                    rollingReplayStandbyBar
                }
                if !quickChips.isEmpty {
                    quickChipStrip
                }
                if let reply = quickReplyPreview {
                    quickReplyCard(reply)
                }
                freshQuickChatInputRow
                freshQuickChatToolsRow
            }
            hudNoticeRow
        }
        .padding(14)
        .frame(width: 404)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(borderColor, style: borderStrokeStyle)
                .allowsHitTesting(false)
        }
    }

    private var liveBoundHeader: some View {
        HStack(spacing: 8) {
            LiveTurnBadge(store: store)
            Spacer(minLength: 8)
            Button("结束并新速问") {
                if let onEndLiveAndNewQuickChat {
                    onEndLiveAndNewQuickChat()
                } else {
                    Task { await store.endLiveSession() }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("先结束当前实时通话并新建干净速问")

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
    }

    private var quickChatHeader: some View {
        HStack(spacing: 6) {
            Text(appendToCurrentConversation ? "追加当前对话" : "干净新速问")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.ink)

            Button {
                isTemporaryQuickChat.toggle()
            } label: {
                Label(isTemporaryQuickChat ? "临时速问" : "转临时", systemImage: isTemporaryQuickChat ? "eye.slash.fill" : "eye.slash")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .tint(isTemporaryQuickChat ? theme.amber : nil)
            .help("临时对话零落盘、隔离个人偏好")

            Button {
                appendToCurrentConversation.toggle()
                if appendToCurrentConversation { isTemporaryQuickChat = false }
            } label: {
                Image(systemName: appendToCurrentConversation ? "arrow.turn.down.right" : "plus.bubble")
                    .font(.caption2)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .help(appendToCurrentConversation ? "当前将追加到主窗活跃对话（点此恢复干净新速问）" : "默认起干净新速问，点此可改为追加到主窗当前对话")

            Spacer(minLength: 4)

            Button {
                let draft = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
                if appendToCurrentConversation, let onAppendDraftToCurrent, !draft.isEmpty {
                    onAppendDraftToCurrent(draft)
                    quickText = ""
                } else if let onExpandDraftToMain {
                    onExpandDraftToMain(draft, isTemporaryQuickChat)
                    quickText = ""
                } else {
                    onOpenMainWindow()
                }
            } label: {
                Label("展开进主窗", systemImage: "macwindow").font(.caption2.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button { isExpanded = false } label: {
                Image(systemName: "chevron.up").font(.caption.weight(.semibold)).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("收起为胶囊")

            if let closeHUD = onCloseHUD {
                Button(action: closeHUD) {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("隐藏桌面伴侣")
            }
        }
    }

    private var channelStatusHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: store.offlineMode ? "wifi.slash" : "shield")
                .foregroundStyle(theme.jade)
            Text(channelStatusLine)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .font(.caption2)
    }

    private var rollingReplayStandbyBar: some View {
        HStack(spacing: 8) {
            Circle().fill(theme.cinnabar).frame(width: 6, height: 6)
            Text("音频回录待命中 · 最近 \(rollingReplayWindowSec) 秒（纯内存）")
                .font(.caption2)
                .foregroundStyle(theme.ink)
                .lineLimit(1)
            Spacer()
            Button("截取刚才那段") {
                quickChips.append(HUDChip(symbolName: "waveform.badge.magnifyingglass",
                                          title: "音频片段（\(rollingReplayWindowSec)s）",
                                          isScreenSnapshot: false))
                onTriggerRollingReplay?()
                hudNotice = "已截取内存音频片段预览芯片（真实 Process Taps 录制待实测接入）。"
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.cinnabarSoft.opacity(0.6), in: .rect(cornerRadius: 8))
    }

    private var quickChipStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(quickChips) { chip in
                    HStack(spacing: 4) {
                        Button {
                            if chip.isScreenSnapshot { showsAnnotateSheet = true }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: chip.symbolName)
                                Text(chip.title).lineLimit(1)
                            }
                            .font(.caption2)
                        }
                        .buttonStyle(.plain)

                        Button {
                            quickChips.removeAll { $0.id == chip.id }
                        } label: {
                            Image(systemName: "xmark").font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("移除 \(chip.title)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.primary.opacity(0.07), in: .capsule)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func quickReplyCard(_ reply: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Sideband · 速问")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.jade)
                Spacer()
                Button("展开进主窗") {
                    let typed = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let payload = typed.isEmpty ? lastQuickPrompt : typed
                    onExpandDraftToMain?(payload, isTemporaryQuickChat)
                    quickText = ""
                    lastQuickPrompt = ""
                    quickReplyPreview = nil
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundStyle(theme.jade)
            }
            Text(reply)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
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
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
    }

    private var liveControlsRow: some View {
        HStack(spacing: 6) {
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
        }
    }

    private var freshQuickChatInputRow: some View {
        HStack(spacing: 6) {
            TextField("直接问这台设备上的模型…", text: $quickText)
                .textFieldStyle(.plain)
                .font(.callout)
                .onSubmit(submitFreshQuickQuestion)
            if canSubmitFreshQuickText {
                Button(action: submitFreshQuickQuestion) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(theme.jade)
                }
                .buttonStyle(.plain)
                .help("发送速问")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.primary.opacity(0.06), in: .capsule)
        .disabled(isSendingQuickText)
    }

    private var freshQuickChatToolsRow: some View {
        HStack(spacing: 6) {
            hudPill("附现场", systemName: "macwindow.badge.plus", highlighted: !quickChips.isEmpty) {
                if !quickChips.contains(where: { $0.isScreenSnapshot }) {
                    quickChips.append(HUDChip(symbolName: "rectangle.dashed.badge.record", title: "屏幕预览（点此圈注）", isScreenSnapshot: true))
                    quickChips.append(HUDChip(symbolName: "doc.on.clipboard", title: "剪贴板文本", isScreenSnapshot: false))
                    hudNotice = "已附内存预览芯片，点 × 可剔除，发送前不会送模或写盘。"
                } else {
                    quickChips.removeAll()
                }
            }

            hudPill("圈注", systemName: "pencil.tip.crop.circle", highlighted: false) {
                showsAnnotateSheet = true
            }

            if let onOpenLocalRedaction {
                hudPill("脱敏", systemName: "checkmark.shield", highlighted: false) {
                    onOpenLocalRedaction()
                }
            }

            hudPill("OCR", systemName: "doc.text.viewfinder", highlighted: false) {
                hudNotice = "OCR 提取 Markdown 已触发（悬空占位：需连接 MiniCPM-OCR / Vision 管线）。"
            }

            Spacer(minLength: 2)

            Button {
                runHUDAction { try await store.startLiveSession() }
            } label: {
                Label("实时", systemImage: "waveform").font(.caption.weight(.semibold))
            }
            .minicpmProminentPill()
            .disabled(!store.capabilities.allows(.liveVoice) || !store.isModelLoaded)
            .help(store.isModelLoaded ? "开始全双工实时通话" : "请先载入支持实时语音的模型")
        }
    }

    @ViewBuilder
    private var liveQuickInputRow: some View {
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

    private var canSubmitQuickText: Bool {
        store.lifecycle == .active && !isSendingQuickText &&
            !quickText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSubmitFreshQuickText: Bool {
        !isSendingQuickText && !quickText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitFreshQuickQuestion() {
        let trimmed = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if appendToCurrentConversation, let onAppendDraftToCurrent {
            onAppendDraftToCurrent(trimmed)
            quickText = ""
            hudNotice = "已追加到主窗当前对话。"
            return
        }
        let chipSummary = quickChips.isEmpty ? "" : "（已附 \(quickChips.count) 项本地预览芯片）"
        if !store.isModelLoaded {
            quickReplyPreview = "当前未载入本地推理权重；问题已暂存：\(trimmed)\(chipSummary)。载入后或点右上角「展开进主窗」即可立即作答。"
        } else if store.runtime is SimulationRuntime {
            quickReplyPreview = "模拟速答（\(store.selectedModel.shortName)）：已收到「\(trimmed)」\(chipSummary)。所有处理仅留在这台设备上。"
        } else {
            quickReplyPreview = "当前版本 HUD 单工直连链路正在接入，可点击「展开进主窗」由 \(store.selectedModel.displayName) 在主窗继续为您处理。"
        }
        quickText = ""
        lastQuickPrompt = trimmed
        quickChips = []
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
        if hasCinnabarSignal { return theme.cinnabar.opacity(0.7) }
        if store.lifecycle == .paused || (!store.isLiveNonEnded && isTemporaryQuickChat) {
            return theme.amber.opacity(0.75)
        }
        return Color.primary.opacity(0.12)
    }

    private var borderWidth: CGFloat {
        (hasCinnabarSignal || store.lifecycle == .paused || (!store.isLiveNonEnded && isTemporaryQuickChat)) ? 1.25 : 0.75
    }

    private var borderStrokeStyle: StrokeStyle {
        if !store.isLiveNonEnded && isTemporaryQuickChat {
            return StrokeStyle(lineWidth: borderWidth, dash: [6, 4])
        }
        return StrokeStyle(lineWidth: borderWidth)
    }

    private func hudPill(_ title: String, systemName: String, highlighted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemName)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(highlighted ? theme.jadeSoft : Color.primary.opacity(0.08), in: .capsule)
                .foregroundStyle(highlighted ? theme.jade : Color.primary)
        }
        .buttonStyle(.plain)
    }
}
