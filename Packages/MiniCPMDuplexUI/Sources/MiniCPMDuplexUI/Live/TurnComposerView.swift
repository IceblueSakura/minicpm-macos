import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI
import UniformTypeIdentifiers

struct TurnComposerView: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable var store: DuplexSessionStore
    let onFailure: (String?) -> Void
    @State private var showsAttachmentPicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.draftAttachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(store.draftAttachments) { attachment in
                            HStack(spacing: 5) {
                                AttachmentLabel(attachment: attachment)
                                Button { remove(attachment) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).font(.caption).foregroundStyle(theme.ink2)
                                    .accessibilityLabel("移除 \(attachment.filename)")
                            }
                        }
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
                TextField("输入问题、脚本需求，或拖入图片…", text: $store.draftText)
                    .textFieldStyle(.plain).onSubmit(send)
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
        .fileImporter(isPresented: $showsAttachmentPicker, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): attach(urls)
            case .failure(let error): onFailure(error.localizedDescription)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in attach(urls) }
    }

    private var isLoaded: Bool {
        if case .loaded = store.bundleState { return true }
        return false
    }

    private var canSend: Bool {
        isLoaded && store.canReloadOrStartModel && !store.isGeneratingTurn && store.capabilities.allows(.turnBasedText) &&
            (!store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.draftAttachments.isEmpty)
    }

    private var canRequestLive: Bool {
        store.canReloadOrStartModel && !store.isGeneratingTurn && store.currentPressure != .critical &&
            (isLoaded || !store.selectedModel.capabilities.contains(.liveVoice))
    }

    private func send() {
        guard canSend else { return }
        run { try await store.sendDraftMessage() }
    }

    private func startLive() { run { try await store.requestStartLiveOrPrompt() } }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        onFailure(nil)
        Task {
            do { try await operation() } catch {
                if store.capabilityGapPrompt == nil { onFailure(storeActionMessage(error)) }
            }
        }
    }

    private func attach(_ urls: [URL]) {
        onFailure(nil)
        for url in urls {
            guard url.isFileURL else { onFailure("只能添加本机图片或 PDF 文件。"); continue }
            let hasScope = url.startAccessingSecurityScopedResource()
            defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
            do {
                let metadata = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey])
                guard metadata.isRegularFile == true, let type = metadata.contentType, let size = metadata.fileSize,
                      type.conforms(to: .image) || type.conforms(to: .pdf) else {
                    onFailure("无法添加 \(url.lastPathComponent)：请选择图片或 PDF 文件。")
                    continue
                }
                store.attachDraftItemOrPrompt(.init(filename: url.lastPathComponent,
                                                    kind: type.conforms(to: .image) ? .image : .document,
                                                    byteCount: UInt64(size)))
            } catch { onFailure(error.localizedDescription) }
        }
    }

    private func remove(_ attachment: TurnAttachment) {
        store.draftAttachments.removeAll { $0.id == attachment.id }
        if store.capabilityGapPrompt?.pendingAttachment?.id == attachment.id { store.dismissCapabilityGapPrompt() }
    }
}

struct AttachmentLabel: View {
    @Environment(\.minicpmTheme) private var theme
    let attachment: TurnAttachment

    var body: some View {
        Label(attachment.filename, systemImage: attachment.kind == .image ? "photo" : "doc")
            .font(.caption).lineLimit(1).foregroundStyle(theme.ink2)
            .padding(.horizontal, 7).padding(.vertical, 4).background(theme.sunken, in: .capsule)
            .help(attachment.filename)
    }
}
