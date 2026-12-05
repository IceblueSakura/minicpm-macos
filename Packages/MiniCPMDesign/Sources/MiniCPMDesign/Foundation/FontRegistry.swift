import CoreText
import Foundation
import SwiftUI

public enum ReplyFont: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, sarasa, notoSerif
    public var id: String { rawValue }
}

/// Inspects installed open-source font families on macOS so settings and renderers report truthfully.
public enum FontRegistry {
    public static func isInstalled(_ font: ReplyFont) -> Bool {
        switch font {
        case .system: true
        case .sarasa: hasFamily(matching: "Sarasa Gothic SC")
        case .notoSerif: hasFamily(matching: "Noto Serif SC")
        }
    }

    public static func replyFont(_ pref: ReplyFont, size: CGFloat) -> Font {
        switch pref {
        case .system:
            return .system(size: size)
        case .sarasa:
            return hasFamily(matching: "Sarasa Gothic SC") ? .custom("Sarasa Gothic SC", size: size) : .system(size: size)
        case .notoSerif:
            return hasFamily(matching: "Noto Serif SC") ? .custom("Noto Serif SC", size: size) : .system(size: size)
        }
    }

    public static func codeFont(size: CGFloat = 13) -> Font {
        if hasFamily(matching: "JetBrains Mono") {
            return .custom("JetBrains Mono", size: size)
        }
        return .system(size: size, design: .monospaced)
    }

    private static func hasFamily(matching name: String) -> Bool {
        guard let families = CTFontManagerCopyAvailableFontFamilyNames() as? [String] else { return false }
        return families.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}
