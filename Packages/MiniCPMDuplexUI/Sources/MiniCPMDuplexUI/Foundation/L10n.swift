import Foundation
import MiniCPMDuplexCore

/// Package-scoped `LocalizedStringResource` (`Bundle.module`) for SwiftUI views.
/// Automatically tracks SwiftUI's `@Environment(\.locale)` for live language switching.
func L(_ key: String.LocalizationValue, comment: StaticString? = nil) -> LocalizedStringResource {
    LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL), comment: comment)
}

/// Package-scoped `String` (`Bundle.module`) resolved through `CoreL10n.effectiveLocale`
/// for `String`-returning helpers, tooltips, accessibility values, and enum labels.
@usableFromInline
func LS(_ key: String.LocalizationValue, comment: StaticString? = nil) -> String {
    CoreL10n.string(key, bundle: .module, comment: comment)
}
