import Charts
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

private enum PerformanceTimelineMode { case pace, memory }

/// Content for the app shell's on-demand performance window.
public struct PerformanceMonitorView: View {
    @Environment(\.minicpmTheme) private var theme
    @State private var timelineMode = PerformanceTimelineMode.pace
    @State private var isUnloading = false
    @State private var failure: String?
    private let store: DuplexSessionStore

    public init(store: DuplexSessionStore) { self.store = store }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                topStrip
                InstrumentSection(title: "设备内存估算") { PerformanceMemoryMapSection(store: store) }
                InstrumentSection(title: "运行速度与内存趋势") {
                    PerformanceTimelineSection(store: store, timelineMode: $timelineMode)
                }
                InstrumentSection(title: store.runtime is SimulationRuntime ? "各模型模拟对比" : "各模型实测对比") {
                    PerformanceBenchmarkSection(store: store)
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 560, minHeight: 400)
        .background(theme.surface).foregroundStyle(theme.ink)
        .onAppear { store.refreshAppFootprint() }
    }

    private var topStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("性能监测").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                let pressure = store.currentPressure
                Label("系统负载：\(pressure.instrumentLabel)", systemImage: "circle.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(pressure.instrumentColor(theme))
                Button(isUnloading ? "正在释放…" : "释放模型内存", action: unload)
                    .buttonStyle(.bordered)
                    .foregroundStyle(canUnload ? theme.ink : theme.ink2)
                    .tint(canUnload ? nil : .secondary)
                    .disabled(!canUnload)
            }
            HStack(spacing: 12) {
                Text(store.hardwareProfile.compactDescription(includesUnifiedMemoryLabel: true))
                    .font(.caption.monospaced()).monospacedDigit().foregroundStyle(theme.ink2)
                SimulationMemoryPicker(store: store, actualLabel: "本机实际").frame(maxWidth: 200, alignment: .leading)
            }
            if store.runtime is SimulationRuntime {
                Text("模拟运行 · 样本与数值非真实硬件测量").font(.caption).foregroundStyle(theme.ink2)
            }
            if let failure { Text(failure).font(.callout).foregroundStyle(theme.ink2) }
        }
    }

    private var canUnload: Bool {
        !isUnloading && store.canModifyLoadedModel
    }

    private func unload() {
        isUnloading = true
        failure = nil
        Task {
            defer { isUnloading = false }
            do { try await store.unloadModel() } catch { failure = error.localizedDescription }
        }
    }
}

private struct PerformanceMemoryMapSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        let fit = store.memoryFit(for: store.selectedModel)
        let memory = fit.breakdown
        let tech = store.showsTechInfo
        let overflowsBudget = fit.estimatedTotalBytes > memory.safeBudgetBytes
        let limitLabel = memory.isSimulatedCap ? "模拟上限" : "物理上限"
        let segments = [
            segment("权重内存", memory.weightsBytes, theme.jade),
            segment(tech ? "KV Cache" : "对话记忆", memory.kvCacheBytes, theme.chartBlue),
            memory.multimodalEncodersBytes == 0 ? nil : segment(tech ? "多模态编码器" : "视觉/语音组件", memory.multimodalEncodersBytes, theme.chartViolet),
            segment(tech ? "App 外壳" : "应用界面", memory.appShellBytes, theme.chartSage),
            overflowsBudget ? nil : segment("安全余量", memory.freeHeadroomBytes, theme.sunken),
            overflowsBudget ? nil : segment("系统保留", memory.systemOtherBytes, theme.chartSlate)
        ].compactMap { $0 }
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(store.selectedModel.displayName).font(.callout.weight(.medium))
                MemoryFitBadge(fit: fit)
                Spacer()
                Text(memory.isSimulatedCap ? "模拟上限 \(InstrumentText.gib(memory.totalBytes))" : "物理内存 \(InstrumentText.gib(memory.totalBytes))")
                    .font(.caption.monospaced()).monospacedDigit()
            }
            InstrumentStackChart(
                title: "内存估算分配",
                unit: "GiB",
                segments: segments,
                safeBudget: InstrumentText.inGiB(memory.safeBudgetBytes),
                physicalLimit: InstrumentText.inGiB(memory.totalBytes)
            )
            Text("虚线 = 安全上限 \(InstrumentText.gib(memory.safeBudgetBytes)) · 红线 = \(limitLabel) \(InstrumentText.gib(memory.totalBytes)) · 此处为估算占用")
                .font(.caption).monospacedDigit().foregroundStyle(theme.ink2)
            if overflowsBudget {
                Text("预计所需内存已超出安全上限。\(fit.summaryText)").font(.caption).foregroundStyle(theme.cinnabar)
            }
            if store.footprint.appBytes != nil || store.footprint.helperBytes != nil {
                measuredFootprintStrip(tech: tech)
            }
        }
    }

    @ViewBuilder
    private func measuredFootprintStrip(tech: Bool) -> some View {
        let app = store.footprint.appBytes
        let helper = store.footprint.helperBytes
        let isSimulation = store.runtime is SimulationRuntime
        HStack(spacing: 14) {
            Text(InstrumentText.processFootprintTitle(isSimulation: isSimulation, showsTechInfo: tech)).foregroundStyle(theme.ink2)
            if let app {
                let label = tech ? "App" : "界面"
                Text("\(isSimulation ? "\(label) 实测" : label) \(InstrumentText.memory(app))")
            }
            if let helper {
                let label = tech ? "Helper" : "引擎"
                Text("\(isSimulation ? "\(label) 模拟" : label) \(InstrumentText.memory(helper))")
            }
            if !isSimulation, let app, let helper { Text("合计 \(InstrumentText.memory(app + helper))") }
        }
        .font(.caption.monospaced()).monospacedDigit()
    }

    private func segment(_ label: String, _ bytes: UInt64, _ color: Color) -> InstrumentSegment? {
        InstrumentSegment(label, InstrumentText.inGiB(bytes), color)
    }
}

