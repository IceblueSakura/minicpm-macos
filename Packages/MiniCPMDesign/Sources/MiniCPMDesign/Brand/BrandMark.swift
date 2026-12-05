import CoreGraphics
import SwiftUI

/// Static 10-bar brand mark: upper 5 bars = you (`youWave`), lower 5 bars = model (`jadeWave`).
public struct BrandMark: View {
    @Environment(\.minicpmTheme) private var theme

    private static let upper: [(x: CGFloat, y: CGFloat)] = [(4, 9), (8, 6), (12, 3.5), (16, 7.5), (20, 9.5)]
    private static let lower: [(x: CGFloat, y: CGFloat)] = [(4, 15), (8, 16.5), (12, 16), (16, 20.5), (20, 17)]

    public init() {}

    public var body: some View {
        let you = theme.youWave, model = theme.jadeWave
        Canvas { context, size in
            let scale = min(size.width, size.height) / 24
            func draw(_ bars: [(x: CGFloat, y: CGFloat)], from start: CGFloat, color: Color) {
                var path = Path()
                for bar in bars {
                    path.move(to: CGPoint(x: bar.x * scale, y: start * scale))
                    path.addLine(to: CGPoint(x: bar.x * scale, y: bar.y * scale))
                }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2 * scale, lineCap: .butt))
            }
            draw(Self.upper, from: 10.5, color: you)
            draw(Self.lower, from: 13.5, color: model)
        }
        .accessibilityHidden(true)
    }
}

public struct WaveBarSample: Sendable, Equatable {
    public let you: Double
    public let model: Double
    public let overlap: Bool
    public let frameTick: Bool

    public init(you: Double, model: Double, overlap: Bool = false, frameTick: Bool = false) {
        self.you = you
        self.model = model
        self.overlap = overlap
        self.frameTick = frameTick
    }
}

/// Dual-track live & replay waveform: upper track = you (`youWave`), lower track = model (`jadeWave`),
/// 3pt bar width, 5pt step, square ends, full-column `overlap` wash, top-edge frame ticks, 45% opacity when paused.
public struct DualTrackWaveformView: View {
    public enum Style: Sendable {
        case compact
        case regular
        case replay(progress: Double)
    }

    @Environment(\.minicpmTheme) private var theme
    private let samples: [WaveBarSample]
    private let style: Style
    private let isPaused: Bool

    public init(samples: [WaveBarSample], style: Style = .regular, isPaused: Bool = false) {
        self.samples = samples
        self.style = style
        self.isPaused = isPaused
    }

    private var defaultHeight: CGFloat {
        switch style {
        case .compact: 28
        case .regular: 54
        case .replay: 36
        }
    }

    public var body: some View {
        let youColor = theme.youWave
        let modelColor = theme.jadeWave
        let overlapColor = theme.overlap
        let axisColor = theme.line
        let tickColor = theme.cinnabar

        Canvas { context, size in
            let midY = size.height / 2
            let isCompact: Bool = if case .compact = style { true } else { false }
            let gap: CGFloat = isCompact ? 1.5 : 2.5
            let maxAmp = max(3, midY - gap - (isCompact ? 2 : 5))
            let barWidth: CGFloat = isCompact ? 2.5 : 3
            let step: CGFloat = isCompact ? 4.5 : 5
            let count = max(1, Int(floor(size.width / step)))
            let visible = Array(samples.suffix(count))
            let xOffset = max(0, size.width - CGFloat(visible.count) * step)

            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY))
            axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: .color(axisColor), lineWidth: 0.75)

            let playedIndex: Int? = if case .replay(let progress) = style {
                Int((Double(visible.count) * min(1, max(0, progress))).rounded(.down))
            } else {
                nil
            }

            for (index, sample) in visible.enumerated() {
                let x = xOffset + CGFloat(index) * step + step / 2
                let isPlayed = playedIndex.map { index <= $0 } ?? true
                let alpha: Double = isPlayed ? 1.0 : 0.34

                if sample.overlap {
                    let rect = CGRect(x: x - step / 2, y: 1, width: step, height: size.height - 2)
                    context.fill(Path(rect), with: .color(overlapColor.opacity(alpha)))
                }

                if sample.frameTick && !isCompact {
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: 1))
                    tick.addLine(to: CGPoint(x: x, y: 4.5))
                    context.stroke(tick, with: .color(tickColor.opacity(0.75 * alpha)), lineWidth: 1.5)
                }

                let upperHeight = max(2, CGFloat(min(1, max(0, sample.you))) * maxAmp)
                var upper = Path()
                upper.move(to: CGPoint(x: x, y: midY - gap))
                upper.addLine(to: CGPoint(x: x, y: midY - gap - upperHeight))
                context.stroke(upper, with: .color(youColor.opacity(alpha)), style: StrokeStyle(lineWidth: barWidth, lineCap: .butt))

                let lowerHeight = max(2, CGFloat(min(1, max(0, sample.model))) * maxAmp)
                var lower = Path()
                lower.move(to: CGPoint(x: x, y: midY + gap))
                lower.addLine(to: CGPoint(x: x, y: midY + gap + lowerHeight))
                context.stroke(lower, with: .color(modelColor.opacity(alpha)), style: StrokeStyle(lineWidth: barWidth, lineCap: .butt))
            }

            if case .replay(let progress) = style {
                let cursorX = min(size.width - 1, max(1, size.width * min(1, max(0, progress))))
                var playhead = Path()
                playhead.move(to: CGPoint(x: cursorX, y: 0))
                playhead.addLine(to: CGPoint(x: cursorX, y: size.height))
                context.stroke(playhead, with: .color(modelColor), lineWidth: 1.5)
            }
        }
        .frame(height: defaultHeight)
        .opacity(isPaused ? 0.45 : 1.0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(isPaused ? L("双轨波形（已暂停）") : L("双轨实时波形")))
    }
}
