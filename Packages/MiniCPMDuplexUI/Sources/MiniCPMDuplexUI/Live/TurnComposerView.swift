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
    let onFailure: (String?) -> Void
    @FocusState private var editorFocused: Bool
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
        onFailure: @escaping (String?) -> Void
    ) {
        self.store = store
        self.media = media
        self.showImage = showImage
        self.onOpenAnnotate = onOpenAnnotate
        self.onOpenLocalRedaction = onOpenLocalRedaction
        self.onOpenVideoPreview = onOpenVideoPreview
        self.isDeepThinking = isDeepThinking
        self.onFailure = onFailure
    }

    private var deepThinkingBinding: Binding<Bool> {
        isDeepThinking ?? $localDeepThinking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.draftAttachments.isEmpty || !draftVideoNames.isEmpty || hasContextChips {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        if hasContextChips {
                            contextChip(icon: "doc.on.clipboard", title: "当前现场快照") {
                                hasContextChips = false
                            }
                        }
                        ForEach(draftVideoNames, id: \.self) { name in
                            HStack(spacing: 6) {
                                Button {
                                    onOpenVideoPreview?(name)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "film")
                                            .foregroundStyle(theme.jade)
                                        Text(name).font(.caption).foregroundStyle(theme.ink).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help("点击打开视频时间戳精看演示")
                                Button {
                                    draftVideoNames.removeAll { $0 == name }
                                } label: {
                                    Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain).foregroundStyle(theme.ink2)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(theme.sunken, in: .rect(cornerRadius: 8))
                        }
                        ForEach(store.draftAttachments) { attachment in draftCard(attachment) }
                    }
                }
                .scrollIndicators(.hidden)
            }
            HStack(spacing: 8) {
                Menu {
                    Button("选择图片或 PDF…", systemImage: "photo.on.rectangle") { showsAttachmentPicker = true }
                    Button("选择本地短视频 / 录屏…", systemImage: "film") { showsVideoPicker = true }
                    Button(hasContextChips ? "移除当前现场预览" : "附当前桌面现场（预览芯片）", systemImage: "macwindow.badge.plus") {
                        hasContextChips.toggle()
                    }
                    if let onOpenLocalRedaction {
                        Divider()
                        Button("本机隐私脱敏安检门…", systemImage: "checkmark.shield", action: onOpenLocalRedaction)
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
                    Label("添加附件与工具", systemImage: "paperclip").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(attachmentTask != nil || store.isGeneratingTurn)

                TextField("输入问题、文档需求，或拖入图片 / PDF / 视频…", text: $store.draftText)
                    .textFieldStyle(.plain).focused($editorFocused).onSubmit(send)

                if attachmentTask != nil { ProgressView().controlSize(.small).accessibilityLabel("正在添加附件") }

                Button {
                    deepThinkingBinding.wrappedValue.toggle()
                } label: {
                    Text(deepThinkingBinding.wrappedValue ? "深思" : "快答")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(deepThinkingBinding.wrappedValue ? theme.jadeSoft : theme.sunken, in: .capsule)
                        .foregroundStyle(deepThinkingBinding.wrappedValue ? theme.jade : theme.ink2)
                }
                .buttonStyle(.plain)
                .help("在快答（低延迟省电）与深思（复杂推理）间切换")

                Button {
                    onFailure("离线语音转文字输入（SpeechAnalyzer）将在实机权限与管线验证后接入。")
                } label: {
                    Image(systemName: "mic")
                        .foregroundStyle(theme.ink2)
                }
                .buttonStyle(.plain)
                .help("离线说话输入（待实测接入）")

                if store.isGeneratingTurn {
                    Button("停止生成", systemImage: "stop.fill") { Task { await store.cancelTurnGeneration() } }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).help("停止生成")
                } else {
                    Button("发送", action: send).minicpmProminentPill().disabled(!canSend)
                        .help(store.capabilities.allows(.turnBasedText) ? "发送草稿" : "当前推理环境不支持文字对话")
                }
                if store.capabilities.engine.contains(.liveVoice), store.capabilities.platformVerified.contains(.liveVoice) {
                    Button("开始实时", systemImage: "waveform", action: startLive)
                        .buttonStyle(.bordered).disabled(!canRequestLive)
                }
            }
        }
        .font(.callout).foregroundStyle(theme.ink)
        .padding(12).glassEffect(.regular, in: .rect(cornerRadius: 18))
        .background {
            WorkspaceImagePaste(composerHasFocus: editorFocused) { bytes in
                attach([.image(bytes, filename: "粘贴图片")])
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
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain).foregroundStyle(theme.ink2)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(theme.sunken, in: .rect(cornerRadius: 8))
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
                    Button {
                        onOpenAnnotate(attachment)
                    } label: {
                        Image(systemName: "pencil.tip.crop.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.plain).foregroundStyle(theme.jade)
                    .help("极简圈注指代")
                }
            } else {
                WorkspaceDocumentCard(attachment: attachment)
            }
            Button { remove(attachment) } label: {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).foregroundStyle(theme.ink2).accessibilityLabel("移除 \(attachment.filename)")
            .disabled(store.isGeneratingTurn)
        }
        .padding(4).background(theme.sunken, in: .rect(cornerRadius: 8))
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
