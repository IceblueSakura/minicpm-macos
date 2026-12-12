import AppKit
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
    var displayTitle: LocalizedStringResource {
        switch self {
        case .overview: L("内存与进程")
        case .timings: L("耗时与趋势")
        case .models: L("模型与对比")
        }
    }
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
    @State private var diagnosticExportError: String?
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
                        InstrumentSection(title: LS("Apple Silicon 统一内存预算地图")) { PerformanceMemoryMapSection(store: store) }
                        InstrumentSection(title: LS("内存占用明细")) { ActivityProcessTable(store: store) }
                        if store.isModelLoaded || InspectorSubsystemSection.hasVision(store.selectedModel.capabilities) {
                            InstrumentSection(title: LS("子模块与上下文水位")) { InspectorSubsystemSection(store: store) }
                        }
                    case .timings:
                        InstrumentSection(title: LS("分阶段耗时瀑布")) { InspectorWaterfallSection(store: store) }
                        if store.l1VisionStatus != nil || store.visionState != nil || store.latestMetrics?.visionSlices != nil {
                            InstrumentSection(title: LS("视觉预览与负载压力")) { InspectorVisionSection(store: store) }
                        }
                        InstrumentSection(title: LS("运行速度与内存趋势")) {
                            PerformanceTimelineSection(store: store, timelineMode: $timelineMode)
                        }
                    case .models:
                        InstrumentSection(title: LS("近期会话实测摘要")) {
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
                Text(L("诊断与性能"))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Picker(L("诊断视图"), selection: $activeTab) {
                    ForEach(PerformanceTab.allCases) { tab in
                        Text(tab.displayTitle).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 300)

                Spacer()

                Button(L("导出诊断包")) {
                    diagnosticExportStatus = nil
                    diagnosticExportError = nil
                    showsDiagnosticExport = true
                }
                .buttonStyle(.bordered)

                Button(isUnloading ? LS("释放中…") : LS("释放内存"), action: unload)
                    .buttonStyle(.bordered)
                    .disabled(!canUnload)
            }
            .controlSize(.small)

            HStack(spacing: 12) {
                Text(store.hardwareProfile.compactDescription(includesUnifiedMemoryLabel: true))
                    .font(.caption.monospaced()).monospacedDigit().foregroundStyle(theme.ink2)
                Spacer()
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
        let memValue = helperBytes.map(InstrumentText.memory) ?? LS("预估 \(InstrumentText.memory(fit.estimatedTotalBytes))")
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
            kpiTile(title: helperBytes == nil ? LS("模型内存预估") : LS("模型内存占用"), value: memValue, accent: theme.jade)
            kpiTile(title: LS("最近吞吐 / 实时倍速"), value: paceValue, accent: theme.chartBlue)
            kpiTile(title: LS("上下文 KV 水位"), value: kvValue, accent: theme.chartViolet)
            kpiTile(title: LS("系统热/电负载"), value: pressure.instrumentLabel, accent: pressure.instrumentColor(theme))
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
                Label(L("导出脱敏引擎诊断包"), systemImage: "shippingbox")
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { showsDiagnosticExport = false }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            Text(L("自动移除对话内容、剪贴板、窗口标题和个人路径，仅保留设备与性能统计。"))
                .font(.caption)
                .foregroundStyle(theme.ink2)

            VStack(alignment: .leading, spacing: 6) {
                diagnosticFileRow("hardware-signature.json", LS("Apple Silicon 型号、统一内存上限与供电状态"))
                diagnosticFileRow("runtime-timings.json", LS("各阶段耗时、上下文峰值与温控降频记录"))
                diagnosticFileRow("engine-counters-sanitized.log", LS("已移除用户名与个人路径的运行摘要"))
            }
            .padding(12)
            .sidebandCard()

            if let diagnosticExportStatus {
                Text(diagnosticExportStatus)
                    .font(.caption)
                    .foregroundStyle(theme.jade)
            }
            if let diagnosticExportError {
                Text(diagnosticExportError)
                    .font(.caption)
                    .foregroundStyle(theme.cinnabar)
            }

            HStack {
                Spacer()
                Button(L("保存诊断包")) {
                    exportDiagnosticBundle()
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

    private func exportDiagnosticBundle() {
        diagnosticExportStatus = nil
        diagnosticExportError = nil
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "sidelamp-diagnostics-\(formatter.string(from: .now))"
        panel.title = LS("导出脱敏引擎诊断包（新建文件夹）")
        panel.prompt = LS("导出文件夹")
        guard panel.runModal() == .OK, let directoryURL = panel.url else { return }

        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            let hardwarePayload = SanitizedHardwareSignature(
                exportedAt: .now,
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1",
                appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1",
                chipName: store.hardwareProfile.chipName,
                physicalMemoryBytes: store.hardwareProfile.physicalMemoryBytes,
                acceleratorLabel: store.hardwareProfile.acceleratorLabel,
                powerSource: sanitizedPowerSource(store.hardwareProfile.powerSource),
                thermalPressure: store.currentPressure.rawValue
            )
            let hardwareData = try encoder.encode(hardwarePayload)
            try hardwareData.write(to: directoryURL.appendingPathComponent("hardware-signature.json"), options: .atomic)

            let timingsPayload = SanitizedRuntimeTimings(
                selectedModelID: store.selectedModel.id,
                selectedModelName: store.selectedModel.displayName,
                lastTelemetrySource: store.lastTelemetrySource.map { "\($0)" },
                latestTurnMetrics: store.latestTurnMetrics,
                latestLiveUnitMetrics: store.latestMetrics.map(SanitizedLiveMetrics.init),
                latestKv: store.latestKv.map(SanitizedKvTelemetry.init),
                lastSessionSummary: store.lastSummary.map(SanitizedSessionSummary.init),
                benchmarks: benchmarkRecords.map(SanitizedBenchmarkRecord.init),
                telemetryPoints: store.telemetryHistory.map(SanitizedTelemetryPoint.init)
            )
            let timingsData = try encoder.encode(timingsPayload)
            try timingsData.write(to: directoryURL.appendingPathComponent("runtime-timings.json"), options: .atomic)

            let countersLog = buildSanitizedCountersLog()
            try Data(countersLog.utf8).write(
                to: directoryURL.appendingPathComponent("engine-counters-sanitized.log"),
                options: .atomic
            )
            diagnosticExportStatus = LS("已保存脱敏诊断包（3 个文件，不含对话正文、附件与个人路径）。")
        } catch {
            diagnosticExportError = LS("导出失败：\(error.localizedDescription)")
        }
    }

    private var benchmarkRecords: [ModelBenchmarkRecord] {
        let order = Dictionary(uniqueKeysWithValues: store.availableModels.enumerated().map { ($0.element.id, $0.offset) })
        return store.benchmarks.values.sorted {
            (order[$0.modelID] ?? Int.max, $0.modelName, $0.modelID) < (order[$1.modelID] ?? Int.max, $1.modelName, $1.modelID)
        }
    }

    private func sanitizedPowerSource(_ source: DevicePowerSource) -> String {
        switch source {
        case .acPower: "ac_power"
        case .battery(let percent?): "battery_\(percent)%"
        case .battery: "battery"
        case .unknown: "unknown"
        }
    }

    private func buildSanitizedCountersLog() -> String {
        let fit = store.memoryFit(for: store.selectedModel)
        var lines: [String] = [
            "Sidelamp Sanitized Engine Counters",
            "exported_at=\(ISO8601DateFormatter().string(from: .now))",
            "selected_model_id=\(store.selectedModel.id)",
            "selected_model_name=\(store.selectedModel.displayName)",
            "bundle_loaded=\(store.isModelLoaded)",
            "preset=\(store.preset.rawValue)",
            "n_ctx=\(store.params.nCtx)",
            "n_gpu_layers=\(store.params.nGpuLayers)",
            "listen_prob_scale=\(store.params.listenProbScale)",
            "offline_mode=\(store.offlineMode)",
            "pressure=\(store.currentPressure.rawValue)",
            "safe_budget_bytes=\(fit.safeBudgetBytes)",
            "estimated_total_bytes=\(fit.estimatedTotalBytes)"
        ]
        if let appBytes = store.footprint.appBytes {
            lines.append("app_phys_footprint_bytes=\(appBytes)")
        }
        if let helperBytes = store.footprint.helperBytes {
            lines.append("helper_phys_footprint_bytes=\(helperBytes)")
        }
        if let kv = store.latestKv {
            lines.append("kv_used=\(kv.used) kv_capacity=\(kv.capacity) kv_dropped_turns=\(kv.droppedTurns) kv_dropped_units=\(kv.droppedUnits)")
        }
        let allowed = RuntimeCapability.allCases.filter { store.capabilities.allows($0) }.map(\.rawValue)
        lines.append("capabilities_allowed=\(allowed.joined(separator: ","))")
        return lines.joined(separator: "\n") + "\n"
    }
}

private struct SanitizedHardwareSignature: Encodable {
    let exportedAt: Date
    let appVersion: String
    let appBuild: String
    let chipName: String
    let physicalMemoryBytes: UInt64
    let acceleratorLabel: String
    let powerSource: String
    let thermalPressure: String
}

private struct SanitizedLiveMetrics: Encodable {
    let msApm: Double?
    let msVpm: Double?
    let msLlmPrefill: Double?
    let msLlmDecode: Double?
    let msTts: Double?
    let msT2wMel: Double?
    let msT2wVocoder: Double?
    let msUnitWall: Double?
    let pendingUnits: Int?
    let rtf: Double?
    let visionSlices: Int?

    init(_ m: LiveUnitMetrics) {
        self.msApm = m.msApm
        self.msVpm = m.msVpm
        self.msLlmPrefill = m.msLlmPrefill
        self.msLlmDecode = m.msLlmDecode
        self.msTts = m.msTts
        self.msT2wMel = m.msT2wMel
        self.msT2wVocoder = m.msT2wVocoder
        self.msUnitWall = m.msUnitWall
        self.pendingUnits = m.pendingUnits
        self.rtf = m.rtf
        self.visionSlices = m.visionSlices
    }
}

private struct SanitizedKvTelemetry: Encodable {
    let used: Int
    let capacity: Int
    let systemPreserved: Int
    let droppedTurns: Int
    let droppedUnits: Int

    init(_ kv: LiveKvTelemetry) {
        self.used = kv.used
        self.capacity = kv.capacity
        self.systemPreserved = kv.systemPreserved
        self.droppedTurns = kv.droppedTurns
        self.droppedUnits = kv.droppedUnits
    }
}

private struct SanitizedSessionSummary: Encodable {
    let firstAudioMs: Double?
    let decisionP50Ms: Double?
    let decisionP95Ms: Double?
    let droppedTurns: Int?
    let kvPeakUsed: Int?
    let totalUnits: UInt64?
    let speakUnits: UInt64?
    let listenUnits: UInt64?
    let listenWithTailUnits: UInt64?
    let unitTotalP50Ms: Double?
    let unitTotalP95Ms: Double?

    init(_ s: LiveSessionSummary) {
        self.firstAudioMs = s.firstAudioMs
        self.decisionP50Ms = s.decisionP50Ms
        self.decisionP95Ms = s.decisionP95Ms
        self.droppedTurns = s.droppedTurns
        self.kvPeakUsed = s.kvPeakUsed
        self.totalUnits = s.totalUnits
        self.speakUnits = s.speakUnits
        self.listenUnits = s.listenUnits
        self.listenWithTailUnits = s.listenWithTailUnits
        self.unitTotalP50Ms = s.unitTotalP50Ms
        self.unitTotalP95Ms = s.unitTotalP95Ms
    }
}

private struct SanitizedBenchmarkRecord: Encodable {
    let modelID: String
    let modelName: String
    let ttftMs: Double?
    let tokensPerSec: Double?
    let firstAudioMs: Double?
    let rtf: Double?
    let peakMemoryBytes: UInt64?
    let updatedAt: Date

    init(_ r: ModelBenchmarkRecord) {
        self.modelID = r.modelID
        self.modelName = r.modelName
        self.ttftMs = r.ttftMs
        self.tokensPerSec = r.tokensPerSec
        self.firstAudioMs = r.firstAudioMs
        self.rtf = r.rtf
        self.peakMemoryBytes = r.peakMemoryBytes
        self.updatedAt = r.updatedAt
    }
}

private struct SanitizedTelemetryPoint: Encodable {
    let timestamp: Date
    let elapsedSeconds: Int
    let rtf: Double?
    let tokensPerSec: Double?
    let msUnitWall: Double?
    let memoryBytes: UInt64?
    let pressure: String

    init(_ p: TelemetryPoint) {
        self.timestamp = p.timestamp
        self.elapsedSeconds = p.elapsedSeconds
        self.rtf = p.rtf
        self.tokensPerSec = p.tokensPerSec
        self.msUnitWall = p.msUnitWall
        self.memoryBytes = p.memoryBytes
        self.pressure = p.pressure.rawValue
    }
}

private struct SanitizedRuntimeTimings: Encodable {
    let selectedModelID: String
    let selectedModelName: String
    let lastTelemetrySource: String?
    let latestTurnMetrics: TurnMetrics?
    let latestLiveUnitMetrics: SanitizedLiveMetrics?
    let latestKv: SanitizedKvTelemetry?
    let lastSessionSummary: SanitizedSessionSummary?
    let benchmarks: [SanitizedBenchmarkRecord]
    let telemetryPoints: [SanitizedTelemetryPoint]
}

private struct ActivityProcessTable: View {
    @Environment(\.minicpmTheme) private var theme
    let store: DuplexSessionStore

    var body: some View {
        let appMem = store.footprint.appBytes.map(InstrumentText.memory) ?? "—"
        let helperMem = store.footprint.helperBytes.map(InstrumentText.memory) ?? LS("未加载")
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                Text(L("进程 / 模块"))
                Text(L("角色"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L("状态"))
                Text(L("口径"))
                Text(L("内存占用")).gridColumnAlignment(.trailing)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(theme.ink2)

            SidebandHairline().gridCellUnsizedAxes(.horizontal)

            GridRow {
                Text("Sidelamp.app").fontWeight(.medium)
                Text(L("桌面界面与媒体宿主")).foregroundStyle(theme.ink2)
                Text(L("运行中")).foregroundStyle(theme.jade)
                Text(store.isDeveloperMode ? LS("实测 phys_footprint") : LS("实测")).foregroundStyle(theme.ink2)
                Text(appMem).monospaced().monospacedDigit()
            }

            SidebandHairline().gridCellUnsizedAxes(.horizontal)

            GridRow {
                Text(store.selectedModel.family == .omniDuplex ? "omni-duplex-helper" : "sidelamp-turnbased-helper")
                    .fontWeight(.medium)
                Text(store.selectedModel.displayName).foregroundStyle(theme.ink2)
                Text(store.isModelLoaded ? LS("运行中") : LS("未加载"))
                    .foregroundStyle(store.isModelLoaded ? theme.jade : theme.ink3)
                Text(store.isDeveloperMode ? LS("实测 phys_footprint") : LS("实测")).foregroundStyle(theme.ink2)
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
        let tech = store.isDeveloperMode
        let overflowsBudget = fit.estimatedTotalBytes > memory.safeBudgetBytes
        let segments = [
            segment(LS("权重内存"), memory.weightsBytes, theme.jade),
            segment(tech ? "KV Cache" : LS("对话记忆"), memory.kvCacheBytes, theme.chartBlue),
            memory.multimodalEncodersBytes == 0 ? nil : segment(tech ? LS("多模态编码器") : LS("视觉/语音组件"), memory.multimodalEncodersBytes, theme.chartViolet),
            segment(tech ? LS("App 外壳") : LS("应用界面"), memory.appShellBytes, theme.chartSage),
            overflowsBudget ? nil : segment(LS("安全余量"), memory.freeHeadroomBytes, theme.sunken),
            overflowsBudget ? nil : segment(LS("系统保留"), memory.systemOtherBytes, theme.chartSlate)
        ].compactMap { $0 }
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(store.selectedModel.displayName).font(.callout.weight(.medium))
                MemoryFitBadge(fit: fit)
                Spacer()
                Text(L("物理内存 \(InstrumentText.gib(memory.totalBytes))"))
                    .font(.caption.monospaced()).monospacedDigit()
            }
            InstrumentStackChart(
                title: LS("内存估算分配"),
                unit: "GiB",
                segments: segments,
                safeBudget: InstrumentText.inGiB(memory.safeBudgetBytes),
                physicalLimit: InstrumentText.inGiB(memory.totalBytes)
            )
            Text(L("虚线 = 安全上限 \(InstrumentText.gib(memory.safeBudgetBytes)) · 红线 = 物理上限 \(InstrumentText.gib(memory.totalBytes)) · 此处为估算占用"))
                .font(.caption).monospacedDigit().foregroundStyle(theme.ink2)
            if overflowsBudget {
                Text(L("预计所需内存已超出安全上限。\(fit.summaryText)")).font(.caption).foregroundStyle(theme.cinnabar)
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
        let tech = store.isDeveloperMode
        VStack(alignment: .leading, spacing: 12) {
            Picker(L("时序指标"), selection: $timelineMode) {
                Text(tech ? LS("生成速率 / RTF") : LS("响应速度")).tag(PerformanceTimelineMode.pace)
                Text(L("内存占用")).tag(PerformanceTimelineMode.memory)
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(maxWidth: 260, alignment: .leading)
            switch timelineMode {
            case .pace:
                TelemetryTimelineChart(history: store.telemetryHistory, metric: .throughput, isDeveloperMode: tech, showsPressure: true)
                TelemetryTimelineChart(history: store.telemetryHistory, metric: .rtf, isDeveloperMode: tech, showsPressure: true)
            case .memory:
                TelemetryTimelineChart(history: store.telemetryHistory, metric: .memory, isDeveloperMode: tech, showsPressure: true, height: 145)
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
                .accessibilityLabel(L("压力标记：升高、严重、临界"))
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
            Text(L("完成文字对话或实时通话后显示对比数据。"))
                .font(.caption).foregroundStyle(theme.ink2)
        } else {
            let tech = store.isDeveloperMode
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    Text(L("模型"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(L("用途"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(L("首字 · 首音"))
                    Text(tech ? LS("速度 · RTF") : LS("速度 · 实时倍数"))
                    Text(L("峰值内存")).gridColumnAlignment(.trailing)
                }
                .fontWeight(.medium).foregroundStyle(theme.ink2).accessibilityAddTraits(.isHeader)
                ForEach(records) { record in
                    SidebandHairline().gridCellUnsizedAxes(.horizontal)
                    GridRow(alignment: .firstTextBaseline) {
                        Text(record.modelName).fontWeight(.medium)
                        Text(record.family.roleTitle).foregroundStyle(theme.ink2)
                        pair(record.ttftMs.map(InstrumentText.ms), record.firstAudioMs.map(InstrumentText.ms))
                        pair(record.tokensPerSec.map { tech ? InstrumentText.rate($0) : LS("\(InstrumentText.number($0, digits: 1)) 字/秒") },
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

#if DEBUG
#Preview("诊断与性能 · 实时语音", traits: .fixedLayout(width: 760, height: 720)) {
    PreviewStage(.live) { PerformanceMonitorView(store: $0) }
}

#Preview("诊断与性能 · 未加载模型", traits: .fixedLayout(width: 760, height: 720)) {
    PreviewStage(.noModel, appearance: .dark) { PerformanceMonitorView(store: $0) }
}
#endif
