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
    let onFailure: (String?) -> Void
    @FocusState private var editorFocused: Bool
    @State private var showsAttachmentPicker = false
    @State private var attachmentTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.draftAttachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(store.draftAttachments) { attachment in draftCard(attachment) }
                    }
                }
                .scrollIndicators(.hidden)
            }
            HStack(spacing: 8) {
                Menu {
                    Button("选择图片或 PDF…") { showsAttachmentPicker = true }
                    if store.runtime is SimulationRuntime {
                        Button("添加示例图片") {
                            onFailure(nil)
                            store.attachDraftItemOrPrompt(.init(filename: "示例图片.png", kind: .image, byteCount: 0))
                        }
                    }
                } label: {
                    Label("添加附件", systemImage: "paperclip").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(attachmentTask != nil || store.isGeneratingTurn)
                TextField("输入问题、脚本需求，或拖入图片…", text: $store.draftText)
                    .textFieldStyle(.plain).focused($editorFocused).onSubmit(send)
                if attachmentTask != nil { ProgressView().controlSize(.small).accessibilityLabel("正在添加附件") }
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
        .dropDestination(for: URL.self) { urls, _ in attach(urls.map(WorkspaceAttachmentSource.file)) }
        .onDisappear { attachmentTask?.cancel() }
    }

    private func draftCard(_ attachment: TurnAttachment) -> some View {
        HStack(spacing: 6) {
            if attachment.kind == .image, let asset = attachment.asset {
                Button { showImage(asset) } label: {
                    WorkspaceThumbnail(asset: asset, media: media, width: 44, height: 36)
                }
                .buttonStyle(.plain).accessibilityHint("发出前预览原图")
                Text(attachment.filename).font(.caption).foregroundStyle(theme.ink2).lineLimit(1).frame(maxWidth: 110)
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
