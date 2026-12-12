import Foundation

/// Supported interface languages (`copy-i18n.md`: `zh-Hans` source + `en`; traditional variants left for community).
public enum AppInterfaceLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    public var id: String { rawValue }

    /// Language list displays each language in its own name (`copy-i18n.md`).
    public var nativeDisplayName: String {
        switch self {
        case .system: CoreL10n.string("跟随系统")
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }

    /// Resolves to the active `Locale` (`zh-Hans` or `en`), reading macOS global preferred languages for `.system`
    /// so switching back to `.system` live ignores any app-domain `AppleLanguages` value saved earlier in the run.
    public var effectiveLocale: Locale {
        switch self {
        case .zhHans:
            return Locale(identifier: "zh-Hans")
        case .en:
            return Locale(identifier: "en")
        case .system:
            return Self.resolveSystemLocale()
        }
    }

    /// Parses launch flags or persisted values gracefully (accepting `"zh"`, `"zh-CN"`, `"en-US"`, etc.).
    public init(persistedRawValue: String?) {
        guard let raw = persistedRawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            self = .system
            return
        }
        let lower = raw.lowercased()
        if lower == "system" || lower == "auto" {
            self = .system
        } else if lower.hasPrefix("en") {
            self = .en
        } else if lower.hasPrefix("zh") {
            self = .zhHans
        } else {
            self = .system
        }
    }

    public static func resolveSystemLocale(
        preferredLanguages: [String]? = nil
    ) -> Locale {
        let langs = preferredLanguages
            ?? (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String])
            ?? Locale.preferredLanguages
        for tag in langs {
            let lower = tag.lowercased()
            if lower.hasPrefix("zh") { return Locale(identifier: "zh-Hans") }
            if lower.hasPrefix("en") { return Locale(identifier: "en") }
        }
        return Locale(identifier: "zh-Hans")
    }
}

/// Thread-safe localization helper for `String`-returning Core / Media / UI / App helpers.
/// Defaults to `zh-Hans` (the package `defaultLocalization`) so headless unit tests are deterministic on any host;
/// `MiniCPMApp` synchronizes it with `AppPreferences.appLanguage` on launch and on every live change.
public enum CoreL10n: Sendable {
    @TaskLocal private static var taskLocaleOverride: Locale?
    private nonisolated(unsafe) static var _localeOverride: Locale = Locale(identifier: "zh-Hans")
    private static let lock = NSLock()

    public static var effectiveLocale: Locale {
        taskLocaleOverride ?? lock.withLock { _localeOverride }
    }

    public static func setLocaleOverride(_ locale: Locale) {
        lock.withLock { _localeOverride = locale }
    }

    /// Task-local scoped override for parallel-safe testing and formatting without mutating global app locale.
    public static func withLocale<T>(_ locale: Locale, _ body: () throws -> T) rethrows -> T {
        try $taskLocaleOverride.withValue(locale, operation: body)
    }

    /// Resolves a localized string from `bundle` (defaults to `MiniCPMDuplexCore`'s `.module`).
    public static func string(
        _ keyAndValue: String.LocalizationValue,
        bundle: Bundle? = nil,
        comment: StaticString? = nil
    ) -> String {
        let resolvedBundle = bundle ?? .module
        var resource = LocalizedStringResource(
            keyAndValue,
            bundle: .atURL(resolvedBundle.bundleURL),
            comment: comment
        )
        resource.locale = effectiveLocale
        return String(localized: resource)
    }
}
