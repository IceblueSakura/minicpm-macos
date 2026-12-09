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
    let defaultDeepThinking: Bool
    let showsContextRing: Bool
    let quotedText: Binding<String?>?
    let onFailure: (String?) -> Void

    @State private var showsAttachmentPicker = false
    @State private var showsVideoPicker = false
    @State private var attachmentTask: Task<Void, Never>?
    /// Per-conversation override (the composer is re-identified per conversation); seeded from the settings default.
    @State private var deepThinkingOverride: Bool?
    @State private var draftVideoNames: [String] = []
    @State private var hasContextChips = false

    init(
        store: DuplexSessionStore,
        media: WorkspaceMediaAccess,
        showImage: @escaping (MediaAssetRef) -> Void,
        onOpenAnnotate: ((TurnAttachment) -> Void)? = nil,
        onOpenVideoPreview: ((String) -> Void)? = nil,
        defaultDeepThinking: Bool = false,
        showsContextRing: Bool = false,
        quotedText: Binding<String?>? = nil,
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.showImage = showImage
        self.onOpenAnnotate = onOpenAnnotate
        self.onOpenVideoPreview = onOpenVideoPreview
        self.defaultDeepThinking = defaultDeepThinking
        self.showsContextRing = showsContextRing
        self.quotedText = quotedText
        self.onFailure = onFailure
    }

    private var isDeepThinking: Bool { deepThinkingOverride ?? defaultDeepThinking }

    private var isDemo: Bool { store.runtime is SimulationRuntime }

    private var editorHeight: CGFloat {
        let lines = max(1, min(5, store.draftText.split(separator: "\n", omittingEmptySubsequences: false).count))
        return CGFloat(lines) * 19 + 8
    }

    /// Only a real engine reading is shown; without one the ring is omitted rather than estimated.
    private var contextUsage: (fraction: Double, compactLabel: String, tooltip: String)? {
        guard let kv = store.latestKv, kv.capacity > 0 else { return nil }
        let fraction = min(1, max(0, Double(kv.used) / Double(kv.capacity)))
        let pct = Int((fraction * 100).rounded())
        let ratio = "\(InstrumentText.compactTokens(kv.used))/\(InstrumentText.compactTokens(kv.capacity))(\(pct)%)"
        return (fraction, ratio, "对话容量 \(ratio)")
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
                                Button("移除 \(name)", systemImage: "xmark") {
                                    draftVideoNames.removeAll { $0 == name }
                                }
                                .minicpmIconButton()
                                .controlSize(.mini)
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
                placeholder: store.isTemporary ? "临时对话，不会留下记录" : "问点什么，或拖入图片、PDF",
                isEnabled: !store.isGeneratingTurn,
                onSubmit: send,
                onPasteImage: { bytes in
                    _ = attach([.image(bytes, filename: "粘贴图片")])
                }
            )
            .frame(height: editorHeight)

            HStack(spacing: 8) {
                attachButton

                Button("深度思考") {
                    deepThinkingOverride = !isDeepThinking
                }
                .minicpmSecondaryPill(highlighted: isDeepThinking)
                .help(isDeepThinking ? "已开启深度思考（关闭后直接回答）" : "开启深度思考（回答更细致）")

                if attachmentTask != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("正在添加附件")
                }

                Spacer(minLength: 6)

                if showsContextRing, let usage = contextUsage {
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

                sendButton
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

    /// Real builds only attach images/PDFs, so `+` opens the picker directly; demo builds keep the
    /// video / window-snapshot previews behind a menu.
    @ViewBuilder private var attachButton: some View {
        if isDemo {
            Menu {
                Button("图片或 PDF", systemImage: "photo.on.rectangle") { showsAttachmentPicker = true }
                Section("演示") {
                    Button("视频", systemImage: "film") { showsVideoPicker = true }
                    Button(hasContextChips ? "移除当前窗口预览" : "附当前窗口预览", systemImage: "macwindow.badge.plus") {
                        hasContextChips.toggle()
                    }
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
                Image(systemName: "plus").font(.callout.weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(theme.ink)
            .modifier(attachChrome)
            .fixedSize()
            .disabled(attachmentTask != nil || store.isGeneratingTurn)
            .help("添加图片或 PDF")
            .accessibilityLabel("添加附件")
        } else {
            Button { showsAttachmentPicker = true } label: {
                Image(systemName: "plus").font(.callout.weight(.medium)).foregroundStyle(theme.ink)
                    .modifier(attachChrome).contentShape(.circle)
            }
                .buttonStyle(.plain)
                .disabled(attachmentTask != nil || store.isGeneratingTurn)
                .help("添加图片或 PDF")
                .accessibilityLabel("添加附件")
        }
    }

    private var attachChrome: CircleChrome { CircleChrome(stroke: theme.line.opacity(0.8), lineWidth: 1 / max(displayScale, 1)) }

    private func contextChip(icon: String, title: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption).foregroundStyle(theme.jade)
            Text(title).font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
            Button("移除 \(title)", systemImage: "xmark", action: onRemove)
                .minicpmIconButton()
                .controlSize(.mini)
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
            Button("移除 \(attachment.filename)", systemImage: "xmark") {
                remove(attachment)
            }
            .minicpmIconButton()
            .controlSize(.small)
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

    /// Send / stop. Voice dictation is not shipped yet, so an empty draft shows a quiet disabled ↑ instead of a dead mic.
    @ViewBuilder
    private var sendButton: some View {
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
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(hasDraftContent ? Color.white : theme.ink3)
                    .frame(width: 26, height: 26)
                    .background(hasDraftContent ? (canSend ? theme.jadeFill : theme.jadeFill.opacity(0.42)) : Color.primary.opacity(0.06),
                                in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .animation(.snappy(duration: 0.15), value: hasDraftContent)
            .help(sendHelp)
            .accessibilityLabel("发送")
        }
    }

    private var sendHelp: String {
        if !hasDraftContent { return "输入内容后发送（↩）" }
        if !store.isModelLoaded { return "请先载入模型" }
        if !store.capabilities.allows(.turnBasedText) { return "当前模型不支持文字对话" }
        return "发送（↩）"
    }

    private func send() {
        guard canSend else { return }
        if let quote = quotedText?.wrappedValue, !quote.isEmpty {
            store.draftText = "> \(quote)\n\n\(store.draftText)"
            quotedText?.wrappedValue = nil
        }
        let deepThinking = isDeepThinking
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

private struct CircleChrome: ViewModifier {
    let stroke: Color
    let lineWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(width: 26, height: 26)
            .background(Color.primary.opacity(0.06), in: .circle)
            .overlay { Circle().strokeBorder(stroke, lineWidth: lineWidth).allowsHitTesting(false) }
    }
}
