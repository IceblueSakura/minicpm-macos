import Charts
import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

struct TelemetryTimelineChart: View {
    enum Metric {
        case rtf, throughput, memory

        var title: String {
            switch self {
            case .rtf: "实时率（RTF）"
            case .throughput: "生成速率（tok/s）"
            case .memory: "推理进程足迹（GiB）"
            }
        }

        func value(at point: TelemetryPoint) -> Double? {
            switch self {
            case .rtf: point.rtf
            case .throughput: point.tokensPerSec
            case .memory: point.memoryBytes.map(InstrumentText.inGiB)
            }
        }

        func readout(_ value: Double) -> String {
            let formatted = InstrumentText.number(value, digits: 6)
            return switch self {
            case .rtf: "\(formatted)×"
            case .throughput: "\(formatted) tok/s"
            case .memory: "\(formatted) GiB"
            }
        }
    }

    private struct Sample: Identifiable {
        let point: TelemetryPoint
        let value: Double
        let series: Int
        var id: TelemetryPoint.ID { point.id }
    }

    @Environment(\.minicpmTheme) private var theme
    @State private var selectedTime: Date?
    let history: [TelemetryPoint]
    let metric: Metric
    var showsPressure = false
    var height: CGFloat = 105

    var body: some View {
        let samples = samples
        let selected = selectedTime.flatMap { time in
            history.min { abs($0.timestamp.timeIntervalSince(time)) < abs($1.timestamp.timeIntervalSince(time)) }
        }
        VStack(alignment: .leading, spacing: 5) {
            Text(metric.title).font(.caption.weight(.medium)).foregroundStyle(theme.ink2)
            if samples.isEmpty {
                Text("暂无样本").font(.caption).foregroundStyle(theme.ink2)
            } else {
                plot(samples: samples, selected: selected)
                HStack(spacing: 6) {
                    if let selected {
                        Text(selected.timestamp.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3))))
                        if let value = metric.value(at: selected), value.isFinite, value >= 0 { Text(metric.readout(value)) }
                        if showsPressure, selected.pressure != .nominal {
                            Text(selected.pressure.instrumentLabel).foregroundStyle(selected.pressure.instrumentColor(theme))
                        }
                    } else {
                        Text(metric == .rtf ? "虚线 = 1.0× · 悬停读数" : "悬停读数")
                    }
                }
                .font(.caption2.monospaced()).monospacedDigit().foregroundStyle(theme.ink2)
            }
        }
        .onChange(of: metric) { selectedTime = nil }
    }

    private func plot(samples: [Sample], selected: TelemetryPoint?) -> some View {
        let color = metric == .rtf ? theme.jade : metric == .throughput ? theme.chartBlue : theme.chartSlate
        let counts = Dictionary(grouping: samples, by: \.series).mapValues(\.count)
        return Chart {
            ForEach(samples) { sample in
                AreaMark(x: .value("时间", sample.point.timestamp), y: .value(metric.title, sample.value),
                         series: .value("连续区间", sample.series), stacking: .unstacked)
                    .foregroundStyle(color.opacity(0.13))
                LineMark(x: .value("时间", sample.point.timestamp), y: .value(metric.title, sample.value),
                         series: .value("连续区间", sample.series))
                    .lineStyle(StrokeStyle(lineWidth: 1.5)).foregroundStyle(color)
                if counts[sample.series] == 1 || selected?.id == sample.id {
                    PointMark(x: .value("时间", sample.point.timestamp), y: .value(metric.title, sample.value))
                        .symbolSize(20).foregroundStyle(color)
                }
            }
            if metric == .rtf {
                RuleMark(y: .value("实时基线", 1.0)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(theme.ink3)
            }
            if showsPressure {
                ForEach(pressureTransitions) { point in
                    RuleMark(x: .value("压力变化", point.timestamp))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .foregroundStyle(point.pressure.instrumentColor(theme))
                        .accessibilityLabel("压力\(point.pressure.instrumentLabel)")
                }
            }
            if let selected {
                RuleMark(x: .value("探针", selected.timestamp)).foregroundStyle(theme.ink3)
            }
        }
        .chartXScale(domain: timeDomain)
        .chartXSelection(value: $selectedTime)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        if let frame = proxy.plotFrame, geometry[frame].contains(location) {
                            selectedTime = proxy.value(atX: location.x - geometry[frame].minX, as: Date.self)
                        } else { selectedTime = nil }
                    case .ended: selectedTime = nil
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                AxisValueLabel(format: .dateTime.hour().minute().second()).font(.caption2.monospacedDigit())
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(theme.line)
                AxisValueLabel().font(.caption2.monospacedDigit())
            }
        }
        .frame(height: height).accessibilityLabel(metric.title)
    }

    private var timeDomain: ClosedRange<Date> {
        // A single sample still gets a visible plot and a valid scale.
        let start = history.map(\.timestamp).min() ?? .now
        let end = history.map(\.timestamp).max() ?? start
        return start == end ? start.addingTimeInterval(-1)...end.addingTimeInterval(1) : start...end
    }

    private var samples: [Sample] {
        var series = 0
        return history.compactMap { point in
            guard let value = metric.value(at: point), value.isFinite, value >= 0 else { series += 1; return nil }
            return Sample(point: point, value: value, series: series)
        }
    }

    private var pressureTransitions: [TelemetryPoint] {
        var previous = PressureLevel.nominal
        return history.filter { point in
            defer { previous = point.pressure }
            return point.pressure != .nominal && point.pressure != previous
        }
    }
}
