import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

enum InstrumentText {
    static func number(_ value: Double, digits: Int = 2) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)))
    }

    static func ms(_ value: Double) -> String { "\(number(value)) ms" }
    static func rate(_ value: Double) -> String { "\(number(value)) tok/s" }
    static func rtf(_ value: Double) -> String { "\(number(value))×" }
    static func gib(_ bytes: UInt64) -> String { "\(number(inGiB(bytes))) GiB" }
    static func inGiB(_ bytes: UInt64) -> Double { Double(bytes) / Double(UnifiedMemoryEstimator.bytesPerGiB) }
}

struct InstrumentHairline: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var scale

    var body: some View { theme.line.frame(height: 1 / scale).accessibilityHidden(true) }
}

struct InstrumentSection<Content: View>: View {
    @Environment(\.minicpmTheme) private var theme
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentHairline()
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

struct MemoryFitBadge: View {
    @Environment(\.minicpmTheme) private var theme
    let fit: MemoryFitAssessment

    private var color: Color {
        switch fit.level {
        case .fits: theme.jade
        case .tight: theme.amber
        case .contextTooLong, .modelTooLarge: theme.cinnabar
        }
    }

    var body: some View {
        Text(fit.badgeLabel).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(theme.sunken, in: .capsule)
            .help(fit.summaryText)
    }
}

struct SimulationMemoryPicker: View {
    @Bindable var store: DuplexSessionStore
    let actualLabel: String

    var body: some View {
        if store.runtime is SimulationRuntime {
            Picker("内存预算", selection: $store.simulatedMemoryCapGiB) {
                Text(actualLabel).tag(nil as Int?)
                Text("模拟 16 GB").tag(16 as Int?)
                if let cap = store.simulatedMemoryCapGiB, cap != 16 {
                    Text("模拟 \(cap) GiB").tag(cap as Int?)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
    }
}

extension PressureLevel {
    var instrumentLabel: String {
        switch self {
        case .nominal: "正常"
        case .fair: "升高"
        case .serious: "严重"
        case .critical: "临界"
        }
    }

    func instrumentColor(_ theme: MiniCPMThemePalette) -> Color {
        switch self {
        case .nominal: theme.ink2
        case .fair: theme.chartSlate
        case .serious: theme.amber
        case .critical: theme.cinnabar
        }
    }
}

func storeActionMessage(_ error: any Error) -> String {
    guard let rejection = error as? StoreActionRejection else { return error.localizedDescription }
    return switch rejection {
    case .liveSessionBlocksGlobalSwitch: "请先结束实时会话。"
    case .waitingForHelperReap: "本机推理进程正在回收，请稍后重试。"
    case .manualResumeRequired: "请手动恢复会话。"
    case .capabilityUnavailable: "当前模型、推理引擎或设备不支持此操作。"
    case .insufficientMemory(.modelTooLarge): "模型权重与编码器超出安全内存预算。"
    case .insufficientMemory(.contextTooLong): "请缩短上下文长度以满足模型限制与内存预算。"
    case .insufficientMemory: "当前模型超出安全内存预算。"
    case .invalidState: "当前运行状态不允许此操作，请检查模型是否已就绪。"
    }
}
