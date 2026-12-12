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
    let defaultDeepThinking: Bool
    let showsContextRing: Bool
    let quotedText: Binding<String?>?
    let onFailure: (String?) -> Void

    @State private var showsAttachmentPicker = false
    @State private var attachmentTask: Task<Void, Never>?
    /// Per-conversation override (the composer is re-identified per conversation); seeded from the settings default.
    @State private var deepThinkingOverride: Bool?

    init(
        store: DuplexSessionStore,
        media: WorkspaceMediaAccess,
        showImage: @escaping (MediaAssetRef) -> Void,
        defaultDeepThinking: Bool = false,
        showsContextRing: Bool = false,
        quotedText: Binding<String?>? = nil,
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.showImage = showImage
        self.defaultDeepThinking = defaultDeepThinking
        self.showsContextRing = showsContextRing
        self.quotedText = quotedText
        self.onFailure = onFailure
    }

    private var isDeepThinking: Bool { deepThinkingOverride ?? defaultDeepThinking }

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
        return (fraction, ratio, LS("对话容量 \(ratio)"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let quote = quotedText?.wrappedValue, !quote.isEmpty {
                HStack(spacing: 8) {
                    Rectangle().fill(theme.jade).frame(width: 2)
                    Text(L("引用追问：\(quote)"))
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

            if !store.draftAttachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(store.draftAttachments) { attachment in draftCard(attachment) }
                    }
                }
                .scrollIndicators(.hidden)
            }

            MultilineComposerEditor(
                text: $store.draftText,
                placeholder: store.isTemporary ? LS("临时对话，不会留下记录") : LS("输入问题，或拖入图片、PDF"),
                isEnabled: !store.isGeneratingTurn,
                onSubmit: send,
                onPasteImage: { bytes in
                    _ = attach([.image(bytes, filename: LS("粘贴图片"))])
                }
            )
            .frame(height: editorHeight)

            HStack(spacing: 8) {
                attachButton

                Button(L("深度思考")) {
                    deepThinkingOverride = !isDeepThinking
                }
                .minicpmSecondaryPill(highlighted: isDeepThinking)
                .disabled(!store.isModelLoaded)
                .help(isDeepThinking ? LS("已开启深度思考（关闭后直接回答）") : LS("开启深度思考（回答更细致）"))

                if attachmentTask != nil {
                    ProgressView().controlSize(.small).accessibilityLabel(L("正在添加附件"))
                }

                Spacer(minLength: 6)

                if showsContextRing, let usage = contextUsage {
                    ContextUsageRing(fraction: usage.fraction, compactLabel: usage.compactLabel, tooltip: usage.tooltip)
                }

                if store.capabilities.engine.contains(.liveVoice), store.capabilities.platformVerified.contains(.liveVoice) {
                    Button {
                        startLive()
                    } label: {
                        Label(L("实时"), systemImage: "waveform")
                    }
                    .minicpmSecondaryPill()
                    .disabled(!canRequestLive)
                    .help(L("开始实时语音通话"))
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
        .dropDestination(for: URL.self) { urls, _ in attach(urls.map(WorkspaceAttachmentSource.file)) }
        .onDisappear { attachmentTask?.cancel() }
    }

    private var attachButton: some View {
        Button { showsAttachmentPicker = true } label: {
            Image(systemName: "plus").font(.callout.weight(.medium)).foregroundStyle(theme.ink)
                .modifier(attachChrome).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(attachmentTask != nil || store.isGeneratingTurn)
        .help(L("添加图片或 PDF"))
        .accessibilityLabel(L("添加附件"))
    }

    private var attachChrome: CircleChrome { CircleChrome(stroke: theme.line.opacity(0.8), lineWidth: 1 / max(displayScale, 1)) }

    private func draftCard(_ attachment: TurnAttachment) -> some View {
        HStack(spacing: 6) {
            if attachment.kind == .image, let asset = attachment.asset {
                Button { showImage(asset) } label: {
                    WorkspaceThumbnail(asset: asset, media: media, width: 44, height: 36)
                }
                .buttonStyle(.plain).accessibilityHint(L("发出前预览原图"))
                Text(attachment.filename).font(.caption).foregroundStyle(theme.ink2).lineLimit(1).frame(maxWidth: 110)
            } else {
                WorkspaceDocumentCard(attachment: attachment)
            }
            Button(L("移除 \(attachment.filename)"), systemImage: "xmark") {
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
                // Stopping is a pause, not an error or capture: neutral ink, never cinnabar.
                Image(systemName: "stop.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(theme.surface)
                    .frame(width: 26, height: 26)
                    .background(theme.ink, in: .circle)
            }
            .buttonStyle(.plain)
            .help(L("停止生成"))
            .accessibilityLabel(L("停止生成"))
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
            .accessibilityLabel(L("发送"))
        }
    }

    private var sendHelp: String {
        if !hasDraftContent { return LS("输入内容后发送（↩）") }
        if !store.isModelLoaded { return LS("请先载入模型") }
        if !store.capabilities.allows(.turnBasedText) { return LS("当前模型不支持文字对话") }
        return LS("发送（↩）")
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
            case .invalidFile: LS("请选择常规图片或 PDF 文件。")
            case .mediaUnavailable: LS("当前未接入图片处理，无法粘贴图片。")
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
