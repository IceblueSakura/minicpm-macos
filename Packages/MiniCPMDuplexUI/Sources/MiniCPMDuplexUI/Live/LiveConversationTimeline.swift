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

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if store.messages.isEmpty, store.transcript.isEmpty, !store.isLiveNonEnded { modelStatusHero }
            if store.pendingDeletionRecording != nil {
                HStack {
                    Text("已删除通话录音").foregroundStyle(theme.ink2)
                    Spacer()
                    Button("撤销") { store.undoRecordingDeletion() }.buttonStyle(.link)
                }
                .font(.callout).padding(10).background(theme.raised, in: .rect(cornerRadius: 8))
            }
            if let recording = store.lastRecording, !store.isLiveNonEnded { replaySummaryCard(recording) }
            ForEach(store.messages) { message in messageRow(message) }
            ForEach(store.transcript) { entry in transcriptRow(entry) }
            LiveReadoutBar(store: store)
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
                modelLoadButton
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
                if !waiting { modelLoadButton }
            case .loaded:
                Text(store.isTemporary ? "这段对话不会留下记录" : "想一起做点什么？").font(.title2.weight(.semibold))
                Text("\(store.selectedModel.displayName) 已就绪").font(.footnote).foregroundStyle(theme.ink2)
                if store.capabilities.allows(.liveVoice) {
                    Button("打开桌面伴侣", systemImage: "macwindow.on.rectangle", action: onToggleCompanionHUD)
                        .buttonStyle(.bordered)
                }
            }
        }
        .foregroundStyle(theme.ink).frame(maxWidth: .infinity).padding(.vertical, 32)
    }

    private var modelLoadButton: some View {
        let importsOmni = store.selectedModel.id == ModelCatalog.omni45.id &&
            store.capabilities.allows(.localDirectoryImport) && !(store.runtime is SimulationRuntime)
        return Button(importsOmni ? "选择本地模型目录…" : "选择模型…",
                      action: importsOmni ? onChooseModelDirectory : onOpenModelSwitcher)
            .font(.callout.weight(.semibold)).minicpmProminentPill()
            .disabled(!store.canReloadOrStartModel || store.isGeneratingTurn)
    }

    private func replaySummaryCard(_ ref: DualTrackRecordingRef) -> some View {
        HStack {
            Label("通话录音 · \(ref.durationSeconds) 秒", systemImage: "waveform")
                .font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(theme.ink)
            Spacer()
            Button("删除记录", action: deleteRecording).buttonStyle(.link)
        }
        .padding(10).background(theme.raised, in: .rect(cornerRadius: 8))
    }

    private func deleteRecording() {
        store.commitRecordingDeletion()
        store.deleteCurrentRecording()
        guard let id = store.pendingDeletionRecording?.id else { return }
        Task { [store] in
            do { try await Task.sleep(for: .seconds(7)) } catch {
                // Cancellation must not shorten the undo window.
                return
            }
            if store.pendingDeletionRecording?.id == id { store.commitRecordingDeletion() }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: TurnMessage) -> some View {
        if message.role == .user {
            VStack(alignment: .trailing, spacing: 8) {
                if !message.text.isEmpty { Text(message.text).textSelection(.enabled) }
                ForEach(message.attachments) { attachment in AttachmentLabel(attachment: attachment) }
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
                    DisclosureGroup("思考过程") { MarkdownView(text: thinking).padding(.top, 4) }
                        .font(.caption).foregroundStyle(theme.ink2)
                }
                MarkdownView(text: message.text)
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func transcriptRow(_ entry: LiveTranscriptEntry) -> some View {
        switch entry.kind {
        case .model(let text, let interrupted):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("MiniCPM · 实时").font(.caption.weight(.semibold)).foregroundStyle(theme.jade)
                    if interrupted { Text("被你打断").font(.caption2).foregroundStyle(theme.amber) }
                }
                MarkdownView(text: text)
            }
        case .gap(let reason, let seconds):
            HStack(spacing: 8) {
                InstrumentHairline()
                Text("\(pauseLabel(reason)) · 暂停了 \(seconds) 秒").font(.caption).monospacedDigit()
                    .foregroundStyle(theme.ink2).fixedSize()
                InstrumentHairline()
            }
        case .userNote(let label, let text, let hasSnapshot):
            VStack(alignment: .trailing, spacing: 4) {
                Label(label, systemImage: hasSnapshot ? "photo" : "note.text").font(.caption2).foregroundStyle(theme.ink2)
                Text(text).font(.callout).foregroundStyle(theme.ink)
            }
            .padding(10).background(theme.userBubble, in: .rect(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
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

private struct LiveReadoutBar: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        if store.showsTechInfo, store.isLiveNonEnded || store.latestMetrics != nil || store.lastSummary != nil {
            let readout = [
                store.lastSummary?.firstAudioMs.map { "首音 \(InstrumentText.ms($0))" },
                store.latestMetrics?.rtf.map { "实时率 \(InstrumentText.rtf($0))" },
                (store.isLiveNonEnded ? store.footprint.helperBytes : nil).map { "Helper \(InstrumentText.gib($0))" }
            ].compactMap { $0 }.joined(separator: " · ")
            if !readout.isEmpty {
                Text(readout).font(.caption.monospaced()).monospacedDigit().foregroundStyle(theme.ink2)
            }
        }
    }
}
