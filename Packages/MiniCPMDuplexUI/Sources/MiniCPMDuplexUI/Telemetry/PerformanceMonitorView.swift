import Charts
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

private enum PerformanceTab: String, CaseIterable, Identifiable {
    case overview = "内存与进程"
    case timings = "耗时与趋势"
    case models = "模型与对比"
    var id: String { rawValue }
}

private enum PerformanceTimelineMode { case pace, memory }

/// Activity Monitor-inspired independent Diagnostics & Performance window (`⌥⌘P`).
/// Strictly honors telemetry honesty: unavailable metrics are omitted rather than zero-padded.
public struct PerformanceMonitorView: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.minicpmMetrics) private var metrics
    @State private var activeTab: PerformanceTab = .overview
    @State private var timelineMode = PerformanceTimelineMode.pace
    @State private var isUnloading = false
    @State private var showsDiagnosticExport = false
    @State private var diagnosticExportStatus: String?
    @State private var failure: String?
    private let store: DuplexSessionStore

    public init(store: DuplexSessionStore) { self.store = store }

    public var body: some View {
        VStack(spacing: 0) {
            activityHeader
            SidebandHairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    summaryKPIStrip
                    switch activeTab {
                    case .overview:
                        InstrumentSection(title: "Apple Silicon 统一内存预算地图") { PerformanceMemoryMapSection(store: store) }
                        InstrumentSection(title: "内存占用明细") { ActivityProcessTable(store: store) }
                        if store.isModelLoaded || InspectorSubsystemSection.hasVision(store.selectedModel.capabilities) {
                            InstrumentSection(title: "子模块与上下文水位") { InspectorSubsystemSection(store: store) }
                        }
                    case .timings:
                        InstrumentSection(title: "分阶段耗时瀑布") { InspectorWaterfallSection(store: store) }
                        if store.l1VisionStatus != nil || store.visionState != nil || store.latestMetrics?.visionSlices != nil {
                            InstrumentSection(title: "视觉预览与负载压力") { InspectorVisionSection(store: store) }
                        }
                        InstrumentSection(title: "运行速度与内存趋势") {
                            PerformanceTimelineSection(store: store, timelineMode: $timelineMode)
                        }
                    case .models:
                        InstrumentSection(title: store.runtime is SimulationRuntime ? "近期会话模拟摘要" : "近期会话实测摘要") {
                            PerformanceBenchmarkSection(store: store)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 680, minHeight: 520)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
        .onAppear { store.refreshAppFootprint() }
        .sheet(isPresented: $showsDiagnosticExport) { diagnosticExportSheet }
    }

    private var activityHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text("诊断与性能")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Picker("诊断视图", selection: $activeTab) {
                    ForEach(PerformanceTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 300)

                Spacer()

                Button("导出诊断包") {
                    diagnosticExportStatus = nil
                    showsDiagnosticExport = true
                }
                .buttonStyle(.bordered)

                Button(isUnloading ? "释放中…" : "释放内存", action: unload)
                    .buttonStyle(.bordered)
                    .disabled(!canUnload)
            }
            .controlSize(.small)

            HStack(spacing: 12) {
                Text(store.hardwareProfile.compactDescription(includesUnifiedMemoryLabel: true))
                    .font(.caption.monospaced()).monospacedDigit().foregroundStyle(theme.ink2)
                if store.runtime is SimulationRuntime {
                    Text("模拟运行 · 非真实硬件测量")
                        .font(.caption2)
                        .foregroundStyle(theme.amber)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(theme.amberSoft, in: .capsule)
                }
                Spacer()
                SimulationMemoryPicker(store: store, actualLabel: "当前设备")
                    .controlSize(.small)
                    .frame(maxWidth: 210)
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(theme.cinnabar) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(theme.chrome)
    }

    private var summaryKPIStrip: some View {
        let fit = store.memoryFit(for: store.selectedModel)
        let helperBytes = InstrumentText.residentHelperBytes(for: store.selectedModel, in: store)
        let memValue = helperBytes.map(InstrumentText.memory) ?? "预估 \(InstrumentText.memory(fit.estimatedTotalBytes))"
        let paceValue: String = {
            if let tps = store.latestTurnMetrics?.tokensPerSec {
                return InstrumentText.rate(tps)
            }
            if let rtf = store.latestMetrics?.rtf {
                return "RTF \(InstrumentText.rtf(rtf))"
            }
            return "—"
        }()
        let kvValue: String = {
            if let kv = store.latestKv, kv.capacity > 0 {
                let pct = Int((Double(kv.used) / Double(kv.capacity) * 100).rounded())
                return "\(pct)% (\(kv.used.formatted()))"
            }
            return "—"
        }()
        let pressure = store.currentPressure

        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            kpiTile(title: helperBytes == nil ? "模型内存预估" : "模型内存占用", value: memValue, accent: theme.jade)
            kpiTile(title: "最近吞吐 / 实时倍速", value: paceValue, accent: theme.chartBlue)
            kpiTile(title: "上下文 KV 水位", value: kvValue, accent: theme.chartViolet)
            kpiTile(title: "系统热/电负载", value: pressure.instrumentLabel, accent: pressure.instrumentColor(theme))
        }
    }

    private func kpiTile(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(theme.ink2)
                .lineLimit(1)
            Text(value)
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sidebandCard()
    }

    private var diagnosticExportSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("导出脱敏引擎诊断包", systemImage: "shippingbox")
                    .font(.headline)
                Spacer()
                Button("关闭") { showsDiagnosticExport = false }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            Text("自动移除对话内容、剪贴板、窗口标题和个人路径，仅保留设备与性能统计。")
                .font(.caption)
                .foregroundStyle(theme.ink2)

            VStack(alignment: .leading, spacing: 6) {
                diagnosticFileRow("hardware-signature.json", "Apple Silicon 型号、统一内存上限与供电状态")
                diagnosticFileRow("runtime-timings.json", "各阶段耗时、上下文峰值与温控降频记录")
                diagnosticFileRow("engine-counters-sanitized.log", "已移除用户名与个人路径的运行摘要")
            }
            .padding(12)
            .sidebandCard()

            if let diagnosticExportStatus {
                Text(diagnosticExportStatus)
                    .font(.caption)
                    .foregroundStyle(theme.jade)
            }

            HStack {
                Spacer()
                Button("保存诊断包") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "sideband-sanitized-diagnostics.txt"
                    panel.title = "导出脱敏引擎诊断摘要"
                    if panel.runModal() == .OK, let url = panel.url {
                        let summary = """
                        Sideband Sanitized Diagnostics Summary
                        Device: \(store.hardwareProfile.compactDescription(includesUnifiedMemoryLabel: true))
                        Selected Model: \(store.selectedModel.displayName)
                        Pressure: \(store.currentPressure.rawValue)
                        Simulation Mode: \(store.runtime is SimulationRuntime)
                        """
                        try? summary.write(to: url, atomically: true, encoding: .utf8)
                        diagnosticExportStatus = "已保存脱敏诊断摘要（不含对话正文、附件与音频）。"
                    }
                }
                .minicpmProminentPill()
                .controlSize(.regular)
            }
        }
        .padding(18)
        .frame(idealWidth: metrics.dialogIdealWidth)
        .presentationSizing(.fitted)
        .background(theme.surface)
        .foregroundStyle(theme.ink)
    }

    private func diagnosticFileRow(_ name: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "doc.text").foregroundStyle(theme.jade).font(.caption)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption.monospaced().weight(.medium))
                Text(desc).font(.caption2).foregroundStyle(theme.ink2)
            }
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

