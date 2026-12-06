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
    private let onReloadModel: (() -> Void)?

    public init(
        store: DuplexSessionStore,
        onOpenPerformanceMonitor: (() -> Void)? = nil,
        onChooseVoiceFile: (() -> Void)? = nil,
        onResetDefaultVoice: (() -> Void)? = nil,
        onReloadModel: (() -> Void)? = nil
    ) {
        self.store = store
        self.onOpenPerformanceMonitor = onOpenPerformanceMonitor
        self.onChooseVoiceFile = onChooseVoiceFile
        self.onResetDefaultVoice = onResetDefaultVoice
        self.onReloadModel = onReloadModel
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InspectorOverviewSection(store: store, onOpenPerformanceMonitor: onOpenPerformanceMonitor)
                if store.isModelLoaded || InspectorSubsystemSection.hasVision(store.selectedModel.capabilities) {
                    InstrumentSection(title: "端侧子模块") { InspectorSubsystemSection(store: store) }
                }
                InstrumentSection(title: "阶段耗时") { InspectorWaterfallSection(store: store) }
                InstrumentSection(title: "会话节奏") { InspectorPaceSection(store: store) }
                if store.l1VisionStatus != nil || store.visionState != nil || store.latestMetrics?.visionSlices != nil {
                    InstrumentSection(title: "视觉与压力") { InspectorVisionSection(store: store) }
                }
                if store.capabilities.allows(.voiceCloning) {
                    InstrumentSection(title: "参考音色") {
                        InspectorVoiceSection(store: store, onChooseVoiceFile: onChooseVoiceFile,
                                              onResetDefaultVoice: onResetDefaultVoice)
                    }
                }
                InstrumentSection(title: "运行参数") { InspectorTuningControls(store: store, onReloadModel: onReloadModel) }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(theme.ink).minicpmPaperBackground()
        .onAppear { store.refreshAppFootprint() }
    }
}

private struct InspectorOverviewSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let onOpenPerformanceMonitor: (() -> Void)?

    var body: some View {
        let isSimulation = store.runtime is SimulationRuntime
        VStack(alignment: .leading, spacing: 8) {
            Text("运行详情").font(.headline).accessibilityAddTraits(.isHeader)
            Text(store.hardwareProfile.compactDescription())
                .font(.caption.monospacedDigit()).foregroundStyle(theme.ink2)
            Label(store.selectedModel.displayName, systemImage: store.selectedModel.family.symbolName)
                .font(.callout.weight(.medium))
            Text(store.place == .local ? "这台设备" : (store.remoteURL.isEmpty ? "远程地址未设置" : "远程 · \(store.remoteURL)"))
                .font(.caption).foregroundStyle(theme.ink2)
            if isSimulation {
                Text("模拟运行 · 非真实硬件测量").font(.caption).foregroundStyle(theme.ink2)
            }
            if store.footprint.appBytes != nil || store.footprint.helperBytes != nil {
                Text(InstrumentText.processFootprintTitle(isSimulation: isSimulation, showsTechInfo: store.showsTechInfo))
                    .font(.caption).foregroundStyle(theme.ink2)
                HStack(alignment: .top, spacing: 16) {
                    if let bytes = store.footprint.appBytes {
                        let label = store.showsTechInfo ? "App" : "界面"
                        footprint(isSimulation ? "\(label) 实测" : label, bytes: bytes)
                    }
                    if let bytes = store.footprint.helperBytes {
                        let label = store.showsTechInfo ? "Helper" : "引擎"
                        footprint(isSimulation ? "\(label) 模拟" : label, bytes: bytes)
                    }
                }
            }
            if let onOpenPerformanceMonitor {
                Button("打开性能监测窗 (⌥⌘P)", action: onOpenPerformanceMonitor)
                    .minicpmTextAction(theme.jade).font(.caption)
            }
        }
    }

    private func footprint(_ process: String, bytes: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(process).foregroundStyle(theme.ink2)
            Text(InstrumentText.memory(bytes)).monospaced().monospacedDigit()
        }
        .font(.caption).accessibilityElement(children: .combine)
    }
}

