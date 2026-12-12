import Charts
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

/// Sub-sections shared with `PerformanceMonitorView` for the independent Diagnostics & Performance window (`⌥⌘P`).
struct InspectorWaterfallSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        let tech = store.isDeveloperMode
        let live = liveStages(technical: tech)
        let turn = turnStages(technical: tech)
        let hasTurnMetrics = !turn.isEmpty || store.latestTurnMetrics?.ttftMs != nil || store.latestTurnMetrics?.tokensPerSec != nil
        let preferTurn = store.lastTelemetrySource == .turn && hasTurnMetrics
        if preferTurn {
            turnSection(turn: turn, tech: tech)
        } else if !live.isEmpty {
            Text(tech ? LS("最近实时单元 · 分阶段实测") : LS("最近一次实时响应耗时")).font(.caption).foregroundStyle(theme.ink2)
            InstrumentStackChart(title: LS("实时耗时"), unit: "ms", segments: live)
        } else if hasTurnMetrics {
            turnSection(turn: turn, tech: tech)
        } else {
            Text(L("开始对话或实时通话后显示耗时详情")).font(.caption).foregroundStyle(theme.ink2)
        }
    }

    @ViewBuilder
    private func turnSection(turn: [InstrumentSegment], tech: Bool) -> some View {
        Text(L("最近文字回复")).font(.caption).foregroundStyle(theme.ink2)
        if !turn.isEmpty { InstrumentStackChart(title: LS("回复耗时"), unit: "ms", segments: turn) }
        if let first = store.latestTurnMetrics?.ttftMs { inspectorReading(LS("首字等待"), InstrumentText.ms(first), theme: theme) }
        if let rate = store.latestTurnMetrics?.tokensPerSec {
            inspectorReading(LS("生成速度"), tech ? InstrumentText.rate(rate) : LS("\(InstrumentText.number(rate, digits: 1)) 字/秒"), theme: theme)
        }
    }

    private func liveStages(technical: Bool) -> [InstrumentSegment] {
        guard let m = store.latestMetrics else { return [] }
        return [
            InstrumentSegment(technical ? "APM" : LS("听觉理解"), m.msApm, theme.chartViolet),
            InstrumentSegment(technical ? "VPM" : LS("画面理解"), m.msVpm, theme.chartViolet.opacity(0.75)),
            InstrumentSegment(technical ? "Prefill" : LS("上下文读取"), m.msLlmPrefill, theme.chartBlue),
            InstrumentSegment(technical ? "Decode" : LS("思考生成"), m.msLlmDecode, theme.jade),
            InstrumentSegment(technical ? "TTS" : LS("语音规划"), m.msTts, theme.chartSage),
            InstrumentSegment(technical ? "T2W Mel" : LS("声音生成"), m.msT2wMel, theme.amber),
            InstrumentSegment(technical ? "Vocoder" : LS("波形合成"), m.msT2wVocoder, theme.chartSlate)
        ].compactMap { $0 }
    }

    private func turnStages(technical: Bool) -> [InstrumentSegment] {
        guard let m = store.latestTurnMetrics else { return [] }
        return [
            InstrumentSegment(LS("图像理解"), m.visionEncodeMs, theme.chartViolet.opacity(0.75)),
            InstrumentSegment(technical ? "Prefill" : LS("理解提问"), m.prefillMs, theme.chartBlue),
            InstrumentSegment(technical ? "Decode" : LS("生成回答"), m.decodeMs, theme.jade)
        ].compactMap { $0 }
    }
}

