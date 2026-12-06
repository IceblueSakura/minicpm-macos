import CoreGraphics
import SwiftUI

/// Desktop layout metrics for macOS MiniCPM surfaces.
public struct MiniCPMMetrics: Sendable {
    public var readingMaxWidth: CGFloat
    public var bubbleCornerRadius: CGFloat
    public var cardCornerRadius: CGFloat
    public var iconHitSize: CGFloat
    public var composerHorizontalPadding: CGFloat

    public init(
        readingMaxWidth: CGFloat = 760,
        bubbleCornerRadius: CGFloat = 18,
        cardCornerRadius: CGFloat = 10,
        iconHitSize: CGFloat = 30,
        composerHorizontalPadding: CGFloat = 16
    ) {
        self.readingMaxWidth = readingMaxWidth
        self.bubbleCornerRadius = bubbleCornerRadius
        self.cardCornerRadius = cardCornerRadius
        self.iconHitSize = iconHitSize
        self.composerHorizontalPadding = composerHorizontalPadding
    }

    public static let desktopDefault = MiniCPMMetrics()
}

extension EnvironmentValues {
    @Entry public var minicpmMetrics = MiniCPMMetrics.desktopDefault
}

private struct HoverHighlightModifier: ViewModifier {
    @State private var isHovered = false
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: cornerRadius).fill(.fill.quaternary)
                }
            }
            .onHover { isHovered = $0 }
    }
}

extension View {
    public func minicpmHoverHighlight(cornerRadius: CGFloat = 8) -> some View {
        modifier(HoverHighlightModifier(cornerRadius: cornerRadius))
    }

    /// A quiet text action that keeps native Button semantics without the system link tint.
    public func minicpmTextAction(_ color: Color) -> some View {
        buttonStyle(.plain).foregroundStyle(color)
            .padding(.horizontal, 4).padding(.vertical, 2).minicpmHoverHighlight(cornerRadius: 5)
    }
}
