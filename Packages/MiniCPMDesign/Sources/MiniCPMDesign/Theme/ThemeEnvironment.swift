import AppKit
import Foundation
import SwiftUI

public enum AppAppearance: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, light, dark
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

public enum AccentPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, theme
    public var id: String { rawValue }
}

/// Colors for one "纸与器" theme read from this package's synced Asset Catalog.
/// Model-role visuals always read from here rather than `.tint`, keeping signal colors strictly separated.
public struct MiniCPMThemePalette: Sendable, Equatable {
    public static func == (lhs: MiniCPMThemePalette, rhs: MiniCPMThemePalette) -> Bool {
        lhs.theme.id == rhs.theme.id
    }

    private static let cachedByID: [String: MiniCPMThemePalette] = Dictionary(
        uniqueKeysWithValues: ThemeCatalog.all.map { ($0.id, MiniCPMThemePalette(theme: $0)) }
    )

    public static func palette(for themeID: String?) -> MiniCPMThemePalette {
        let resolved = ThemeCatalog.resolve(themeID)
        return cachedByID[resolved.id] ?? MiniCPMThemePalette(theme: resolved)
    }
    public let theme: Theme
    public let chrome, surface, raised, sunken: Color
    public let line, line2, control: Color
    public let ink, ink2, ink3, youWave: Color
    public let jade, jadeWave, jadeSoft, onJade: Color
    public let userBubble: Color
    public let cinnabar, cinnabarSoft, onCinnabar, amber, amberSoft, overlap: Color
    public let chartBlue, chartViolet, chartSage, chartSlate: Color

    public var usesThemePaper: Bool { theme.surfaces == .theme }

    public init(theme: Theme) {
        func color(_ role: ThemeRole) -> Color { Color(theme.assetName(role), bundle: .module) }
        func signal(_ name: String) -> Color { Color(name, bundle: .module) }
        self.theme = theme
        chrome = color(.chrome); surface = color(.surface); raised = color(.raised); sunken = color(.sunken)
        line = color(.line); line2 = color(.line2); control = color(.control)
        ink = color(.ink); ink2 = color(.ink2); ink3 = color(.ink3); youWave = color(.youWave)
        jade = color(.jade); jadeWave = color(.jadeWave); jadeSoft = color(.jadeSoft); onJade = color(.onJade)
        userBubble = color(.userBubble)
        cinnabar = signal("Cinnabar"); cinnabarSoft = signal("CinnabarSoft"); onCinnabar = signal("OnCinnabar")
        amber = signal("Amber"); amberSoft = signal("AmberSoft"); overlap = signal("Overlap")
        chartBlue = signal("ChartBlue"); chartViolet = signal("ChartViolet")
        chartSage = signal("ChartSage"); chartSlate = signal("ChartSlate")
    }
}

extension EnvironmentValues {
    @Entry public var minicpmTheme = MiniCPMThemePalette.palette(for: nil)
}

private struct ThemeModifier: ViewModifier {
    let themeID: String
    let appearance: AppAppearance
    let accentPreference: AccentPreference
    @State private var isMulticolor = UserDefaults.standard.object(forKey: "AppleAccentColor") == nil

    private var usesThemeTint: Bool {
        accentPreference == .theme || isMulticolor
    }

    private var scheme: ColorScheme? {
        switch appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    func body(content: Content) -> some View {
        let palette = MiniCPMThemePalette.palette(for: themeID)
        content
            .environment(\.minicpmTheme, palette)
            .preferredColorScheme(scheme)
            .tint(usesThemeTint ? palette.jade : nil)
            .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
                isMulticolor = UserDefaults.standard.object(forKey: "AppleAccentColor") == nil
            }
    }
}

private struct PaperBackground: ViewModifier {
    @Environment(\.minicpmTheme) private var theme

    func body(content: Content) -> some View {
        content.background {
            if theme.usesThemePaper { theme.surface.ignoresSafeArea() }
        }
    }
}

/// Keeps prominent model-color buttons readable in both active AND inactive macOS windows (fixing the
/// macOS dark-mode inactive-window contrast drop observed with `.borderedProminent` + dark `onJade`).
private struct ProminentPillButtonStyle: ButtonStyle {
    @Environment(\.minicpmTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let fills: Color?
    let labelColor: Color?

    func makeBody(configuration: Configuration) -> some View {
        let bg = isEnabled ? (fills ?? theme.jade) : theme.raised
        let fg = isEnabled ? (labelColor ?? theme.onJade) : theme.ink2
        configuration.label
            .foregroundStyle(fg)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(bg.opacity(configuration.isPressed ? 0.82 : 1.0), in: .capsule)
            .overlay {
                if !isEnabled {
                    Capsule()
                        .strokeBorder(theme.line, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    public func minicpmTheme(
        themeID: String,
        appearance: AppAppearance,
        accentPreference: AccentPreference = .system
    ) -> some View {
        modifier(ThemeModifier(themeID: themeID, appearance: appearance, accentPreference: accentPreference))
    }

    public func minicpmPaperBackground() -> some View {
        modifier(PaperBackground())
    }

    public func minicpmProminentPill(background: Color? = nil, foreground: Color? = nil) -> some View {
        buttonStyle(ProminentPillButtonStyle(fills: background, labelColor: foreground))
    }
}
