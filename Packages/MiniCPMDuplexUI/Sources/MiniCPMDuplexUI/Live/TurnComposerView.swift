import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI
import UniformTypeIdentifiers

struct TurnComposerView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Bindable var store: DuplexSessionStore
    let media: WorkspaceMediaAccess
    let showImage: (MediaAssetRef) -> Void
    let onOpenAnnotate: ((TurnAttachment) -> Void)?
    let onOpenVideoPreview: ((String) -> Void)?
    let isDeepThinking: Binding<Bool>?
    let showsContextRing: Bool
    let quotedText: Binding<String?>?
    let onFailure: (String?) -> Void

    @State private var showsAttachmentPicker = false
    @State private var showsVideoPicker = false
    @State private var attachmentTask: Task<Void, Never>?
    @State private var localDeepThinking = false
    @State private var draftVideoNames: [String] = []
    @State private var hasContextChips = false
    @State private var isHoldingVoice = false

    init(
        store: DuplexSessionStore,
        media: WorkspaceMediaAccess,
        showImage: @escaping (MediaAssetRef) -> Void,
        onOpenAnnotate: ((TurnAttachment) -> Void)? = nil,
        onOpenVideoPreview: ((String) -> Void)? = nil,
        isDeepThinking: Binding<Bool>? = nil,
        showsContextRing: Bool = false,
        quotedText: Binding<String?>? = nil,
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.showImage = showImage
        self.onOpenAnnotate = onOpenAnnotate
        self.onOpenVideoPreview = onOpenVideoPreview
        self.isDeepThinking = isDeepThinking
        self.showsContextRing = showsContextRing
        self.quotedText = quotedText
        self.onFailure = onFailure
    }

    private var deepThinkingBinding: Binding<Bool> {
        isDeepThinking ?? $localDeepThinking
    }

    private var editorHeight: CGFloat {
        let lines = max(1, min(5, store.draftText.split(separator: "\n", omittingEmptySubsequences: false).count))
        return CGFloat(lines) * 19 + 8
    }

    private var contextUsage: (fraction: Double, compactLabel: String, tooltip: String) {
        let used: Int
        let capacity: Int
        let isEstimated: Bool
        if let kv = store.latestKv, kv.capacity > 0 {
            used = kv.used
            capacity = kv.capacity
            isEstimated = false
        } else {
            capacity = max(1, store.params.nCtx)
            let estimated = max(store.lastSummary?.kvPeakUsed ?? 0, store.timeline.count * 120 + store.draftText.count / 2)
            used = min(capacity, estimated)
            isEstimated = true
        }
        let fraction = min(1, max(0, Double(used) / Double(capacity)))
        let pct = Int((fraction * 100).rounded())
        let ratio = "\(InstrumentText.compactTokens(used))/\(InstrumentText.compactTokens(capacity))(\(pct)%)"
        let tooltip = isEstimated ? "上下文约 \(ratio)" : "上下文 \(ratio)"
        return (fraction, ratio, tooltip)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let quote = quotedText?.wrappedValue, !quote.isEmpty {
                HStack(spacing: 8) {
                    Rectangle().fill(theme.jade).frame(width: 2)
                    Text("引用追问：\(quote)")
                        .font(.caption)
                        .foregroundStyle(theme.ink2)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button { quotedText?.wrappedValue = nil } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.ink3)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(theme.sunken, in: .rect(cornerRadius: 8, style: .continuous))
            }

            if !store.draftAttachments.isEmpty || !draftVideoNames.isEmpty || hasContextChips {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        if hasContextChips {
                            contextChip(icon: "doc.on.clipboard", title: "当前现场快照（仅内存）") {
                                hasContextChips = false
                            }
                        }
                        ForEach(draftVideoNames, id: \.self) { name in
                            HStack(spacing: 6) {
                                Button {
                                    onOpenVideoPreview?(name)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "film").foregroundStyle(theme.jade)
                                        Text(name).font(.caption).foregroundStyle(theme.ink).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help("点击打开视频时间戳精看演示")
                                Button {
                                    draftVideoNames.removeAll { $0 == name }
                                } label: {
                                    Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 18, height: 18)
                                }
                                .buttonStyle(.plain).foregroundStyle(theme.ink2)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(theme.sunken, in: .rect(cornerRadius: 8, style: .continuous))
                        }
                        ForEach(store.draftAttachments) { attachment in draftCard(attachment) }
                    }
                }
                .scrollIndicators(.hidden)
            }

            MultilineComposerEditor(
                text: $store.draftText,
                placeholder: store.isTemporary
                    ? "临时对话，不保存记录和偏好… 回车发送，Shift+回车换行"
                    : "输入问题，或拖入图片 / PDF / 视频… 回车发送，Shift+回车换行",
                isEnabled: !store.isGeneratingTurn,
                onSubmit: send,
                onPasteImage: { bytes in
                    _ = attach([.image(bytes, filename: "粘贴图片")])
                }
            )
            .frame(height: editorHeight)

            HStack(spacing: 8) {
                Menu {
                    Button("图片或 PDF", systemImage: "photo.on.rectangle") { showsAttachmentPicker = true }
                    Button("视频", systemImage: "film") { showsVideoPicker = true }
                    Button(hasContextChips ? "移除当前窗口预览" : "附当前窗口预览", systemImage: "macwindow.badge.plus") {
                        hasContextChips.toggle()
                    }
                    if store.runtime is SimulationRuntime {
                        Divider()
                        Button("添加示例图片") {
                            onFailure(nil)
                            store.attachDraftItemOrPrompt(.init(filename: "示例图片.png", kind: .image, byteCount: 0))
                        }
                        Button("添加示例录屏时间戳") {
                            if !draftVideoNames.contains("报错录屏-00_48.mp4") {
                                draftVideoNames.append("报错录屏-00_48.mp4")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.callout.weight(.medium))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(theme.ink)
                .frame(width: 26, height: 26)
                .background(Color.primary.opacity(0.06), in: .circle)
                .overlay {
                    Circle()
                        .strokeBorder(theme.line.opacity(0.8), lineWidth: 1 / max(displayScale, 1))
                        .allowsHitTesting(false)
                }
                .fixedSize()
                .disabled(attachmentTask != nil || store.isGeneratingTurn)
                .help("添加图片、PDF、视频或当前窗口预览")
                .accessibilityLabel("添加附件")

                Button("深度思考") {
                    deepThinkingBinding.wrappedValue.toggle()
                }
                .minicpmSecondaryPill(highlighted: deepThinkingBinding.wrappedValue)
                .help(deepThinkingBinding.wrappedValue ? "已开启深度思考（关闭后直接回答）" : "开启深度思考（回答更细致）")

                if attachmentTask != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("正在添加附件")
                }

                Spacer(minLength: 6)

                if showsContextRing {
                    let usage = contextUsage
                    ContextUsageRing(fraction: usage.fraction, compactLabel: usage.compactLabel, tooltip: usage.tooltip)
                }

                if store.capabilities.engine.contains(.liveVoice), store.capabilities.platformVerified.contains(.liveVoice) {
                    Button {
                        startLive()
                    } label: {
                        Label("实时", systemImage: "waveform")
                    }
                    .minicpmSecondaryPill()
                    .disabled(!canRequestLive)
                    .help("开始实时语音通话")
                }

                primaryActionButton
            }
            .controlSize(.regular)
        }
        .font(.callout)
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay {
            if store.isTemporary {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(theme.amber.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                    .allowsHitTesting(false)
            }
        }
        .fileImporter(isPresented: $showsAttachmentPicker, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): _ = attach(urls.map(WorkspaceAttachmentSource.file))
            case .failure(let error): onFailure(error.localizedDescription)
            }
        }
        .fileImporter(isPresented: $showsVideoPicker, allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                draftVideoNames.append(url.lastPathComponent)
                onOpenVideoPreview?(url.lastPathComponent)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in attach(urls.map(WorkspaceAttachmentSource.file)) }
        .onDisappear { attachmentTask?.cancel() }
    }

    private func contextChip(icon: String, title: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption).foregroundStyle(theme.jade)
            Text(title).font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 18, height: 18)
            }
            .buttonStyle(.plain).foregroundStyle(theme.ink2)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(theme.sunken, in: .rect(cornerRadius: 8, style: .continuous))
    }

    private func draftCard(_ attachment: TurnAttachment) -> some View {
        HStack(spacing: 6) {
            if attachment.kind == .image, let asset = attachment.asset {
                Button { showImage(asset) } label: {
                    WorkspaceThumbnail(asset: asset, media: media, width: 44, height: 36)
                }
                .buttonStyle(.plain).accessibilityHint("发出前预览原图")
                Text(attachment.filename).font(.caption).foregroundStyle(theme.ink2).lineLimit(1).frame(maxWidth: 110)
                if let onOpenAnnotate {
                    Button { onOpenAnnotate(attachment) } label: {
                        Image(systemName: "pencil.tip.crop.circle").font(.caption)
                    }
                    .buttonStyle(.plain).foregroundStyle(theme.jade)
                    .help("极简圈注指代")
                }
            } else {
                WorkspaceDocumentCard(attachment: attachment)
            }
            Button { remove(attachment) } label: {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 22, height: 22)
            }
            .buttonStyle(.plain).foregroundStyle(theme.ink2).accessibilityLabel("移除 \(attachment.filename)")
            .disabled(store.isGeneratingTurn)
        }
        .padding(4)
        .background(theme.sunken, in: .rect(cornerRadius: 8, style: .continuous))
    }

    private var hasDraftContent: Bool {
        !store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.draftAttachments.isEmpty
    }

    private var canSend: Bool {
        attachmentTask == nil && store.isModelLoaded && store.canReloadOrStartModel && !store.isGeneratingTurn &&
            store.capabilities.allows(.turnBasedText) && hasDraftContent
    }

    private var canRequestLive: Bool {
        attachmentTask == nil && store.canReloadOrStartModel && !store.isGeneratingTurn && store.currentPressure != .critical &&
            (store.isModelLoaded || !store.capabilities.model.contains(.liveVoice))
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        if store.isGeneratingTurn {
            Button {
                Task { await store.cancelTurnGeneration() }
            } label: {
                Image(systemName: "stop.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 26, height: 26)
                    .background(theme.cinnabarFill, in: .circle)
            }
            .buttonStyle(.plain)
            .help("停止生成")
            .accessibilityLabel("停止生成")
        } else {
            let showSendIcon = hasDraftContent && !isHoldingVoice
            let isProminent = showSendIcon || isHoldingVoice
            let fill: Color = if isHoldingVoice {
                theme.jadeFill
            } else if showSendIcon {
                canSend ? theme.jadeFill : theme.jadeFill.opacity(0.42)
            } else {
                Color.primary.opacity(0.06)
            }
            let iconColor: Color = isProminent ? Color.white : theme.ink
            let strokeColor: Color? = isProminent ? nil : theme.line.opacity(0.8)

            ComposerSendOrVoiceButton(
                symbolName: showSendIcon ? "arrow.up" : "mic.fill",
                iconColor: iconColor,
                fill: fill,
                strokeColor: strokeColor,
                strokeWidth: 1 / max(displayScale, 1),
                isHoldingVoice: $isHoldingVoice,
                onShortPress: {
                    if hasDraftContent {
                        if canSend {
                            send()
                        } else if !store.isModelLoaded {
                            onFailure("请先载入模型后再发送。")
                        } else if !store.capabilities.allows(.turnBasedText) {
                            onFailure("当前模型不支持文字对话。")
                        }
                    } else {
                        triggerVoiceInput()
                    }
                },
                onLongPress: triggerVoiceInput
            )
            .help(
                hasDraftContent
                    ? (store.capabilities.allows(.turnBasedText) ? "短按发送 (↩)，长按语音输入" : "当前模型不支持文字对话")
                    : "语音输入（输入文字后短按发送、长按语音）"
            )
            .accessibilityLabel(hasDraftContent ? "发送" : "语音输入")
            .accessibilityHint(hasDraftContent ? "短按发送草稿，或使用语音输入动作" : "按住或点击开始语音输入")
            .accessibilityAction(named: "语音输入") { triggerVoiceInput() }
        }
    }

    private func triggerVoiceInput() {
        onFailure("语音输入暂未开放，请先打字或使用实时通话。")
    }

    private func send() {
        guard canSend else { return }
        if let quote = quotedText?.wrappedValue, !quote.isEmpty {
            store.draftText = "> \(quote)\n\n\(store.draftText)"
            quotedText?.wrappedValue = nil
        }
        let deepThinking = deepThinkingBinding.wrappedValue
        run { try await store.sendDraftMessage(deepThinking: deepThinking) }
    }

    private func startLive() { run { try await store.requestStartLiveOrPrompt() } }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        onFailure(nil)
        Task {
            guard media.isCurrent else { return }
            do { try await operation() } catch {
                if media.isCurrent, store.capabilityGapPrompt == nil { onFailure(error.localizedDescription) }
            }
        }
    }

    @discardableResult
    private func attach(_ inputs: [WorkspaceAttachmentSource]) -> Bool {
        guard !inputs.isEmpty, media.isCurrent, attachmentTask == nil, !store.isGeneratingTurn else { return false }
        onFailure(nil)
        attachmentTask = Task {
            defer { attachmentTask = nil }
            for input in inputs {
                guard !Task.isCancelled, media.isCurrent, !store.isLiveNonEnded else { return }
                do {
                    let attachment = try await makeAttachment(input)
                    if let asset = attachment.asset { try await media.discardIfStale(asset) }
                    try Task.checkCancellation()
                    guard media.isCurrent else { return }
                    store.attachDraftItemOrPrompt(attachment)
                } catch is CancellationError { return } catch {
                    if media.isCurrent { onFailure(error.localizedDescription) }
                }
            }
        }
        return true
    }

    private func makeAttachment(_ input: WorkspaceAttachmentSource) async throws -> TurnAttachment {
        switch input {
        case .image(_, let filename):
            guard let asset = try await prepare(input, kind: .image) else { throw AttachmentFailure.mediaUnavailable }
            return .init(filename: filename, kind: .image, byteCount: asset.byteCount, asset: asset)
        case .file(let url):
            guard url.isFileURL else { throw AttachmentFailure.invalidFile }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let type = values.contentType,
                  let bytes = values.fileSize, bytes >= 0, type.conforms(to: .image) || type.conforms(to: .pdf) else {
                throw AttachmentFailure.invalidFile
            }
            let kind: TurnAttachment.Kind = type.conforms(to: .image) ? .image : .document
            let asset = try await prepare(input, kind: kind)
            return .init(filename: url.lastPathComponent, kind: kind, byteCount: asset?.byteCount ?? UInt64(bytes), asset: asset)
        }
    }

    private func prepare(_ input: WorkspaceAttachmentSource, kind: TurnAttachment.Kind) async throws -> MediaAssetRef? {
        if media.scope.isTemporary {
            guard kind == .image, let prepare = media.bridge.prepareTemporaryImage else { return nil }
            let prepared = try await prepare(input)
            try Task.checkCancellation()
            guard media.isCurrent else { throw CancellationError() }
            guard prepared.asset.storedFilename == nil, prepared.asset.thumbnailFilename == nil else {
                throw AttachmentFailure.mediaUnavailable
            }
            store.temporaryMedia[prepared.asset.id] = prepared.data
            return prepared.asset
        }
        guard media.canArchive else { return nil }
        return try await media.bridge.archive?(media.scope.conversationID, input)
    }

    private func remove(_ attachment: TurnAttachment) {
        guard media.isCurrent else { return }
        store.draftAttachments.removeAll { $0.id == attachment.id }
        if store.capabilityGapPrompt?.pendingAttachment?.id == attachment.id { store.dismissCapabilityGapPrompt() }
        guard let asset = attachment.asset else { return }
        Task {
            do { try await media.remove(asset) }
            catch { if media.isCurrent { onFailure(error.localizedDescription) } }
        }
    }

    private enum AttachmentFailure: LocalizedError {
        case invalidFile, mediaUnavailable
        var errorDescription: String? {
            switch self {
            case .invalidFile: "请选择常规图片或 PDF 文件。"
            case .mediaUnavailable: "当前未接入图片处理，无法粘贴图片。"
            }
        }
    }
}

