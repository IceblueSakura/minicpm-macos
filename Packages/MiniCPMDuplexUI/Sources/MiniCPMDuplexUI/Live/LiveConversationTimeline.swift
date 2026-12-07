import AppKit
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct LiveConversationTimeline: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let onChooseModelDirectory: () -> Void
    let onToggleCompanionHUD: () -> Void
    let onOpenModelSwitcher: () -> Void
    var replyFont: ReplyFont = .system
    var customReplyFontFamily: String? = nil
    var activePersonaTitle: String = "日常伴侣"
    var availablePersonaTitles: [String] = ["日常伴侣", "口语陪练", "文档导读", "看屏讨论搭档", "简洁直答"]
    var onSelectPersona: ((String) -> Void)? = nil
    var savedModelFolderName: String? = nil
    var onLoadSavedModel: (() -> Void)? = nil
    let replay: WorkspaceReplayPresentation
    let media: WorkspaceMediaAccess
    let showImage: (MediaAssetRef) -> Void
    let onFailure: (String) -> Void

    var body: some View {
        let bySession = Dictionary(store.recordings.map { ($0.liveSessionID, $0) }, uniquingKeysWith: { _, newer in newer })
        let highlightedID = highlightedEntryID()
        let cardIDs = Set(store.timeline.compactMap { item -> UUID? in
            if case .liveSessionCard(let recording) = item { return recording.id }
            return nil
        })
        return LazyVStack(alignment: .leading, spacing: 16) {
            if store.timeline.isEmpty, !store.isLiveNonEnded { modelStatusHero }
            ForEach(store.timeline) { item in
                Group {
                    switch item {
                    case .turnMessage(let message): messageRow(message)
                    case .liveEntry(let entry):
                        transcriptRow(entry, recording: entry.sessionID.flatMap { bySession[$0] }, isHighlighted: highlightedID == entry.id)
                    case .liveSessionCard(let recording): replayCard(recording)
                    case .modelSwitch(let event): modelSwitch(event)
                    }
                }
                .id(item.id)
            }
            // Old documents may have a recording but no card or session IDs. Do not
            // invent an anchor among their transcript rows.
            ForEach(store.recordings.filter { !cardIDs.contains($0.id) }) { recording in
                replayCard(recording).id(recording.id)
            }
        }
    }

    private var modelStatusHero: some View {
        VStack(spacing: 12) {
            BrandMark().frame(width: 44, height: 44)
            switch store.bundleState {
            case .unloaded, .failed:
                Text("载入本机模型").font(.title3.weight(.semibold))
                if case .failed(let reason) = store.bundleState {
                    Text(RuntimeCopy.faultReason(reason, technical: store.showsTechInfo))
                        .font(.callout).foregroundStyle(theme.cinnabar)
                } else {
                    Text("模型就绪后即可开始。").font(.callout).foregroundStyle(theme.ink2)
                }
                modelLoadButtons
            case .loading(let stage, let progress):
                ProgressView(value: progress).frame(maxWidth: 260)
                Text("\(RuntimeCopy.loadingStage(stage, technical: store.showsTechInfo))…")
                    .font(.callout).foregroundStyle(theme.ink2)
            case .unloading:
                ProgressView("正在释放模型内存…")
            case .quarantined(let reason, let waiting):
                Text(waiting
                     ? "后台推理服务正在重置（\(RuntimeCopy.faultReason(reason, technical: store.showsTechInfo))）…"
                     : "后台推理服务已重置，请重新载入模型。")
                    .font(.callout).foregroundStyle(theme.cinnabar)
                if !waiting { modelLoadButtons }
            case .loaded:
                Text(store.isTemporary ? "这段对话不会留下记录" : "想一起做点什么？").font(.title2.weight(.semibold))
                Text("\(store.selectedModel.displayName) 已就绪 · 100% 本机处理").font(.footnote).foregroundStyle(theme.ink2)
                if let onSelectPersona {
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(availablePersonaTitles, id: \.self) { title in
                                let selected = activePersonaTitle == title
                                Button(title) {
                                    onSelectPersona(title)
                                }
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? theme.jadeSoft : theme.raised, in: .capsule)
                                .overlay {
                                    Capsule().strokeBorder(selected ? theme.jade.opacity(0.4) : theme.line, lineWidth: 1)
                                }
                                .foregroundStyle(selected ? theme.jade : theme.ink2)
                                .buttonStyle(.plain)
                            }
                        }
                        if store.isTemporary {
                            Text("临时对话可手动选用通用人设，但彻底隔离全局偏好且绝不留痕")
                                .font(.caption2).foregroundStyle(theme.ink3)
                        }
                    }
                    .padding(.top, 2)
                }
                if store.capabilities.allows(.liveVoice) {
                    Button("打开桌面伴侣", systemImage: "macwindow.on.rectangle", action: onToggleCompanionHUD)
                        .buttonStyle(.bordered)
                }
            }
        }
        .foregroundStyle(theme.ink).frame(maxWidth: .infinity).padding(.vertical, 32)
    }

    @ViewBuilder
    private var modelLoadButtons: some View {
        let importsOmni = store.selectedModel.id == ModelCatalog.omni45.id &&
            store.capabilities.allows(.localDirectoryImport) && !(store.runtime is SimulationRuntime)
        if importsOmni, let folder = savedModelFolderName, let loadSaved = onLoadSavedModel {
            HStack(spacing: 10) {
                Button("载入上次模型（\(folder)）", action: loadSaved)
                    .font(.callout.weight(.semibold)).minicpmProminentPill()
                    .disabled(!store.canReloadOrStartModel || store.isGeneratingTurn)
                Button("更换目录…", action: onChooseModelDirectory)
                    .buttonStyle(.bordered)
                    .disabled(!store.canReloadOrStartModel || store.isGeneratingTurn)
            }
        } else {
            Button(importsOmni ? "选择本地模型目录…" : "选择模型…",
                   action: importsOmni ? onChooseModelDirectory : onOpenModelSwitcher)
                .font(.callout.weight(.semibold)).minicpmProminentPill()
                .disabled(!store.canReloadOrStartModel || store.isGeneratingTurn)
        }
    }

    private func replayCard(_ recording: DualTrackRecordingRef) -> some View {
        WorkspaceReplayCard(recording: recording, conversationID: media.scope.conversationID,
                            replay: replay, isLive: store.isLiveNonEnded,
                            showsTechInfo: store.showsTechInfo, isSimulation: store.runtime is SimulationRuntime)
    }

    private func modelSwitch(_ event: ModelSwitchEvent) -> some View {
        HStack(spacing: 8) {
            InstrumentHairline()
            Text("已切换至 \(event.toModelName)")
                .font(.caption).foregroundStyle(theme.ink2).lineLimit(1)
                .padding(.horizontal, 9).padding(.vertical, 4).background(theme.sunken, in: .capsule)
            InstrumentHairline()
        }
    }

    private func highlightedEntryID() -> UUID? {
        guard !store.isLiveNonEnded, let progress = replay.progress,
              let session = store.recordings.first(where: { $0.id == progress.recordingID })?.liveSessionID else { return nil }
        var latest: LiveTranscriptEntry?
        var time = -Double.infinity
        for entry in store.transcript where entry.sessionID == session {
            guard let start = entry.startSeconds, start >= time, start <= progress.elapsedSeconds else { continue }
            latest = entry
            time = start
        }
        guard let latest, latest.endSeconds.map({ progress.elapsedSeconds <= $0 }) ?? true else { return nil }
        if case .gap = latest.kind { return nil }
        return latest.id
    }

    @ViewBuilder
    private func messageRow(_ message: TurnMessage) -> some View {
        if message.role == .user {
            VStack(alignment: .trailing, spacing: 8) {
                if !message.text.isEmpty { Text(message.text).textSelection(.enabled) }
                attachments(message.attachments)
            }
            .font(.callout).foregroundStyle(theme.ink).padding(12)
            .background(theme.userBubble, in: .rect(cornerRadius: 14))
            .padding(.leading, 48).frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(message.modelShortName).font(.caption.weight(.semibold)).foregroundStyle(theme.jade)
                    if message.wasCancelled { Text("已停止").font(.caption2).foregroundStyle(theme.ink2) }
                    else if message.isStreaming { ProgressView().controlSize(.mini) }
                }
                if let thinking = message.thinkingText, !thinking.isEmpty {
                    DisclosureGroup("思考过程") {
                        MarkdownView(text: thinking, replyFont: replyFont, customReplyFontFamily: customReplyFontFamily, isStreaming: message.isStreaming).padding(.top, 4)
                    }
                    .font(.caption).foregroundStyle(theme.ink2)
                }
                MarkdownView(text: message.text, replyFont: replyFont, customReplyFontFamily: customReplyFontFamily, isStreaming: message.isStreaming)
                HStack(spacing: 10) {
                    if !message.isStreaming, !message.text.isEmpty {
                        CopyReplyButton(text: message.text)
                        Button {
                            let modeHint = (store.selectedModel.family == .omniDuplex && store.isModelLoaded)
                                ? "将复用当前已驻留 MiniCPM-o 参考音色离线朗读（真实播放链路待接入）。"
                                : "当前驻留为非语音专才，单工朗读将直接调用系统离线 AVSpeechSynthesizer（不隐式冷启语音大模型）。"
                            onFailure(modeHint)
                        } label: {
                            Label("朗读", systemImage: "speaker.wave.2")
                                .font(.caption2)
                                .foregroundStyle(theme.ink3)
                        }
                        .buttonStyle(.plain)
                        .help("离线朗读这条回答")

                        Button {
                            onOpenModelSwitcher()
                        } label: {
                            Label("换模型重答", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption2)
                                .foregroundStyle(theme.ink3)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isLiveNonEnded)

                        Button {
                            let panel = NSSavePanel()
                            panel.nameFieldStringValue = "sideband-reply.md"
                            if panel.runModal() == .OK, let url = panel.url {
                                try? message.text.write(to: url, atomically: true, encoding: .utf8)
                            }
                        } label: {
                            Label("保存", systemImage: "square.and.arrow.down")
                                .font(.caption2)
                                .foregroundStyle(theme.ink3)
                        }
                        .buttonStyle(.plain)
                    }
                    if store.showsTechInfo, let metrics = message.metrics {
                        let values = [metrics.ttftMs.map { "首字 \(InstrumentText.ms($0))" },
                                      metrics.tokensPerSec.map(InstrumentText.rate),
                                      metrics.visionEncodeMs.map { "视觉 \(InstrumentText.ms($0))" },
                                      metrics.prefillMs.map { "预填充 \(InstrumentText.ms($0))" },
                                      metrics.decodeMs.map { "解码 \(InstrumentText.ms($0))" },
                                      metrics.peakMemoryBytes.map { "峰值 \(InstrumentText.gib($0))" }].compactMap { $0 }
                        if !values.isEmpty {
                            let details = values.joined(separator: " · ")
                            Text(details).font(.caption.monospaced()).monospacedDigit().lineLimit(1)
                                .foregroundStyle(theme.ink2).help(details)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func transcriptRow(_ entry: LiveTranscriptEntry, recording: DualTrackRecordingRef?, isHighlighted: Bool) -> some View {
        switch entry.kind {
        case .model(let text, let interrupted):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Sideband · 实时").font(.caption.weight(.semibold)).foregroundStyle(theme.jade)
                    if interrupted { Text("被你打断").font(.caption2).foregroundStyle(theme.amber) }
                    timestamp(entry, recording: recording)
                    Spacer(minLength: 0)
                    if !text.isEmpty { CopyReplyButton(text: text) }
                }
                MarkdownView(text: text, replyFont: replyFont, customReplyFontFamily: customReplyFontFamily)
            }
            .padding(5).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 10).fill(theme.jadeSoft)
                        .strokeBorder(theme.jade.opacity(0.35), lineWidth: 0.5)
                }
            }
        case .gap(let reason, let seconds):
            HStack(spacing: 8) {
                InstrumentHairline()
                Text("\(pauseLabel(reason)) · 暂停了 \(seconds) 秒").font(.caption).monospacedDigit()
                    .foregroundStyle(theme.ink2).fixedSize()
                InstrumentHairline()
            }
        case .userNote(let label, let text, let hasSnapshot, let asset):
            userEntry(text, timestamp: timestamp(entry, recording: recording), isHighlighted: isHighlighted) {
                Label(label, systemImage: hasSnapshot ? "photo" : "note.text").font(.caption2).foregroundStyle(theme.ink2)
                if let asset { imageButton(asset) }
            }
        case .userSpeech(let text):
            userEntry(text, timestamp: timestamp(entry, recording: recording), isHighlighted: isHighlighted) { EmptyView() }
        }
    }

    @ViewBuilder private func attachments(_ attachments: [TurnAttachment]) -> some View {
        let images = attachments.compactMap { $0.kind == .image ? $0.asset : nil }
        if !images.isEmpty {
            let cols = min(3, images.count)
            let gridWidth = CGFloat(cols) * 96 + CGFloat(max(0, cols - 1)) * 6
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 6), count: cols), spacing: 6) {
                ForEach(images) { imageButton($0) }
            }
            .frame(width: gridWidth)
        }
        ForEach(attachments.filter { $0.kind == .document || $0.asset == nil }) { attachment in
            let open: (() -> Void)? = if !media.scope.isTemporary, let handler = media.bridge.openPDF,
                                         attachment.kind == .document, let asset = attachment.asset {
                { do { try handler(media.scope.conversationID, asset) } catch { onFailure(error.localizedDescription) } }
            } else { nil }
            WorkspaceDocumentCard(attachment: attachment, open: open)
        }
    }

    private func imageButton(_ asset: MediaAssetRef) -> some View {
        Button { showImage(asset) } label: { WorkspaceThumbnail(asset: asset, media: media) }
            .buttonStyle(.plain).accessibilityHint("预览原图")
    }

    @ViewBuilder private func timestamp(_ entry: LiveTranscriptEntry, recording: DualTrackRecordingRef?) -> some View {
        if let seconds = entry.startSeconds {
            let time = workspaceClock(seconds)
            if !store.isLiveNonEnded, let recording, let seek = replay.bridge.seekReplay {
                Button(time) { seek(recording, seconds, true) }
                    .buttonStyle(.plain).font(.caption2.monospacedDigit()).foregroundStyle(theme.ink2)
                    .padding(.horizontal, 4).padding(.vertical, 2).minicpmHoverHighlight(cornerRadius: 4)
                    .help("从 \(time) 开始播放")
            } else {
                Text(time).font(.caption2.monospacedDigit()).foregroundStyle(theme.ink2)
            }
        }
    }

    private func userEntry<Timestamp: View, Leading: View>(_ text: String, timestamp: Timestamp, isHighlighted: Bool,
                                                          @ViewBuilder leading: () -> Leading) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            leading()
            Text(text).font(.callout).foregroundStyle(theme.ink).textSelection(.enabled)
            HStack(spacing: 6) {
                timestamp
                if !text.isEmpty { CopyReplyButton(text: text) }
            }
        }
        .padding(10)
        .background {
            let bubble = RoundedRectangle(cornerRadius: 10)
            bubble.fill(theme.userBubble)
            if isHighlighted { bubble.fill(theme.jadeSoft.opacity(0.7)).strokeBorder(theme.jade, lineWidth: 1.25) }
        }
        .padding(4).frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func pauseLabel(_ reason: LivePauseReason) -> String {
        switch reason {
        case .headphoneUnplugged: "耳机已拔出"
        case .thermalCritical: "设备过热"
        case .lowBattery: "电池电量低"
        case .idleTimeout: "会话闲置"
        case .screenLocked: "屏幕已锁定"
        case .appInterrupted: "会话被中断"
        case .userPaused: "手动暂停"
        }
    }
}

private struct CopyReplyButton: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var copied = false
    @State private var isHovered = false
    let text: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                if copied { Text("已复制") }
            }
            .font(.caption2)
            .foregroundStyle(copied ? theme.jade : theme.ink3)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .minicpmHoverHighlight(cornerRadius: 5)
        }
        .buttonStyle(.plain)
        .opacity(isHovered || copied ? 1 : 0.8)
        .onHover { isHovered = $0 }
        .accessibilityLabel("复制这条消息")
        .help("复制这条消息")
    }
}