private struct PerformanceTimelineSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore
    @Binding var timelineMode: PerformanceTimelineMode

    var body: some View {
        let tech = store.showsTechInfo
        VStack(alignment: .leading, spacing: 12) {
            Picker("时序指标", selection: $timelineMode) {
                Text(tech ? "生成速率 / RTF" : "响应速度").tag(PerformanceTimelineMode.pace)
                Text("内存占用").tag(PerformanceTimelineMode.memory)
            }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 280, alignment: .leading)
            switch timelineMode {
            case .pace:
                TelemetryTimelineChart(history: store.telemetryHistory, metric: .throughput, showsTechInfo: tech, showsPressure: true)
                TelemetryTimelineChart(history: store.telemetryHistory, metric: .rtf, showsTechInfo: tech, showsPressure: true)
            case .memory:
                TelemetryTimelineChart(history: store.telemetryHistory, metric: .memory, showsTechInfo: tech, showsPressure: true, height: 145)
            }
            if store.telemetryHistory.contains(where: { $0.pressure != .nominal }) {
                HStack(spacing: 14) {
                    ForEach([PressureLevel.fair, .serious, .critical]) { level in
                        Label(level.instrumentLabel, systemImage: "line.diagonal")
                            .foregroundStyle(level.instrumentColor(theme))
                    }
                }
                .font(.caption2)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("压力标记：升高、严重、临界")
            }
        }
    }
}

private struct PerformanceBenchmarkSection: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        let records = benchmarkRecords
        if records.isEmpty {
            Text("完成文字对话或实时通话后显示对比数据。")
                .font(.caption).foregroundStyle(theme.ink2)
        } else {
            let tech = store.showsTechInfo
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    Text("模型"); Text("用途"); Text("首字 · 首音"); Text(tech ? "速度 · RTF" : "速度 · 实时倍数"); Text("峰值内存")
                }
                .fontWeight(.medium).foregroundStyle(theme.ink2).accessibilityAddTraits(.isHeader)
                ForEach(records) { record in
                    InstrumentHairline().gridCellUnsizedAxes(.horizontal)
                    GridRow(alignment: .firstTextBaseline) {
                        Text(record.modelName).fontWeight(.medium)
                        Text(record.family.roleTitle).foregroundStyle(theme.ink2)
                        pair(record.ttftMs.map(InstrumentText.ms), record.firstAudioMs.map(InstrumentText.ms))
                        pair(record.tokensPerSec.map { tech ? InstrumentText.rate($0) : "\(InstrumentText.number($0, digits: 1)) 字/秒" },
                             record.rtf.map(InstrumentText.rtf))
                        Text(record.peakMemoryBytes.map(InstrumentText.gib) ?? "—").monospaced().monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption)
        }
    }

    private var benchmarkRecords: [ModelBenchmarkRecord] {
        let order = Dictionary(uniqueKeysWithValues: store.availableModels.enumerated().map { ($0.element.id, $0.offset) })
        return store.benchmarks.values.sorted {
            (order[$0.modelID] ?? Int.max, $0.modelName, $0.modelID) < (order[$1.modelID] ?? Int.max, $1.modelName, $1.modelID)
        }
    }

    private func pair(_ first: String?, _ second: String?) -> some View {
        Text("\(first ?? "—") · \(second ?? "—")").monospaced().monospacedDigit()
    }
}
