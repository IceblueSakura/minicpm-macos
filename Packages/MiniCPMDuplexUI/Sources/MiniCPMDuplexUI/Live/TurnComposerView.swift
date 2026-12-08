import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI
import UniformTypeIdentifiers

struct TurnComposerView: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var store: DuplexSessionStore
    let media: WorkspaceMediaAccess
    let showImage: (MediaAssetRef) -> Void
    let onOpenAnnotate: ((TurnAttachment) -> Void)?
    let onOpenLocalRedaction: (() -> Void)?
    let onOpenVideoPreview: ((String) -> Void)?
    let isDeepThinking: Binding<Bool>?
    let showsContextRing: Bool
    let showsLoadHairline: Bool
    let quotedText: Binding<String?>?
    let onFailure: (String?) -> Void

    @State private var showsAttachmentPicker = false
    @State private var showsVideoPicker = false
    @State private var attachmentTask: Task<Void, Never>?
    @State private var localDeepThinking = false
    @State private var draftVideoNames: [String] = []
    @State private var hasContextChips = false

    init(
        store: DuplexSessionStore,
        media: WorkspaceMediaAccess,
        showImage: @escaping (MediaAssetRef) -> Void,
        onOpenAnnotate: ((TurnAttachment) -> Void)? = nil,
        onOpenLocalRedaction: (() -> Void)? = nil,
        onOpenVideoPreview: ((String) -> Void)? = nil,
        isDeepThinking: Binding<Bool>? = nil,
        showsContextRing: Bool = false,
        showsLoadHairline: Bool = false,
        quotedText: Binding<String?>? = nil,
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.showImage = showImage
        self.onOpenAnnotate = onOpenAnnotate
        self.onOpenLocalRedaction = onOpenLocalRedaction
        self.onOpenVideoPreview = onOpenVideoPreview
        self.isDeepThinking = isDeepThinking
        self.showsContextRing = showsContextRing
        self.showsLoadHairline = showsLoadHairline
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

    private var contextFraction: Double {
        if let kv = store.latestKv, kv.capacity > 0 {
            return Double(kv.used) / Double(kv.capacity)
        }
        let estimatedTokens = store.timeline.count * 120 + store.draftText.count / 2
        return min(1, Double(estimatedTokens) / Double(max(1, store.params.nCtx)))
    }

    private var contextTooltip: String {
        if let kv = store.latestKv, kv.capacity > 0 {
            let pct = Int((Double(kv.used) / Double(kv.capacity) * 100).rounded())
            return "上下文占用 \(kv.used.formatted()) / \(kv.capacity.formatted()) (\(pct)%)"
        }
        let pct = Int((contextFraction * 100).rounded())
        return "上下文估算占用约 \(pct)%（上限 \(store.params.nCtx.formatted())）"
    }

    private var loadHairlineState: (fraction: Double, severity: LoadHairlineBar.Severity, tooltip: String) {
        let fit = store.memoryFit(for: store.selectedModel)
        let used = InstrumentText.residentHelperBytes(for: store.selectedModel, in: store) ?? fit.estimatedTotalBytes
        let ratio = fit.safeBudgetBytes > 0 ? min(1, Double(used) / Double(fit.safeBudgetBytes)) : 0.25
        let severity: LoadHairlineBar.Severity = switch store.currentPressure {
        case .critical: .critical
        case .serious, .fair: .elevated
        case .nominal: ratio >= 0.85 ? .elevated : .nominal
        }
        return (ratio, severity, "系统负载：\(store.currentPressure.instrumentLabel) · 内存水位 \(Int((ratio * 100).rounded()))%")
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
                    ? "临时对话（不落盘、不读偏好）… 回车发送，Shift+回车换行"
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
                    Button("本地视频", systemImage: "film") { showsVideoPicker = true }
                    Button(hasContextChips ? "移除桌面现场预览" : "附当前现场预览", systemImage: "macwindow.badge.plus") {
                        hasContextChips.toggle()
                    }
                    if let onOpenLocalRedaction {
                        Divider()
                        Button("隐私脱敏", systemImage: "checkmark.shield", action: onOpenLocalRedaction)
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
                    Label("添加附件", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(theme.ink)
                .padding(.horizontal, 10)
                .frame(minHeight: 22)
                .background(Color.primary.opacity(0.07), in: .capsule)
                .fixedSize()
                .disabled(attachmentTask != nil || store.isGeneratingTurn)
                .help("添加图片、PDF、视频、现场预览或打开隐私脱敏")

                Button(deepThinkingBinding.wrappedValue ? "深思" : "快答") {
                    deepThinkingBinding.wrappedValue.toggle()
                }
                .minicpmSecondaryPill(highlighted: deepThinkingBinding.wrappedValue)
                .help("在快答（低延迟省电）与深思（复杂推理）间切换")

                Button {
                    onFailure("离线语音转文字输入（SpeechAnalyzer）将在实机权限与管线验证后接入。")
                } label: {
                    Label("说话输入", systemImage: "mic").labelStyle(.iconOnly)
                }
                .minicpmSecondaryPill()
                .help("离线说话输入（待实测接入）")

                if attachmentTask != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("正在添加附件")
                }

                Spacer(minLength: 6)

                if showsContextRing {
                    ContextUsageRing(fraction: contextFraction, tooltip: contextTooltip)
                }

                if store.capabilities.engine.contains(.liveVoice), store.capabilities.platformVerified.contains(.liveVoice) {
                    Button {
                        startLive()
                    } label: {
                        Label("开始实时", systemImage: "waveform")
                    }
                    .minicpmSecondaryPill()
                    .disabled(!canRequestLive)
                }

                if store.isGeneratingTurn {
                    Button {
                        Task { await store.cancelTurnGeneration() }
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                    }
                    .minicpmDangerPill()
                    .help("停止生成")
                } else {
                    Button("发送", action: send)
                        .minicpmProminentPill()
                        .disabled(!canSend)
                        .help(store.capabilities.allows(.turnBasedText) ? "发送草稿 (↩)" : "当前推理环境不支持文字对话")
                }
            }
            .controlSize(.small)

            if showsLoadHairline {
                let load = loadHairlineState
                LoadHairlineBar(fraction: load.fraction, severity: load.severity, tooltip: load.tooltip)
                    .padding(.top, 2)
            }
        }
        .font(.callout)
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, showsLoadHairline ? 7 : 11)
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

    private var canSend: Bool {
        attachmentTask == nil && store.isModelLoaded && store.canReloadOrStartModel && !store.isGeneratingTurn &&
            store.capabilities.allows(.turnBasedText) &&
            (!store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.draftAttachments.isEmpty)
    }

    private var canRequestLive: Bool {
        attachmentTask == nil && store.canReloadOrStartModel && !store.isGeneratingTurn && store.currentPressure != .critical &&
            (store.isModelLoaded || !store.capabilities.model.contains(.liveVoice))
    }

    private func send() {
        guard canSend else { return }
        if let quote = quotedText?.wrappedValue, !quote.isEmpty {
            store.draftText = "> \(quote)\n\n\(store.draftText)"
            quotedText?.wrappedValue = nil
        }
        run { try await store.sendDraftMessage() }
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
            case .invalidFile: "请选择本机常规图片或 PDF 文件。"
            case .mediaUnavailable: "当前未接入图片处理，无法粘贴图片。"
            }
        }
    }
}
