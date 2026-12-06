import Foundation
import MiniCPMDesign
import MiniCPMDuplexCore
import SwiftUI

public enum InstrumentText {
    public static func number(_ value: Double, digits: Int = 2) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)))
    }

    public static func ms(_ value: Double) -> String { "\(number(value)) ms" }
    public static func rate(_ value: Double) -> String { "\(number(value)) tok/s" }
    public static func rtf(_ value: Double) -> String { "\(number(value))×" }
    public static func gib(_ bytes: UInt64) -> String { "\(number(inGiB(bytes))) GiB" }
    public static func memory(_ bytes: UInt64) -> String {
        let mib = Double(bytes) / (1024 * 1024)
        return mib >= 1024 ? gib(bytes) : "\(number(mib, digits: 1)) MiB"
    }
    public static func inGiB(_ bytes: UInt64) -> Double { Double(bytes) / Double(UnifiedMemoryEstimator.bytesPerGiB) }
    public static func disk(_ bytes: UInt64) -> String {
        "磁盘 \(ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file))"
    }

    @MainActor
    static func residentHelperBytes(for profile: ModelProfile, in store: DuplexSessionStore) -> UInt64? {
        guard store.isModelLoaded, store.selectedModel.id == profile.id, store.residentModelIDs.contains(profile.id) else { return nil }
        return store.footprint.helperBytes
    }

    @MainActor
    public static func modelMemoryLabel(for profile: ModelProfile, fit: MemoryFitAssessment, in store: DuplexSessionStore) -> String {
        guard let bytes = residentHelperBytes(for: profile, in: store) else { return "预估 \(memory(fit.estimatedTotalBytes))" }
        return "\(store.runtime is SimulationRuntime ? "模拟" : "实测") \(memory(bytes))"
    }

    static func processFootprintTitle(isSimulation: Bool, showsTechInfo: Bool) -> String {
        if isSimulation { return "模拟进程占用" }
        return showsTechInfo ? "实测进程占用 · phys_footprint" : "实测进程占用"
    }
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
        VStack(alignment: .leading, spacing: 8) {
            InstrumentHairline()
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

public struct MemoryFitBadge: View {
    @Environment(\.minicpmTheme) private var theme
    let fit: MemoryFitAssessment

    public init(fit: MemoryFitAssessment) {
        self.fit = fit
    }

    private var color: Color {
        switch fit.level {
        case .fits: theme.jade
        case .tight: theme.amber
        case .contextTooLong, .modelTooLarge: theme.cinnabar
        }
    }

    public var body: some View {
        Text(fit.badgeLabel).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(theme.sunken, in: .capsule)
            .help(fit.summaryText)
    }
}

public struct SimulationMemoryPicker: View {
    @Bindable var store: DuplexSessionStore
    let actualLabel: String

    public init(store: DuplexSessionStore, actualLabel: String) {
        self.store = store
        self.actualLabel = actualLabel
    }

    public var body: some View {
        if store.runtime is SimulationRuntime {
            Picker("内存预算", selection: $store.simulatedMemoryCapGiB) {
                Text(actualLabel).tag(nil as Int?)
                Text("模拟 16 GiB").tag(16 as Int?)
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
