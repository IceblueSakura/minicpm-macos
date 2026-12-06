import Foundation

/// Single placeholder config for external legal and support links (docs/04-privacy.md P0).
/// Replace all placeholder values together before public distribution.
public enum AppLinks {
    public static let isPlaceholder = true

    public static let privacyURL = URL(string: "https://example.com/minicpm/privacy")!
    public static let termsURL = URL(string: "https://example.com/minicpm/terms")!
    public static let supportURL = URL(string: "https://example.com/minicpm/support")!
    public static let accessibilityURL = URL(string: "https://example.com/minicpm/accessibility")!
    public static let contactEmail = "support@example.com"
}
