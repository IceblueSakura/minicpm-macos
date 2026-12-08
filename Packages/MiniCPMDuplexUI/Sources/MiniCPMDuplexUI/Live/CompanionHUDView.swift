import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// Raycast-style compact Desktop Companion HUD (functional layer: `.ultraThinMaterial`, zero performance numbers).
/// Strict macOS 26+ Liquid Glass rule: never draws an outer hard cinnabar border around the floating material;
/// L1 hardware capture is shown via interior `L1CapturePill` + solid cinnabar End button.
public struct CompanionHUDView: View {
    private struct HUDChip: Identifiable, Equatable {
        let id = UUID()
        let symbolName: String
        let title: String
        let detail: String
        let isScreenSnapshot: Bool
    }

    private enum QuickChatMode: String, CaseIterable {
        case fresh = "新建对话"
        case temporary = "临时对话"
        case append = "追加当前对话"
    }

    @Environment(\.minicpmTheme) private var theme
    private let store: DuplexSessionStore
    @Binding private var isExpanded: Bool
    @State private var quickText = ""
    @State private var lastQuickPrompt = ""
    @State private var isSendingQuickText = false
    @State private var hudNotice: String?
    @State private var quickMode: QuickChatMode = .fresh
    @State private var quickChips: [HUDChip] = []
    @State private var quickReplyPreview: String?
    @State private var showsAnnotateSheet = false
    @State private var showsModelSwitcher = false
    @State private var showsResourcePopover = false

