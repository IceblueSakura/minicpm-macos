import CoreText
import Foundation
import SwiftUI

public enum ReplyFont: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, sarasa, notoSerif
    public var id: String { rawValue }
}

/// Resolves open-source font families installed on macOS with cached family lookup.
public enum FontRegistry {
    private static let availableFamilies: Set<String> = {
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        return Set(families.map { $0.lowercased() })
    }()

    public static func replyFont(_ pref: ReplyFont, size: CGFloat) -> Font {
        switch pref {
        case .system:
            return .system(size: size)
        case .sarasa:
            return availableFamilies.contains("sarasa gothic sc") ? .custom("Sarasa Gothic SC", size: size) : .system(size: size)
        case .notoSerif:
            return availableFamilies.contains("noto serif sc") ? .custom("Noto Serif SC", size: size) : .system(size: size)
        }
    }

    public static func codeFont(size: CGFloat = 13) -> Font {
        if availableFamilies.contains("jetbrains mono") {
            return .custom("JetBrains Mono", size: size)
        }
        return .system(size: size, design: .monospaced)
    }
}