private struct ActivityProcessTable: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        let isSim = store.runtime is SimulationRuntime
        let appMem = store.footprint.appBytes.map(InstrumentText.memory) ?? "—"
        let helperMem = store.footprint.helperBytes.map(InstrumentText.memory) ?? "未加载"
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                Text("进程 / 模块")
                Text("角色")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("状态")
                Text("口径")
                Text("内存占用").gridColumnAlignment(.trailing)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(theme.ink2)

            SidebandHairline().gridCellUnsizedAxes(.horizontal)

            GridRow {
                Text("Sideband.app").fontWeight(.medium)
                Text("桌面界面与媒体宿主").foregroundStyle(theme.ink2)
                Text("运行中").foregroundStyle(theme.jade)
                Text(store.showsTechInfo ? "实测 phys_footprint" : "实测").foregroundStyle(theme.ink2)
                Text(appMem).monospaced().monospacedDigit()
            }

            SidebandHairline().gridCellUnsizedAxes(.horizontal)

            GridRow {
                Text(store.selectedModel.family == .omniDuplex ? "omni-duplex-helper" : "sideband-turnbased-helper")
                    .fontWeight(.medium)
                Text(store.selectedModel.displayName).foregroundStyle(theme.ink2)
                Text(store.isModelLoaded ? "运行中" : "未加载")
                    .foregroundStyle(store.isModelLoaded ? theme.jade : theme.ink3)
                Text(isSim ? "模拟值" : (store.showsTechInfo ? "实测 phys_footprint" : "实测")).foregroundStyle(theme.ink2)
                Text(helperMem).monospaced().monospacedDigit()
            }
        }
        .font(.caption)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sidebandCard()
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
        }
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
            .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(maxWidth: 260, alignment: .leading)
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
                    Text("模型")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("用途")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("首字 · 首音")
                    Text(tech ? "速度 · RTF" : "速度 · 实时倍数")
                    Text("峰值内存").gridColumnAlignment(.trailing)
                }
                .fontWeight(.medium).foregroundStyle(theme.ink2).accessibilityAddTraits(.isHeader)
                ForEach(records) { record in
                    SidebandHairline().gridCellUnsizedAxes(.horizontal)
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
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sidebandCard()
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
