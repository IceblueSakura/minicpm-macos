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
            let visible = samples.suffix(count)
            let xOffset = max(0, size.width - CGFloat(visible.count) * step)

            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY))
            axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: .color(axisColor), lineWidth: 0.75)

            let replayProgress: Double? = if case .replay(let progress) = style {
                min(1, max(0, progress))
            } else {
                nil
            }
            let playedIndex = replayProgress.map { Int((Double(visible.count) * $0).rounded(.down)) }

            var overlapPlayed = Path(), overlapUnplayed = Path()
            var ticksPlayed = Path(), ticksUnplayed = Path()
            var upperPlayed = Path(), upperUnplayed = Path()
            var lowerPlayed = Path(), lowerUnplayed = Path()

            for (index, sample) in visible.enumerated() {
                let x = xOffset + CGFloat(index) * step + step / 2
                let isPlayed = playedIndex.map { index <= $0 } ?? true

                if sample.overlap {
                    let rect = CGRect(x: x - step / 2, y: 1, width: step, height: size.height - 2)
                    if isPlayed { overlapPlayed.addRect(rect) } else { overlapUnplayed.addRect(rect) }
                }

                if sample.frameTick && !isCompact {
                    let top = CGPoint(x: x, y: 1)
                    let bottom = CGPoint(x: x, y: 4.5)
                    if isPlayed {
                        ticksPlayed.move(to: top); ticksPlayed.addLine(to: bottom)
                    } else {
                        ticksUnplayed.move(to: top); ticksUnplayed.addLine(to: bottom)
                    }
                }

                let upperHeight = max(2, CGFloat(min(1, max(0, sample.you))) * maxAmp)
                let upperStart = CGPoint(x: x, y: midY - gap)
                let upperEnd = CGPoint(x: x, y: midY - gap - upperHeight)
                if isPlayed {
                    upperPlayed.move(to: upperStart); upperPlayed.addLine(to: upperEnd)
                } else {
                    upperUnplayed.move(to: upperStart); upperUnplayed.addLine(to: upperEnd)
                }

                let lowerHeight = max(2, CGFloat(min(1, max(0, sample.model))) * maxAmp)
                let lowerStart = CGPoint(x: x, y: midY + gap)
                let lowerEnd = CGPoint(x: x, y: midY + gap + lowerHeight)
                if isPlayed {
                    lowerPlayed.move(to: lowerStart); lowerPlayed.addLine(to: lowerEnd)
                } else {
                    lowerUnplayed.move(to: lowerStart); lowerUnplayed.addLine(to: lowerEnd)
                }
            }

            if !overlapPlayed.isEmpty { context.fill(overlapPlayed, with: .color(overlapColor)) }
            if !overlapUnplayed.isEmpty { context.fill(overlapUnplayed, with: .color(overlapColor.opacity(0.34))) }
            if !ticksPlayed.isEmpty { context.stroke(ticksPlayed, with: .color(tickColor.opacity(0.75)), lineWidth: 1.5) }
            if !ticksUnplayed.isEmpty { context.stroke(ticksUnplayed, with: .color(tickColor.opacity(0.255)), lineWidth: 1.5) }
            let barStyle = StrokeStyle(lineWidth: barWidth, lineCap: .butt)
            if !upperPlayed.isEmpty { context.stroke(upperPlayed, with: .color(youColor), style: barStyle) }
            if !upperUnplayed.isEmpty { context.stroke(upperUnplayed, with: .color(youColor.opacity(0.34)), style: barStyle) }
            if !lowerPlayed.isEmpty { context.stroke(lowerPlayed, with: .color(modelColor), style: barStyle) }
            if !lowerUnplayed.isEmpty { context.stroke(lowerUnplayed, with: .color(modelColor.opacity(0.34)), style: barStyle) }

            if let replayProgress {
                let cursorX = min(size.width - 1, max(1, size.width * replayProgress))
                var playhead = Path()
                playhead.move(to: CGPoint(x: cursorX, y: 0))
                playhead.addLine(to: CGPoint(x: cursorX, y: size.height))
                context.stroke(playhead, with: .color(modelColor), lineWidth: 1.5)
            }
        }
        .frame(height: defaultHeight)
        .opacity(isPaused ? 0.45 : 1.0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(isPaused ? L("对话波形（已暂停）") : L("实时对话波形")))
    }
}
