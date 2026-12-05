import Charts
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

public struct DuplexInspectorView: View {
    @Environment(\.minicpmTheme) private var theme
    private let store: DuplexSessionStore
    private let onOpenPerformanceMonitor: (() -> Void)?
    private let onChooseVoiceFile: (() -> Void)?
    private let onResetDefaultVoice: (() -> Void)?

    public init(
        store: DuplexSessionStore,
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        onChooseVoiceFile: (() -> Void)? = nil,
        onResetDefaultVoice: (() -> Void)? = nil
    ) {
        self.store = store
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.onChooseVoiceFile = onChooseVoiceFile
        self.onResetDefaultVoice = onResetDefaultVoice
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                overview
                InstrumentSection(title: "阶段耗时") { waterfall }
                if let kv = store.latestKv {
                    InstrumentSection(title: "KV 上下文") { contextTape(kv) }
                }
                InstrumentSection(title: "会话节奏") { pace }
                if store.l1VisionStatus != nil || store.visionState != nil || store.latestMetrics?.visionSlices != nil {
                    InstrumentSection(title: "视觉与压力") { vision }
                }
                if store.capabilities.allows(.voiceCloning) {
                    InstrumentSection(title: "参考音色") { voice }
                }
                InstrumentSection(title: "运行参数") { InspectorTuningControls(store: store) }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(theme.ink).minicpmPaperBackground()
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("运行详情").font(.headline).accessibilityAddTraits(.isHeader)
            Label(store.selectedModel.displayName, systemImage: store.selectedModel.family.symbolName)
                .font(.callout.weight(.medium))
            Text(store.place == .local ? "这台设备" : (store.remoteURL.isEmpty ? "远程地址未设置" : "远程 · \(store.remoteURL)"))
                .font(.caption).foregroundStyle(theme.ink2)
            if store.runtime is SimulationRuntime {
                Text("模拟运行 · 推理样本非硬件实测").font(.caption).foregroundStyle(theme.ink2)
            }
            if store.footprint.appBytes != nil || store.footprint.helperBytes != nil {
                Text("进程足迹 · phys_footprint").font(.caption).foregroundStyle(theme.ink2)
                HStack(alignment: .top, spacing: 16) {
                    if let bytes = store.footprint.appBytes { footprint("App", bytes: bytes) }
                    if let bytes = store.footprint.helperBytes { footprint("Helper", bytes: bytes) }
                }
            }
            if let onOpenPerformanceMonitor {
                Button("打开性能监测窗 (⌥⌘P)", action: onOpenPerformanceMonitor)
                    .buttonStyle(.link).font(.caption)
            }
        }
    }

    private func footprint(_ process: String, bytes: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(process).foregroundStyle(theme.ink2)
            Text(InstrumentText.gib(bytes)).monospaced().monospacedDigit()
        }
        .font(.caption).accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var waterfall: some View {
        let live = liveStages
        let turn = turnStages
        if !live.isEmpty {
            Text("最近实时单元 · 分阶段实测").font(.caption).foregroundStyle(theme.ink2)
            InstrumentStackChart(title: "实时单元耗时", unit: "ms", segments: live)
        } else if !turn.isEmpty || store.latestTurnMetrics?.ttftMs != nil || store.latestTurnMetrics?.tokensPerSec != nil {
            Text("最近文字回合").font(.caption).foregroundStyle(theme.ink2)
            if !turn.isEmpty { InstrumentStackChart(title: "回合耗时", unit: "ms", segments: turn) }
            if let first = store.latestTurnMetrics?.ttftMs { reading("首字", InstrumentText.ms(first)) }
            if let rate = store.latestTurnMetrics?.tokensPerSec { reading("生成速率", InstrumentText.rate(rate)) }
        } else {
            Text("开始对话或实时会话后显示实测瀑布耗时").font(.caption).foregroundStyle(theme.ink2)
        }
    }

    private var liveStages: [InstrumentSegment] {
        guard let m = store.latestMetrics else { return [] }
        return [InstrumentSegment("APM", m.msApm, theme.chartViolet),
                InstrumentSegment("VPM", m.msVpm, theme.chartViolet.opacity(0.75)),
                InstrumentSegment("Prefill", m.msLlmPrefill, theme.chartBlue),
                InstrumentSegment("Decode", m.msLlmDecode, theme.jade),
                InstrumentSegment("TTS", m.msTts, theme.chartSage),
                InstrumentSegment("T2W Mel", m.msT2wMel, theme.amber),
                InstrumentSegment("Vocoder", m.msT2wVocoder, theme.chartSlate)].compactMap { $0 }
    }

    private var turnStages: [InstrumentSegment] {
        guard let m = store.latestTurnMetrics else { return [] }
        return [InstrumentSegment("视觉编码", m.visionEncodeMs, theme.chartViolet.opacity(0.75)),
                InstrumentSegment("Prefill", m.prefillMs, theme.chartBlue),
                InstrumentSegment("Decode", m.decodeMs, theme.jade)].compactMap { $0 }
    }

    private func contextTape(_ kv: LiveKvTelemetry) -> some View {
        let system = min(max(kv.systemPreserved, 0), max(kv.used, 0))
        let used = max(kv.used, 0)
        let remaining = max(kv.capacity, 0) - min(used, max(kv.capacity, 0))
        let segments = [InstrumentSegment("系统保留", Double(system), theme.chartSlate),
                        InstrumentSegment("对话历史", Double(used - system), theme.chartBlue),
                        InstrumentSegment("剩余容量", Double(remaining), theme.sunken)].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 7) {
            reading("已用 / 容量", "\(kv.used.formatted()) / \(kv.capacity.formatted())")
            InstrumentStackChart(title: "KV 上下文分配", unit: "token", segments: segments)
            if kv.droppedTurns > 0 { reading("滑窗移除轮数", kv.droppedTurns.formatted()) }
            if let units = kv.rolledBackUnits, units > 0 { reading("回滚单元", units.formatted()) }
            if let revision = kv.revision, revision > 0 { reading("修订号", revision.formatted()) }
        }
    }

    private var pace: some View {
        let history = store.telemetryHistory
        let recent = history.last { $0.rtf != nil || $0.tokensPerSec != nil }
        let hasLivePace = history.contains { $0.rtf != nil }
        let preferRTF = store.isLiveNonEnded ? (hasLivePace || recent == nil) : recent?.rtf != nil
        return TelemetryTimelineChart(history: history, metric: preferRTF ? .rtf : .throughput)
    }

    @ViewBuilder
    private var vision: some View {
        if let status = store.l1VisionStatus {
            reading("本地预览", status.isPreviewActive ? "开启" : "关闭", numeric: false)
            reading("模型实际收帧", status.isModelSeeingFrames ? "已确认收帧" : "未确认收帧", numeric: false)
        }
        if let state = store.visionState {
            let tier: String = switch state.effectiveTier {
            case .audioOnly: "仅音频"
            case .throttled: "降频"
            case .full: "完整视觉"
            }
            reading("生效档位", tier, numeric: false)
        }
        if let slices = store.latestMetrics?.visionSlices {
            reading("视觉切片", "\(slices) 块")
        }
        let pressure = store.visionState?.pressure ?? store.currentPressure
        reading("压力等级", pressure.instrumentLabel, numeric: false)
            .foregroundStyle(pressure.instrumentColor(theme))
    }

    @ViewBuilder
    private var voice: some View {
        reading("当前音色", store.voiceState?.displayName ?? "默认参考音色", numeric: false)
        if let ms = store.voiceState?.lastTransitionMs {
            reading("切换耗时", InstrumentText.ms(ms))
        }
        if onChooseVoiceFile != nil || (store.voiceState != nil && onResetDefaultVoice != nil) {
            HStack(spacing: 8) {
                if let onChooseVoiceFile {
                    Button("切换参考音色…", action: onChooseVoiceFile)
                }
                if store.voiceState != nil, let onResetDefaultVoice {
                    Button("恢复默认", action: onResetDefaultVoice)
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(!canSwitchVoice)
        }
        Text("免重载权重切换参考音色；实时会话期间不可切换")
            .font(.caption).foregroundStyle(theme.ink2)
    }

    private var canSwitchVoice: Bool {
        guard case .loaded = store.bundleState else { return false }
        return store.canReloadOrStartModel && !store.isGeneratingTurn
    }

    private func reading(_ label: String, _ value: String, numeric: Bool = true) -> some View {
        LabeledContent {
            Text(value).font(numeric ? .caption.monospaced() : .caption).monospacedDigit()
        } label: {
            Text(label).font(.caption).foregroundStyle(theme.ink2)
        }
    }
}