private struct InspectorWaterfallSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        let tech = store.showsTechInfo
        let live = liveStages(technical: tech)
        let turn = turnStages(technical: tech)
        let hasTurnMetrics = !turn.isEmpty || store.latestTurnMetrics?.ttftMs != nil || store.latestTurnMetrics?.tokensPerSec != nil
        let preferTurn = store.lastTelemetrySource == .turn && hasTurnMetrics
        if preferTurn {
            turnSection(turn: turn, tech: tech)
        } else if !live.isEmpty {
            Text(tech ? "最近实时单元 · 分阶段实测" : "最近一次实时响应耗时").font(.caption).foregroundStyle(theme.ink2)
            InstrumentStackChart(title: "实时耗时", unit: "ms", segments: live)
        } else if hasTurnMetrics {
            turnSection(turn: turn, tech: tech)
        } else {
            Text("开始对话或实时通话后显示耗时详情").font(.caption).foregroundStyle(theme.ink2)
        }
    }

    @ViewBuilder
    private func turnSection(turn: [InstrumentSegment], tech: Bool) -> some View {
        Text("最近文字回复").font(.caption).foregroundStyle(theme.ink2)
        if !turn.isEmpty { InstrumentStackChart(title: "回复耗时", unit: "ms", segments: turn) }
        if let first = store.latestTurnMetrics?.ttftMs { inspectorReading("首字等待", InstrumentText.ms(first), theme: theme) }
        if let rate = store.latestTurnMetrics?.tokensPerSec {
            inspectorReading("生成速度", tech ? InstrumentText.rate(rate) : "\(InstrumentText.number(rate, digits: 1)) 字/秒", theme: theme)
        }
    }

    private func liveStages(technical: Bool) -> [InstrumentSegment] {
        guard let m = store.latestMetrics else { return [] }
        return [
            InstrumentSegment(technical ? "APM" : "听觉理解", m.msApm, theme.chartViolet),
            InstrumentSegment(technical ? "VPM" : "画面理解", m.msVpm, theme.chartViolet.opacity(0.75)),
            InstrumentSegment(technical ? "Prefill" : "上下文读取", m.msLlmPrefill, theme.chartBlue),
            InstrumentSegment(technical ? "Decode" : "思考生成", m.msLlmDecode, theme.jade),
            InstrumentSegment(technical ? "TTS" : "语音规划", m.msTts, theme.chartSage),
            InstrumentSegment(technical ? "T2W Mel" : "声音生成", m.msT2wMel, theme.amber),
            InstrumentSegment(technical ? "Vocoder" : "波形合成", m.msT2wVocoder, theme.chartSlate)
        ].compactMap { $0 }
    }

    private func turnStages(technical: Bool) -> [InstrumentSegment] {
        guard let m = store.latestTurnMetrics else { return [] }
        return [
            InstrumentSegment("图像理解", m.visionEncodeMs, theme.chartViolet.opacity(0.75)),
            InstrumentSegment(technical ? "Prefill" : "理解提问", m.prefillMs, theme.chartBlue),
            InstrumentSegment(technical ? "Decode" : "生成回答", m.decodeMs, theme.jade)
        ].compactMap { $0 }
    }
}

private struct InspectorSubsystemSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    static func hasVision(_ capabilities: Set<RuntimeCapability>) -> Bool {
        !capabilities.isDisjoint(with: [.visionStillFrame, .visionLiveStream, .turnBasedVisionDocs])
    }

    var body: some View {
        if Self.hasVision(store.selectedModel.capabilities) {
            inspectorReading("视觉模块", visionLabel, numeric: false, theme: theme)
        }
        if store.isModelLoaded {
            let limit = "n_ctx \(store.params.nCtx.formatted()) token"
            inspectorReading("对话记忆上限", store.pendingReloadRequired ? "\(limit) · 待重载" : limit, theme: theme)
            if let kv = store.latestKv {
                InspectorContextSection(kv: kv, showsTechInfo: store.showsTechInfo, isLive: store.isLiveNonEnded)
            }
        }
    }

    private var visionLabel: String {
        guard store.isModelLoaded else { return "未加载" }
        guard Self.hasVision(store.capabilities.effective) else { return "当前引擎不可用" }
        guard let state = store.visionState else {
            return store.capabilities.allows(.turnBasedVisionDocs) && !store.capabilities.allows(.liveVoice)
                ? "按需处理图片与文档" : "状态未报告"
        }
        guard state.visionLoaded else { return "音频模式（未载入视觉）" }
        switch state.effectiveTier {
        case .audioOnly: return "音频模式"
        case .throttled:
            return state.effectiveStride > 0 ? "节流看屏（每 \(state.effectiveStride.formatted()) 秒 1 帧）" : "节流看屏"
        case .full: return "全视觉就绪"
        }
    }
}

private struct InspectorContextSection: View {
    @Environment(\.minicpmTheme) private var theme
    let kv: LiveKvTelemetry
    let showsTechInfo: Bool
    let isLive: Bool