/// Unified rightmost composer button: short press sends draft (or triggers voice when empty), long press (>= 350ms) triggers voice input.
private struct ComposerSendOrVoiceButton: View {
    let symbolName: String
    let iconColor: Color
    let fill: Color
    let strokeColor: Color?
    let strokeWidth: CGFloat
    @Binding var isHoldingVoice: Bool
    let onShortPress: () -> Void
    let onLongPress: () -> Void

    @State private var didTriggerLongPress = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        Button {
            if didTriggerLongPress {
                didTriggerLongPress = false
                return
            }
            onShortPress()
        } label: {
            Image(systemName: symbolName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(iconColor)
                .frame(width: 26, height: 26)
                .background(fill, in: .circle)
                .overlay {
                    if let strokeColor {
                        Circle()
                            .strokeBorder(strokeColor, lineWidth: strokeWidth)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressTrackingCircleButtonStyle { pressed in
            handlePressChange(pressed)
        })
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
            isHoldingVoice = false
        }
    }

    private func handlePressChange(_ pressed: Bool) {
        if pressed {
            didTriggerLongPress = false
            holdTask?.cancel()
            holdTask = Task {
                do {
                    try await Task.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                didTriggerLongPress = true
                isHoldingVoice = true
                onLongPress()
            }
        } else {
            holdTask?.cancel()
            holdTask = nil
            isHoldingVoice = false
        }
    }
}

private struct PressTrackingCircleButtonStyle: ButtonStyle {
    let onPressChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChange(pressed)
            }
    }
}
