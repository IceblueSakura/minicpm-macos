import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct WorkspaceReplayPresentation {
    let bridge: WorkspaceReplayBridge
    let progress: RecordingPlaybackProgress?
    let fallbackRecordingID: DualTrackRecordingRef.ID?
    let fallbackSamples: [WaveBarSample]
    let retainUserMic: Bool
    let retainModelVoice: Bool
    let retainSystemAudio: Bool

    init(
        bridge: WorkspaceReplayBridge,
        progress: RecordingPlaybackProgress?,
        fallbackRecordingID: DualTrackRecordingRef.ID?,
        fallbackSamples: [WaveBarSample],
        retainUserMic: Bool = true,
        retainModelVoice: Bool = true,
        retainSystemAudio: Bool = true
    ) {
        self.bridge = bridge
        self.progress = progress
        self.fallbackRecordingID = fallbackRecordingID
        self.fallbackSamples = fallbackSamples
        self.retainUserMic = retainUserMic
        self.retainModelVoice = retainModelVoice
        self.retainSystemAudio = retainSystemAudio
    }
}

/// Adaptive 3-track / 2-track / 1-track / text-only replay card honoring the three independent audio retention switches.
struct WorkspaceReplayCard: View {
    @Environment(\.minicpmTheme) private var theme
    let recording: DualTrackRecordingRef
    let conversationID: ConversationSummary.ID
    let replay: WorkspaceReplayPresentation
    let isLive: Bool
    let showsTechInfo: Bool
    let isSimulation: Bool

    private var active: RecordingPlaybackProgress? { replay.progress?.recordingID == recording.id ? replay.progress : nil }
    private var isPlaying: Bool { active?.isPlaying == true }
    private var duration: Double { active?.durationSeconds ?? Double(recording.durationSeconds) }

    private var retainedTrackLabels: [String] {
        var tracks: [String] = []
        if replay.retainUserMic { tracks.append("你") }
        if replay.retainModelVoice { tracks.append("Sideband") }
        if replay.retainSystemAudio { tracks.append("系统共听") }
        return tracks
    }

    private var headerTitle: String {
        let clock = workspaceClock(Double(recording.durationSeconds))
        switch retainedTrackLabels.count {
        case 3: return "三轨通话记录 · \(clock)"
        case 2: return "双轨通话记录 · \(clock)"
        case 1: return "单轨通话记录 · \(clock)"
        default: return "纯文字通话时间线 · \(clock)"
        }
    }

    private var subtitle: String {
        if retainedTrackLabels.isEmpty {
            return "按当前音频留存设置未保存任何音轨，仅保留转写时间线。"
        }
        return "已留存音轨：\(retainedTrackLabels.joined(separator: " · "))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(headerTitle, systemImage: retainedTrackLabels.isEmpty ? "text.alignleft" : "waveform")
                    .font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(theme.ink)
                Spacer(minLength: 6)
                if replay.retainUserMic {
                    transcriptionControl
                }
            }

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(theme.ink2)

            if case .unavailable(let reason) = recording.transcriptionState {
                Text(reason).font(.caption).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }

