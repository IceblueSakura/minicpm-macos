import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// Main Conversation Window workspace: paper surface, model import state, streaming transcript,
/// L5 pause gaps, dual-track replay card, unified bottom bar, and 4-layer Inspector view.
public struct LiveWorkspaceView: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable private var store: DuplexSessionStore
    private let onChooseModelDirectory: () -> Void
    private let onToggleCompanionHUD: () -> Void

    public init(
        store: DuplexSessionStore,
        onChooseModelDirectory: @escaping () -> Void,
        onToggleCompanionHUD: @escaping () -> Void
    ) {
        self.store = store
        self.onChooseModelDirectory = onChooseModelDirectory
        self.onToggleCompanionHUD = onToggleCompanionHUD
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    modelStatusHero
                    if let recording = store.lastRecording, !store.isLiveNonEnded {
                        replaySummaryCard(recording)
                    }
                    ForEach(store.transcript) { entry in
                        transcriptRow(entry)
                    }
                    if store.showsTechInfo, let summary = oneLineSummary {
                        Text(summary)
                            .font(.caption.monospaced())
                            .foregroundStyle(theme.ink3)
                    }
                }
                .padding(24)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .minicpmPaperBackground()

            unifiedBottomBar
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .minicpmPaperBackground()
        }
    }

    @ViewBuilder
    private var modelStatusHero: some View {
        switch store.bundleState {
        case .unloaded, .failed:
            VStack(spacing: 12) {
                BrandMark().frame(width: 44, height: 44)
                Text("选择本机模型目录").font(.title3.weight(.semibold)).foregroundStyle(theme.ink)
                if case .failed(let reason) = store.bundleState {
                    Text(reason).font(.callout).foregroundStyle(theme.cinnabar)
                } else {
                    Text("只读授权本机模型文件，内容只在这台设备上处理。").font(.callout).foregroundStyle(theme.ink2)
                }
                Button("选择模型目录…", action: onChooseModelDirectory)
                    .font(.callout.weight(.semibold))
                    .minicpmProminentPill()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)

        case .loading(let stage, let progress):
            VStack(spacing: 10) {
                ProgressView(value: progress)
                    .frame(maxWidth: 260)
                Text("正在载入本机模型（\(stage)）…")
                    .font(.callout)
                    .foregroundStyle(theme.ink2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)

        case .quarantined(let reason, let waiting):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(theme.amber)
                Text(waiting ? "本机推理进程正在回收（\(reason)）…" : "本机推理进程已退出，请重新导入模型。")
                    .font(.callout)
                    .foregroundStyle(theme.ink2)
                if !waiting {
                    Button("重新导入模型…", action: onChooseModelDirectory)
                        .font(.callout.weight(.semibold))
                        .minicpmProminentPill()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)

        case .loaded(let modelName, _):
            if store.transcript.isEmpty && !store.isLiveNonEnded {
                VStack(spacing: 10) {
                    BrandMark().frame(width: 44, height: 44)
                    Text(store.isTemporary ? "这段对话不会留下" : "想一起做点什么？")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(theme.ink)
                    Text("\(modelName) 已常驻就绪 · 本机处理")
                        .font(.footnote)
                        .foregroundStyle(theme.ink2)
                    HStack(spacing: 10) {
                        Button("开始实时通话") {
                            Task { try? await store.startLiveSession() }
                        }
                        .font(.callout.weight(.semibold))
                        .minicpmProminentPill()

                        Button("弹出桌面伴侣", systemImage: "macwindow.on.rectangle", action: onToggleCompanionHUD)
                            .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            }

        case .unloading:
            ProgressView("正在释放模型内存…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
    }

    private var oneLineSummary: String? {
        var parts: [String] = []
        if let firstMs = store.lastSummary?.firstAudioMs {
            parts.append("首音 \((firstMs / 1000).formatted(.number.precision(.fractionLength(1)))) s")
        }
        if let rtf = store.latestMetrics?.rtf {
            parts.append("实时 \(rtf.formatted(.number.precision(.fractionLength(2))))x")
        }
        if let helperBytes = store.footprint.helperBytes {
            let gb = Double(helperBytes) / 1_073_741_824
            parts.append("内存 \(gb.formatted(.number.precision(.fractionLength(1)))) GB")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func replaySummaryCard(_ ref: DualTrackRecordingRef) -> some View {
        HStack {
            Label("双轨通话记录 · \(ref.durationSeconds) 秒", systemImage: "waveform")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(theme.ink)
            Spacer()
            Button("删除记录", role: .destructive) { store.deleteCurrentRecording() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(12)
        .background(theme.raised, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.line, lineWidth: 1))
    }

    @ViewBuilder
    private func transcriptRow(_ entry: LiveTranscriptEntry) -> some View {
        switch entry.kind {
        case .model(let text, let interrupted):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("MiniCPM").font(.caption.weight(.semibold)).foregroundStyle(theme.jade)
                    if interrupted {
                        Text("被你打断").font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(theme.amberSoft, in: .capsule).foregroundStyle(theme.amber)
                    }
                }
                MarkdownView(text: text)
            }
        case .gap(let reason, let seconds):
            HStack(spacing: 8) {
                Rectangle().fill(theme.line).frame(height: 1)
                Text("\(reason.rawValue) · 暂停了 \(seconds) 秒").font(.caption).foregroundStyle(theme.ink3).fixedSize()
                Rectangle().fill(theme.line).frame(height: 1)
            }
        case .userNote(let label, let text, _):
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(label).font(.caption2).foregroundStyle(theme.ink3)
                    Text(text).font(.callout).foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(theme.userBubble, in: .rect(cornerRadius: 14))
            }
        }
    }

    @ViewBuilder
    private var unifiedBottomBar: some View {
        if store.isLiveNonEnded {
            HStack(spacing: 8) {
                Button("停下回应") { Task { try? await store.interruptResponse() } }.buttonStyle(.bordered)
                Button(store.forceListen ? "取消先听我说" : "先听我说") {
                    Task { try? await store.setForceListen(!store.forceListen) }
                }.buttonStyle(.bordered)
                Button(store.micOn ? "静音麦" : "取消静音") { store.setMicMuted(store.micOn) }.buttonStyle(.bordered)
                Spacer()
                Button("结束会话") { Task { await store.endLiveSession() } }
                    .font(.callout.weight(.semibold))
                    .minicpmProminentPill(background: theme.cinnabar, foreground: theme.onCinnabar)
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .overlay {
                if store.isActivelyCapturing {
                    RoundedRectangle(cornerRadius: 18).strokeBorder(theme.cinnabar.opacity(0.6), lineWidth: 1.25).allowsHitTesting(false)
                }
            }
        } else if case .loaded = store.bundleState {
            HStack {
                Text("权重已常驻，随时开启下一轮实时会话。")
                    .font(.footnote)
                    .foregroundStyle(theme.ink3)
                Spacer()
                Button("开始实时") { Task { try? await store.startLiveSession() } }
                    .font(.callout.weight(.semibold))
                    .minicpmProminentPill()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
        }
    }
}

/// Right Inspector showing Layer 2–4 duplex measurements & effect-boundary tuning controls.
public struct DuplexInspectorView: View {
    @Environment(\.minicpmTheme) private var theme
    @Bindable private var store: DuplexSessionStore

    public init(store: DuplexSessionStore) {
        self.store = store
    }

    public var body: some View {
        Form {
            Section("运行详情") {
                LabeledContent("运行位置", value: store.place == .local ? "这台设备" : store.remoteURL)
                if store.showsTechInfo {
                    if let kv = store.latestKv {
                        LabeledContent("上下文水位", value: "\(kv.used) / \(kv.capacity)（滑窗 \(kv.droppedTurns) 轮）")
                    }
                    if let bytes = store.footprint.helperBytes {
                        LabeledContent("推理进程内存", value: "\((Double(bytes) / 1_073_741_824).formatted(.number.precision(.fractionLength(2)))) GB")
                    }
                    if let rtf = store.latestMetrics?.rtf {
                        LabeledContent("实时率", value: "\(rtf.formatted(.number.precision(.fractionLength(2))))x")
                    }
                }
            }
            Section("参数（按生效边界）") {
                VStack(alignment: .leading) {
                    HStack {
                        Text("开口倾向")
                        Spacer()
                        Text("实时生效").font(.caption2).foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.params.listenProbScale },
                            set: { val in Task { await store.updateListenProbScale(val) } }
                        ),
                        in: 0.5...2.0,
                        step: 0.1
                    )
                }
                Picker("记忆长度（需重载）", selection: Binding(get: { store.params.nCtx }, set: { store.updateContextLength($0) })) {
                    Text("2K").tag(2048)
                    Text("4K").tag(4096)
                    Text("8K").tag(8192)
                }
                if store.pendingReloadRequired {
                    Text("记忆长度改动将在重新载入模型后生效。").font(.caption).foregroundStyle(theme.amber)
                }
            }
        }
        .formStyle(.grouped)
    }
}