struct InspectorSubsystemSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    static func hasVision(_ capabilities: Set<RuntimeCapability>) -> Bool {
        !capabilities.isDisjoint(with: [.visionStillFrame, .visionLiveStream, .turnBasedVisionDocs])
    }

    var body: some View {
        if Self.hasVision(store.selectedModel.capabilities) {
            inspectorReading(LS("视觉模块"), visionLabel, numeric: false, theme: theme)
        }
        if store.isModelLoaded {
            let limit = "n_ctx \(store.params.nCtx.formatted()) token"
            inspectorReading(LS("对话记忆上限"), store.pendingReloadRequired ? LS("\(limit) · 待重载") : limit, theme: theme)
            if let kv = store.latestKv {
                InspectorContextSection(kv: kv, isDeveloperMode: store.isDeveloperMode, isLive: store.isLiveNonEnded)
            }
        }
    }

    private var visionLabel: String {
        guard store.isModelLoaded else { return LS("未加载") }
        guard Self.hasVision(store.capabilities.effective) else { return LS("当前引擎不可用") }
        guard let state = store.visionState else {
            return store.capabilities.allows(.turnBasedVisionDocs) && !store.capabilities.allows(.liveVoice)
                ? LS("按需处理图片与文档") : LS("状态未报告")
        }
        guard state.visionLoaded else { return LS("音频模式（未载入视觉）") }
        switch state.effectiveTier {
        case .audioOnly: return LS("音频模式")
        case .throttled:
            return state.effectiveStride > 0 ? LS("节流看屏（每 \(state.effectiveStride.formatted()) 秒 1 帧）") : LS("节流看屏")
        case .full: return LS("全视觉就绪")
        }
    }
}

private struct InspectorContextSection: View {
    @Environment(\.minicpmTheme) private var theme
    let kv: LiveKvTelemetry
    let isDeveloperMode: Bool
    let isLive: Bool

    var body: some View {
        let system = min(max(kv.systemPreserved, 0), max(kv.used, 0))
        let used = max(kv.used, 0)
        let remaining = max(kv.capacity, 0) - min(used, max(kv.capacity, 0))
        let segments = [
            InstrumentSegment(LS("系统设定"), Double(system), theme.chartSlate),
            InstrumentSegment(LS("对话历史"), Double(used - system), theme.chartBlue),
            InstrumentSegment(LS("剩余空间"), Double(remaining), theme.sunken)
        ].compactMap { $0 }
        let pct = kv.capacity > 0 ? Int((Double(used) / Double(kv.capacity) * 100).rounded()) : 0
        VStack(alignment: .leading, spacing: 7) {
            inspectorReading(isLive ? LS("已用 / 总容量") : LS("最近已用 / 总容量"),
                             "\(kv.used.formatted()) / \(kv.capacity.formatted()) (\(pct)%)", theme: theme)
            InstrumentStackChart(title: isDeveloperMode ? LS("KV 上下文分配") : LS("对话记忆分配"),
                                 unit: isDeveloperMode ? "token" : LS("字数容量"), segments: segments)
            if kv.droppedTurns > 0 {
                Label(L("已丢弃 \(kv.droppedTurns.formatted()) 轮上下文"), systemImage: "exclamationmark.circle")
                    .font(.caption.monospacedDigit()).foregroundStyle(theme.amber)
            }
            if let units = kv.rolledBackUnits, units > 0 { inspectorReading(LS("打断回退"), units.formatted(), theme: theme) }
            if isDeveloperMode, let revision = kv.revision, revision > 0 { inspectorReading(LS("修订号"), revision.formatted(), theme: theme) }
        }
    }
}

struct InspectorVisionSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        if let status = store.l1VisionStatus {
            inspectorReading(LS("画面预览"), status.isPreviewActive ? LS("开启") : LS("关闭"), numeric: false, theme: theme)
            inspectorReading(LS("模型实际收看"), status.isModelSeeingFrames ? LS("已收到画面") : LS("未发送画面"), numeric: false, theme: theme)
        }
        if let slices = store.latestMetrics?.visionSlices {
            inspectorReading(store.isDeveloperMode ? LS("视觉切片") : LS("图片分块"), LS("\(slices) 块"), theme: theme)
        }
        let pressure = store.visionState?.pressure ?? store.currentPressure
        inspectorReading(LS("系统负载压力"), pressure.instrumentLabel, numeric: false, theme: theme)
            .foregroundStyle(pressure.instrumentColor(theme))
    }
}

private func inspectorReading(_ label: String, _ value: String, numeric: Bool = true, theme: MiniCPMThemePalette) -> some View {
    LabeledContent {
        Text(value).font(numeric ? .caption.monospaced() : .caption).monospacedDigit()
    } label: {
        Text(label).font(.caption).foregroundStyle(theme.ink2)
    }
}