            if !retainedTrackLabels.isEmpty {
                HStack(spacing: 10) {
                    if let toggle = replay.bridge.toggleReplay {
                        Button { toggle(recording) } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(width: 12, height: 12)
                        }
                        .minicpmProminentPill()
                        .controlSize(.small)
                        .accessibilityLabel(isPlaying ? "暂停通话录音" : "播放通话录音")
                        .disabled(isLive)
                    }
                    WorkspaceReplayWaveform(
                        recording: recording,
                        replay: replay,
                        progress: active?.progress ?? 0,
                        duration: duration,
                        onSeek: seek
                    )
                    Text("\(workspaceClock(active?.elapsedSeconds ?? 0)) / \(workspaceClock(duration))")
                        .font(.caption.monospacedDigit()).foregroundStyle(theme.ink2).fixedSize()
                }
            }

            if let brief = technicalBrief {
                Text(brief).font(.caption2.monospaced()).monospacedDigit().foregroundStyle(theme.ink2)
                    .lineLimit(1).help(brief)
            }
        }
        .padding(12)
        .sidebandCard(cornerRadius: 10)
    }

    private var technicalBrief: String? {
        guard showsTechInfo, let summary = recording.summary else { return nil }
        let latency = summary.unitTotalP50Ms.map { "单元 P50 \(InstrumentText.ms($0))" }
            ?? summary.decisionP50Ms.map { "决策 P50 \(InstrumentText.ms($0))" }
        let metrics = [summary.firstAudioMs.map { "首音 \(InstrumentText.ms($0))" }, latency,
                       summary.kvPeakUsed.map { "KV 峰值 \($0.formatted())" },
                       summary.unitTotalP95Ms.map { "单元 P95 \(InstrumentText.ms($0))" },
                       summary.decisionP95Ms.map { "决策 P95 \(InstrumentText.ms($0))" },
                       summary.totalUnits.map { "实时单元 \($0.formatted())" },
                       summary.speakUnits.map { "回应单元 \($0.formatted())" },
                       summary.listenUnits.map { "倾听单元 \($0.formatted())" },
                       summary.listenWithTailUnits.map { "带尾音倾听 \($0.formatted())" },
                       summary.droppedTurns.map { "丢弃轮次 \($0.formatted())" }]
        var fields = Array(metrics.compactMap { $0 }.prefix(3))
        guard !fields.isEmpty else { return nil }
        if isSimulation { fields.insert("模拟", at: 0) }
        return fields.joined(separator: " · ")
    }

    private var seek: ((Double) -> Void)? {
        guard !isLive, let seek = replay.bridge.seekReplay else { return nil }
        return { seek(recording, $0, nil) }
    }

    @ViewBuilder private var transcriptionControl: some View {
        switch recording.transcriptionState {
        case .idle: transcriptionButton("转录我的语音")
        case .transcribing:
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text("转录中…").font(.caption).foregroundStyle(theme.ink2)
            }
        case .completed:
            Text("已转写").font(.caption).foregroundStyle(theme.ink2)
        case .unavailable:
            transcriptionButton("重试转录")
        }
    }

    private func transcriptionButton(_ title: String) -> some View {
        let isDisabled = isLive || replay.bridge.transcribeRecording == nil
        return Button(title) { replay.bridge.transcribeRecording?(conversationID, recording) }
            .buttonStyle(.plain).font(.caption).foregroundStyle(isDisabled ? theme.ink3 : theme.jade)
            .padding(.horizontal, 4).padding(.vertical, 2).minicpmHoverHighlight(cornerRadius: 5)
            .disabled(isDisabled)
    }
}

struct WorkspaceReplayWaveform: View {
    let recording: DualTrackRecordingRef
    let replay: WorkspaceReplayPresentation
    var progress: Double = 0
    var duration: Double? = nil
    var onSeek: ((Double) -> Void)? = nil
    @State private var loaded: [WaveBarSample] = []

    private var samples: [WaveBarSample] {
        let raw: [WaveBarSample]
        if let peaks = recording.waveformPeaks, !peaks.isEmpty {
            raw = peaks.map { .init(you: $0.you, model: $0.model, overlap: $0.overlap, frameTick: $0.frameTick) }
        } else if replay.fallbackRecordingID == recording.id, !replay.fallbackSamples.isEmpty {
            raw = replay.fallbackSamples
        } else {
            raw = loaded
        }
        return raw.map { sample in
            WaveBarSample(
                you: replay.retainUserMic ? sample.you : 0,
                model: replay.retainModelVoice ? sample.model : 0,
                overlap: (replay.retainUserMic && replay.retainModelVoice) ? sample.overlap : false,
                frameTick: sample.frameTick
            )
        }
    }

    var body: some View {
        DualTrackWaveformView(samples: samples, style: .replay(progress: progress), durationSeconds: duration, onSeek: onSeek)
            .task(id: recording.id) {
                loaded = []
                if samples.isEmpty, let load = replay.bridge.waveformSamples {
                    let result = await load(recording)
                    if !Task.isCancelled { loaded = result }
                }
            }
    }
}
