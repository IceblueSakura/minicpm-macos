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

/// Small solid status light (ready / live capture / residency), scaled with the caption text style.
public struct StatusDot: View {
    @ScaledMetric(relativeTo: .caption2) private var diameter: CGFloat = 6
    let color: Color
    public init(_ color: Color) { self.color = color }
    public var body: some View { Circle().fill(color).frame(width: diameter, height: diameter) }
}

/// Inward pixel-aligned continuous rounded container (never bleeds outside frame).
private struct SidebandCardModifier: ViewModifier {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.minicpmMetrics) private var metrics
    @Environment(\.displayScale) private var displayScale
    let cornerRadius: CGFloat?
    let fill: Color?
    let borderColor: Color?
    let dashed: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius ?? metrics.cardCornerRadius, style: .continuous)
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
        cornerRadius: CGFloat? = nil,
        fill: Color? = nil,
        borderColor: Color? = nil,
        dashed: Bool = false
    ) -> some View {
        modifier(SidebandCardModifier(cornerRadius: cornerRadius, fill: fill, borderColor: borderColor, dashed: dashed))
    }
}

/// Opt-in static context usage ring (0 ticking numbers by default; instant hover readout like `12K/128K(10%)`).
public struct ContextUsageRing: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @State private var isHovered = false
    let fraction: Double
    let compactLabel: String
    let tooltip: String

    public init(fraction: Double, compactLabel: String? = nil, tooltip: String) {
        self.fraction = min(1, max(0, fraction))
        self.compactLabel = compactLabel ?? tooltip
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
        .frame(width: 22, height: 22)
        .contentShape(Circle())
        .onHover { isHovered = $0 }
        .overlay(alignment: .top) {
            if isHovered {
                Text(compactLabel)
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.raised, in: .capsule)
                    .overlay {
                        Capsule()
                            .strokeBorder(theme.line2, lineWidth: 1 / max(displayScale, 1))
                    }
                    .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                    .fixedSize()
                    .offset(y: -28)
                    .allowsHitTesting(false)
                    .zIndex(20)
            }
        }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

/// Ultra-thin full-width load color hairline placed outside the input box, with instant hover readout.
public struct LoadHairlineBar: View {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @State private var isHovered = false
    let fraction: Double
    let severity: Severity
    let tooltip: String
    let height: CGFloat
    let isLoaded: Bool

    public enum Severity: Sendable {
        case nominal, elevated, critical
    }

    public init(
        fraction: Double,
        severity: Severity,
        tooltip: String,
        height: CGFloat = 2.5,
        isLoaded: Bool = true
    ) {
        self.fraction = min(1, max(0.06, fraction))
        self.severity = severity
        self.tooltip = tooltip
        self.height = height
        self.isLoaded = isLoaded
    }

    private var barColor: Color {
        switch severity {
        case .nominal: theme.jade.opacity(0.68)
        case .elevated: theme.amber.opacity(0.88)
        case .critical: theme.cinnabar.opacity(0.92)
        }
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.line.opacity(0.45))
                if isLoaded {
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, proxy.size.width * fraction))
                }
            }
        }
        .frame(height: height)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .overlay(alignment: .top) {
            if isHovered {
                Text(tooltip)
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.raised, in: .capsule)
                    .overlay {
                        Capsule()
                            .strokeBorder(theme.line2, lineWidth: 1 / max(displayScale, 1))
                    }
                    .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                    .fixedSize()
                    .offset(y: -26)
                    .allowsHitTesting(false)
                    .zIndex(20)
            }
        }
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
                StatusDot(theme.cinnabar)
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