    private let onOpenMainWindow: () -> Void
    private let onCloseHUD: (() -> Void)?
    private let onQuickScreenshot: (() -> Void)?
    private let onIntrinsicSizeChanged: (() -> Void)?
    private let onOpenLocalRedaction: (() -> Void)?
    private let onExpandDraftToMain: ((String, Bool) -> Void)?
    private let onAppendDraftToCurrent: ((String) -> Void)?
    private let onEndLiveAndNewQuickChat: (() -> Void)?
    private let onChooseModelDirectory: (() -> Void)?
    private let onOpenModelLibrary: (() -> Void)?
    private let onOpenPerformanceMonitor: (() -> Void)?
    private let idleAutoUnloadMinutes: Int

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
        onEndLiveAndNewQuickChat: (() -> Void)? = nil,
        onChooseModelDirectory: (() -> Void)? = nil,
        onOpenModelLibrary: (() -> Void)? = nil,
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        idleAutoUnloadMinutes: Int = 30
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
        self.onEndLiveAndNewQuickChat = onEndLiveAndNewQuickChat
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onOpenModelLibrary = onOpenModelLibrary
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.idleAutoUnloadMinutes = idleAutoUnloadMinutes
    }

    private var activeLiveChannels: [String] {
        guard store.isLiveNonEnded, store.lifecycle == .active else { return [] }
        var channels: [String] = []
        if store.hardwareCapture.micCapturing { channels.append("麦") }
        if store.hardwareCapture.cameraSending { channels.append("镜头") }
        if store.hardwareCapture.screenSending || store.l1VisionStatus?.isModelSeeingFrames == true { channels.append("看屏") }
        return channels
    }

    private var latestSubtitle: String {
        for entry in store.transcript.reversed() {
            if case .model(let text, _) = entry.kind { return text }
        }
        if !store.isModelLoaded && !store.isLiveNonEnded {
            return "可先写问题或附当前画面，载入模型后即可回答。"
        }
        return "随时可以开口，或展开进主对话窗继续。"
    }

    private var loadSummary: InstrumentText.LoadSummary {
        InstrumentText.loadSummary(in: store)
    }

    private func resourceTint(for severity: LoadHairlineBar.Severity, isLoaded: Bool) -> Color {
        guard isLoaded else { return theme.ink3 }
        switch severity {
        case .nominal: return theme.ink2
        case .elevated: return theme.amber
        case .critical: return theme.cinnabar
        }
    }

    public var body: some View {
        Group {
            if isExpanded { expandedPanel } else { collapsedCapsule }
        }
        .onChange(of: store.lifecycle) { _, _ in
            hudNotice = nil
            onIntrinsicSizeChanged?()
        }
        .onChange(of: latestSubtitle) { _, _ in onIntrinsicSizeChanged?() }
        .onChange(of: quickReplyPreview) { _, _ in onIntrinsicSizeChanged?() }
        .onChange(of: quickChips) { _, _ in onIntrinsicSizeChanged?() }
        .onChange(of: hudNotice) { _, _ in onIntrinsicSizeChanged?() }
        .sheet(isPresented: $showsAnnotateSheet) {
            AnnotateSheetView(title: "圈注当前画面") { count in
                if count > 0 {
                    hudNotice = "已标出 \(count) 处重点，仅用于这次提问。"
                }
            }
        }
        .sheet(isPresented: $showsModelSwitcher) {
            ModelSwitcherSheet(
                store: store,
                onChooseModelDirectory: { onChooseModelDirectory?() },
                onOpenModelLibrary: onOpenModelLibrary
            )
        }
    }

    private var collapsedCapsule: some View {
        let load = loadSummary
        return HStack(spacing: 10) {
            LiveTurnBadge(store: store, showsCaptureDot: activeLiveChannels.isEmpty)
            if !activeLiveChannels.isEmpty {
                L1CapturePill(channels: activeLiveChannels)
            }
            LiveWaveformStrip(store: store, style: .compact)
                .frame(width: 78)
            if load.isLoaded, load.severity != .nominal {
                Circle()
                    .fill(load.severity == .critical ? theme.cinnabar : theme.amber)
                    .frame(width: 6, height: 6)
                    .help(load.tooltip)
            }
            Button { isExpanded = true } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("展开桌面伴侣")
            Button(action: onOpenMainWindow) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("打开主对话窗")
        }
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

    private var expandedPanel: some View {
        let load = loadSummary
        return VStack(alignment: .leading, spacing: 9) {
            if store.isLiveNonEnded {
                liveBoundHeader
                LiveWaveformStrip(store: store, style: .regular)
                if store.lifecycle == .paused {
                    LivePauseBanner(store: store, compact: true) { hudNotice = $0 }
                }
                subtitleSlot
                liveControlsRow
                liveQuickInputRow
            } else {
                quickChatHeader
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
            LoadHairlineBar(
                fraction: load.fraction,
                severity: load.severity,
                tooltip: load.tooltip,
                height: 2,
                isLoaded: load.isLoaded
            )
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 7)
        .frame(width: 412)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 20, style: .continuous))
        .overlay {
            if !store.isLiveNonEnded && quickMode == .temporary {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(theme.amber.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                    .allowsHitTesting(false)
            } else {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
    }

    private var liveBoundHeader: some View {
        HStack(spacing: 8) {
            LiveTurnBadge(store: store, showsCaptureDot: activeLiveChannels.isEmpty)
            if !activeLiveChannels.isEmpty {
                L1CapturePill(channels: activeLiveChannels)
            }
            Spacer(minLength: 4)
            Button("结束并新建") {
                if let onEndLiveAndNewQuickChat {
                    onEndLiveAndNewQuickChat()
                } else {
                    Task { await store.endLiveSession() }
                }
            }
            .minicpmSecondaryPill()
            .help("先结束当前实时通话并新建对话")

            Button(action: onOpenMainWindow) {
                Label("主窗", systemImage: "macwindow")
            }
            .minicpmSecondaryPill()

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
            Button {
                showsModelSwitcher = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.isModelLoaded ? theme.jade : theme.ink3)
                        .frame(width: 6, height: 6)
                    Text(store.selectedModel.shortName)
                        .lineLimit(1)
                    Text("⌘K")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .minicpmSecondaryPill(highlighted: false)
            .keyboardShortcut("k", modifiers: .command)
            .help("快速切换模型 (⌘K)")

            Menu {
                ForEach(QuickChatMode.allCases, id: \.self) { mode in
                    Button {
                        quickMode = mode
                    } label: {
                        HStack {
                            Text(mode.rawValue)
                            if quickMode == mode { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    if quickMode == .temporary {
                        Image(systemName: "eye.slash.fill").foregroundStyle(theme.amber)
                    }
                    Text(quickMode.rawValue)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(quickMode == .temporary ? theme.amber : theme.ink2)
                }
            }
            .menuStyle(.borderlessButton)
            .tint(quickMode == .temporary ? theme.amber : theme.ink2)
            .fixedSize()
            .help("选择提问方式")

            Spacer(minLength: 4)

            Button {
                let draft = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
                if quickMode == .append, let onAppendDraftToCurrent, !draft.isEmpty {
                    onAppendDraftToCurrent(draft)
                    quickText = ""
                } else if let onExpandDraftToMain {
                    onExpandDraftToMain(draft, quickMode == .temporary)
                    quickText = ""
                } else {
                    onOpenMainWindow()
                }
            } label: {
                Label("展开主窗", systemImage: "macwindow")
            }
            .minicpmSecondaryPill()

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

    private var quickChipStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(quickChips) { chip in
                    HStack(spacing: 5) {
                        Button {
                            if chip.isScreenSnapshot { showsAnnotateSheet = true }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: chip.symbolName).foregroundStyle(theme.jade)
                                Text(chip.title).lineLimit(1)
                            }
                            .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .help(chip.detail)

                        Button {
                            quickChips.removeAll { $0.id == chip.id }
                            if quickChips.isEmpty { hudNotice = nil }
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
                Text("Sideband · \(store.selectedModel.shortName)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.jade)
                Spacer()
                Button("展开进主窗") {
                    let typed = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let payload = typed.isEmpty ? lastQuickPrompt : typed
                    onExpandDraftToMain?(payload, quickMode == .temporary)
                    quickText = ""
                    lastQuickPrompt = ""
                    quickReplyPreview = nil
                }
                .minicpmTextAction(theme.jade)
                .font(.caption2)
            }
            Text(reply)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: SidebandGeometry.innerRadius(outer: 20, padding: 12), style: .continuous))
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

    private var liveControlsRow: some View {
        HStack(spacing: 6) {
            Button { runHUDAction { try await store.interruptResponse() } } label: {
                Label("停下", systemImage: "hand.raised.fill")
            }
            .minicpmSecondaryPill()
            .disabled(store.lifecycle != .active)

            Button { runHUDAction { try await store.setForceListen(!store.forceListen) } } label: {
                Label("先听我说", systemImage: "ear.fill")
            }
            .minicpmSecondaryPill(highlighted: store.forceListen)
            .disabled(store.lifecycle != .active)

            Button { store.setMicMuted(store.micOn) } label: {
                Label(store.micOn ? "静音麦" : "取消静音", systemImage: store.micOn ? "mic.fill" : "mic.slash.fill")
            }
            .minicpmSecondaryPill()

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

    private var freshQuickChatInputRow: some View {
        HStack(spacing: 6) {
            TextField(quickMode == .temporary ? "临时提问，关闭后不留记录…" : "问点什么，或开口说话…", text: $quickText)
                .textFieldStyle(.plain)
                .font(.callout)
                .onSubmit(submitFreshQuickQuestion)
            if canSubmitFreshQuickText {
                Button(action: submitFreshQuickQuestion) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(theme.jadeFill)
                }
                .buttonStyle(.plain)
                .help("发送")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.primary.opacity(0.06), in: .capsule)
        .disabled(isSendingQuickText)
    }

    /// Raycast-style clean footer: strictly 2 tool triggers (Attach Context + More Tools menu) + Live primary pill.
    private var freshQuickChatToolsRow: some View {
        HStack(spacing: 8) {
            Button {
                if !quickChips.contains(where: { $0.isScreenSnapshot }) {
                    quickChips.append(HUDChip(
                        symbolName: "rectangle.dashed.badge.record",
                        title: "当前窗口画面",
                        detail: "仅作预览，点击可圈注局部，发送后才会交给模型",
                        isScreenSnapshot: true
                    ))
                    quickChips.append(HUDChip(
                        symbolName: "doc.on.clipboard",
                        title: "剪贴板文本",
                        detail: "已自动跳过密码管理器敏感剪贴板，点 × 可移除",
                        isScreenSnapshot: false
                    ))
                    hudNotice = "已附上当前预览，点 × 可移除，发送前不会提交。"
                } else {
                    quickChips.removeAll()
                    hudNotice = nil
                }
            } label: {
                Label(quickChips.isEmpty ? "附现场" : "已附 \(quickChips.count) 项", systemImage: "macwindow.badge.plus")
            }
            .minicpmSecondaryPill(highlighted: !quickChips.isEmpty)

            Menu {
                Button("框选圈注当前画面…", systemImage: "pencil.tip.crop.circle") {
                    showsAnnotateSheet = true
                }
                Button("局部识字", systemImage: "doc.text.viewfinder") {
                    hudNotice = "局部识字暂未开放。"
                }
                if let onOpenLocalRedaction {
                    Divider()
                    Button("隐私脱敏…", systemImage: "checkmark.shield", action: onOpenLocalRedaction)
                }
            } label: {
                Label("工具", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(theme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 22)
            .background(Color.primary.opacity(0.07), in: .capsule)
            .fixedSize()
            .help("圈注、OCR 取字或独立隐私脱敏")

            Spacer(minLength: 4)

            hudResourceTrigger

            Button {
                runHUDAction { try await store.startLiveSession() }
            } label: {
                Label("实时", systemImage: "waveform")
            }
            .minicpmProminentPill()
            .disabled(!store.capabilities.allows(.liveVoice) || !store.isModelLoaded)
            .help(store.isModelLoaded ? "开始实时语音通话" : "请先载入支持实时语音的模型")
        }
    }

    private var hudResourceTrigger: some View {
        let load = loadSummary
        return Button {
            showsResourcePopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "memorychip")
                    .font(.caption2)
                Text(load.shortFootprint)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(resourceTint(for: load.severity, isLoaded: load.isLoaded))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .minicpmHoverHighlight(cornerRadius: 6)
        }
        .buttonStyle(.plain)
        .help("\(load.tooltip)（点击可释放内存或查看诊断）")
        .accessibilityLabel(load.tooltip)
        .popover(isPresented: $showsResourcePopover, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(store.selectedModel.displayName)
                    .font(.callout.weight(.semibold))
                Text(load.tooltip)
                    .font(.caption2)
                    .foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                if store.isModelLoaded, idleAutoUnloadMinutes > 0 {
                    Text("闲置 \(idleAutoUnloadMinutes) 分钟自动释放内存")
                        .font(.caption2)
                        .foregroundStyle(theme.ink3)
                }
                SidebandHairline()
                HStack(spacing: 6) {
                    if store.canModifyLoadedModel {
                        Button("释放内存") {
                            showsResourcePopover = false
                            Task { try? await store.unloadModel() }
                        }
                        .minicpmSecondaryPill()
                    }
                    if let onOpenModelLibrary {
                        Button("模型库") {
                            showsResourcePopover = false
                            onOpenModelLibrary()
                        }
                        .minicpmSecondaryPill()
                    }
                    if let onOpenPerformanceMonitor {
                        Button("诊断") {
                            showsResourcePopover = false
                            onOpenPerformanceMonitor()
                        }
                        .minicpmSecondaryPill()
                    }
                }
                .controlSize(.small)
            }
            .padding(12)
            .frame(width: 244)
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
                            .frame(width: 26, height: 26)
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
                                    .foregroundStyle(theme.jadeFill)
                            }
                            .buttonStyle(.plain)
                            .help("发送文字补充")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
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
        if quickMode == .append, let onAppendDraftToCurrent {
            onAppendDraftToCurrent(trimmed)
            quickText = ""
            hudNotice = "已追加到主窗当前对话。"
            return
        }
        let chipSummary = quickChips.isEmpty ? "" : "（已附 \(quickChips.count) 项预览）"
        if !store.isModelLoaded {
            quickReplyPreview = "尚未载入模型，问题已保留：\(trimmed)\(chipSummary)。按 ⌘K 载入模型即可回答。"
        } else if store.runtime is SimulationRuntime {
            quickReplyPreview = "演示回答（\(store.selectedModel.shortName)）：已收到「\(trimmed)」\(chipSummary)。"
        } else {
            quickReplyPreview = "请点「展开主窗」继续这次提问。"
        }
        quickText = ""
        lastQuickPrompt = trimmed
        quickChips = []
        hudNotice = nil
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
            do { try await action() }
            catch is CancellationError {}
            catch { hudNotice = error.localizedDescription }
        }
    }
}
