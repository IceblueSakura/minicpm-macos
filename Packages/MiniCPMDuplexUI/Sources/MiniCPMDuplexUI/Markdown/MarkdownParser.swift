import Foundation

enum MarkdownBlock: Sendable {
    case heading(level: Int, String)
    case paragraph(String)
    case item(marker: String, String)
    case quote(String)
    case code(String)
    case table([[String]])

    private final class CachedBlocks: NSObject {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    private final class BlockCache: @unchecked Sendable {
        let cache: NSCache<NSString, CachedBlocks> = {
            let cache = NSCache<NSString, CachedBlocks>()
            cache.countLimit = 200
            return cache
        }()
    }

    private static let blockCache = BlockCache()

    static func cachedBlocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let hit = blockCache.cache.object(forKey: key) {
            return hit.blocks
        }
        let parsed = parse(text)
        blockCache.cache.setObject(CachedBlocks(parsed), forKey: key)
        return parsed
    }

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?
        var table: [String] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !table.isEmpty { blocks.append(.table(tableRows(table))) }
            paragraph = []
            table = []
        }

        for substring in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(substring)
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flush()
                if let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code = []
                }
            } else if code != nil {
                code?.append(raw)
            } else if line.isEmpty {
                flush()
            } else if line.hasPrefix("|") {
                table.append(line)
            } else if let heading = line.prefixMatch(of: /^(#{1,3})\s+(.+)$/) {
                flush()
                blocks.append(.heading(level: heading.1.count, String(heading.2)))
            } else if let item = line.prefixMatch(of: /^(\d+\.|[-*])\s+(.+)$/) {
                flush()
                blocks.append(.item(marker: item.1 == "-" || item.1 == "*" ? "•" : String(item.1), String(item.2)))
            } else if line.hasPrefix("> ") {
                flush()
                blocks.append(.quote(String(line.dropFirst(2))))
            } else {
                paragraph.append(line)
            }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    static func tableRows(_ lines: [String]) -> [[String]] {
        let rows = lines
            .filter { $0.wholeMatch(of: /\|?(\s*:?-+:?\s*\|)*\s*:?-+:?\s*\|?/) == nil }
            .map { line in
                var cells = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.first == "" { cells.removeFirst() }
                if cells.last == "" { cells.removeLast() }
                return cells
            }
        let width = rows.map(\.count).max() ?? 0
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }
}
