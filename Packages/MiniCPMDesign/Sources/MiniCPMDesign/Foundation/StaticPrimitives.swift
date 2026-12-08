import SwiftUI

/// Concentric radius helper: guarantees nested surfaces preserve optical corner alignment.
public enum SidebandGeometry {
    public static func innerRadius(outer: CGFloat, padding: CGFloat, minimum: CGFloat = 6) -> CGFloat {
        max(minimum, outer - padding)
    }
}

/// Pixel-aligned 1-physical-pixel horizontal hairline divider.
public struct SidebandHairline: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    public init() {}

    public var body: some View {
        theme.line
            .frame(height: 1 / max(displayScale, 1))
            .accessibilityHidden(true)
    }
}

/// Inward pixel-aligned continuous rounded container (never bleeds outside frame).
private struct SidebandCardModifier: ViewModifier {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    let cornerRadius: CGFloat
    let fill: Color?
    let borderColor: Color?
    let dashed: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let strokeWidth = 1 / max(displayScale, 1)
        content
            .background(fill ?? theme.raised, in: shape)
            .overlay {
                if dashed {
                    shape.strokeBorder(
                        borderColor ?? theme.amber.opacity(0.8),
                        style: StrokeStyle(lineWidth: max(1, strokeWidth), dash: [5, 4])
                    )
                    .allowsHitTesting(false)
                } else {
                    shape.strokeBorder(borderColor ?? theme.line, lineWidth: strokeWidth)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    public func sidebandCard(
        cornerRadius: CGFloat = 10,
        fill: Color? = nil,
        borderColor: Color? = nil,
        dashed: Bool = false
    ) -> some View {
        modifier(SidebandCardModifier(cornerRadius: cornerRadius, fill: fill, borderColor: borderColor, dashed: dashed))
    }
}

/// Opt-in Codex-style static context usage ring (0 ticking numbers by default; hover shows details).
public struct ContextUsageRing: View {
    @Environment(\.minicpmTheme) private var theme
    let fraction: Double
    let tooltip: String

    public init(fraction: Double, tooltip: String) {
        self.fraction = min(1, max(0, fraction))
        self.tooltip = tooltip
    }

    private var ringColor: Color {
        if fraction >= 0.9 { return theme.cinnabar }
        if fraction >= 0.72 { return theme.amber }
        return theme.jade
    }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(theme.line2, lineWidth: 1.75)
            Circle()
                .trim(from: 0, to: max(0.04, fraction))
                .stroke(ringColor, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 15, height: 15)
        .padding(2)
        .help(tooltip)
        .accessibilityLabel("上下文占用 \(Int((fraction * 100).rounded()))%")
    }
}

/// Opt-in Flyme/MIUI-style ultra-thin bottom load color hairline tucked cleanly inside the composer edge.
public struct LoadHairlineBar: View {
    @Environment(\.minicpmTheme) private var theme
    let fraction: Double
    let severity: Severity
    let tooltip: String

    public enum Severity: Sendable {
        case nominal, elevated, critical
    }

    public init(fraction: Double, severity: Severity, tooltip: String) {
        self.fraction = min(1, max(0.06, fraction))
        self.severity = severity
        self.tooltip = tooltip
    }

    private var barColor: Color {
        switch severity {
        case .nominal: theme.jade.opacity(0.65)
        case .elevated: theme.amber.opacity(0.85)
        case .critical: theme.cinnabar.opacity(0.9)
        }
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.line.opacity(0.45))
                Capsule()
                    .fill(barColor)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 2)
        .padding(.horizontal, 14)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

/// Canonical L1 hardware capture pill used inside Liquid Glass bars (replaces outer hard strokes).
public struct L1CapturePill: View {
    @Environment(\.minicpmTheme) private var theme
    let channels: [String]

    public init(channels: [String]) {
        self.channels = channels
    }

    public var body: some View {
        if !channels.isEmpty {
            HStack(spacing: 5) {
                Circle()
                    .fill(theme.cinnabar)
                    .frame(width: 6, height: 6)
                Text("采集中 · \(channels.joined(separator: " + "))")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(theme.cinnabar)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(theme.cinnabarSoft, in: .capsule)
            .accessibilityLabel("正在采集：\(channels.joined(separator: "、"))")
        }
    }
}