    var body: some View {
        let system = min(max(kv.systemPreserved, 0), max(kv.used, 0))
        let used = max(kv.used, 0)
        let remaining = max(kv.capacity, 0) - min(used, max(kv.capacity, 0))
        let segments = [
            InstrumentSegment("系统设定", Double(system), theme.chartSlate),
            InstrumentSegment("对话历史", Double(used - system), theme.chartBlue),
            InstrumentSegment("剩余空间", Double(remaining), theme.sunken)
        ].compactMap { $0 }
        let pct = kv.capacity > 0 ? Int((Double(used) / Double(kv.capacity) * 100).rounded()) : 0
        VStack(alignment: .leading, spacing: 7) {
            inspectorReading(isLive ? "已用 / 总容量" : "最近已用 / 总容量",
                             "\(kv.used.formatted()) / \(kv.capacity.formatted()) (\(pct)%)", theme: theme)
            InstrumentStackChart(title: showsTechInfo ? "KV 上下文分配" : "对话记忆分配",
                                 unit: showsTechInfo ? "token" : "记忆槽位", segments: segments)
            if kv.droppedTurns > 0 {
                Label("已丢弃 \(kv.droppedTurns.formatted()) 轮上下文", systemImage: "exclamationmark.circle")
                    .font(.caption.monospacedDigit()).foregroundStyle(theme.amber)
            }
            if let units = kv.rolledBackUnits, units > 0 { inspectorReading("打断回退", units.formatted(), theme: theme) }
            if showsTechInfo, let revision = kv.revision, revision > 0 { inspectorReading("修订号", revision.formatted(), theme: theme) }
        }
    }
}

private struct InspectorPaceSection: View {
    let store: DuplexSessionStore

    var body: some View {
        let history = store.telemetryHistory
        let recent = history.last { $0.rtf != nil || $0.tokensPerSec != nil }
        let hasLivePace = history.contains { $0.rtf != nil }
        let preferRTF = store.isLiveNonEnded ? (hasLivePace || recent == nil) : recent?.rtf != nil
        TelemetryTimelineChart(history: history, metric: preferRTF ? .rtf : .throughput, showsTechInfo: store.showsTechInfo)
    }
}

private struct InspectorVisionSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        if let status = store.l1VisionStatus {
            inspectorReading("本地画面预览", status.isPreviewActive ? "开启" : "关闭", numeric: false, theme: theme)
            inspectorReading("模型实际收看", status.isModelSeeingFrames ? "已收到画面" : "未发送画面", numeric: false, theme: theme)
        }
        if let slices = store.latestMetrics?.visionSlices {
            inspectorReading(store.showsTechInfo ? "视觉切片" : "图片分块", "\(slices) 块", theme: theme)
        }
        let pressure = store.visionState?.pressure ?? store.currentPressure
        inspectorReading("系统负载压力", pressure.instrumentLabel, numeric: false, theme: theme)
            .foregroundStyle(pressure.instrumentColor(theme))
    }
}

private struct InspectorVoiceSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    let onChooseVoiceFile: (() -> Void)?
    let onResetDefaultVoice: (() -> Void)?

    var body: some View {
        let currentName = store.voiceState?.displayName ?? "默认参考音色"
        let hasCustomVoice = store.voiceState != nil && currentName != "默认参考音色"
        inspectorReading("当前音色", currentName, numeric: false, theme: theme)
        if let ms = store.voiceState?.lastTransitionMs {
            inspectorReading("切换耗时", InstrumentText.ms(ms), theme: theme)
        }
        if onChooseVoiceFile != nil || (hasCustomVoice && onResetDefaultVoice != nil) {
            HStack(spacing: 8) {
                if let onChooseVoiceFile {
                    Button("更换音色…", action: onChooseVoiceFile)
                }
                if hasCustomVoice, let onResetDefaultVoice {
                    Button("恢复默认", action: onResetDefaultVoice)
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(!store.canModifyLoadedModel)
        }
        Text("更换音色无需重新加载模型；实时通话期间不可更改")
            .font(.caption).foregroundStyle(theme.ink2)
    }
}

private func inspectorReading(_ label: String, _ value: String, numeric: Bool = true, theme: MiniCPMThemePalette) -> some View {
    LabeledContent {
        Text(value).font(numeric ? .caption.monospaced() : .caption).monospacedDigit()
    } label: {
        Text(label).font(.caption).foregroundStyle(theme.ink2)
    }
}
