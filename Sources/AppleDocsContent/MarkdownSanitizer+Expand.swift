import Foundation

/// Single-line collapsed Markdown recovery helpers for ``MarkdownSanitizer`` (collapsed reference
/// definitions, collapsed GFM pipe tables, and collapsed bullet-link lists).
extension MarkdownSanitizer {
    /// Expands `[A]: https://... [B]: https://...` collapsed onto one line into one CommonMark
    /// reference definition per line.
    static func expandCollapsedRefDefsLine(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), trimmed.contains("]: ") else { return line }
        let entries = splitCollapsedRefDefs(trimmed)
        guard entries.count >= 2 else { return line }
        return entries.joined(separator: "\n")
    }

    static func splitCollapsedRefDefs(_ trimmed: String) -> [String] {
        var entries: [String] = []
        var cursor = trimmed.startIndex
        while cursor < trimmed.endIndex {
            while cursor < trimmed.endIndex, trimmed[cursor].isWhitespace {
                cursor = trimmed.index(after: cursor)
            }
            guard cursor < trimmed.endIndex, trimmed[cursor] == "[",
                let close = trimmed[cursor...].range(of: "]: ")
            else { return [] }
            let label = trimmed[trimmed.index(after: cursor) ..< close.lowerBound]
            guard !label.isEmpty, !label.contains("["), !label.contains("]") else { return [] }
            var destStart = close.upperBound
            while destStart < trimmed.endIndex, trimmed[destStart] == " " || trimmed[destStart] == "\t" {
                destStart = trimmed.index(after: destStart)
            }
            guard destStart < trimmed.endIndex else { return [] }
            var destEnd = destStart
            while destEnd < trimmed.endIndex, !trimmed[destEnd].isWhitespace {
                destEnd = trimmed.index(after: destEnd)
            }
            let dest = trimmed[destStart ..< destEnd]
            guard isLikelyLinkDestination(dest) else { return [] }
            entries.append("[\(label)]: \(dest)")
            cursor = destEnd
        }
        return entries
    }

    /// Expands `| Col1 | Col2 | | --- | --- | | v1 | v2 |` collapsed onto one line into a proper
    /// multi-line GFM pipe table.
    static func expandCollapsedTableLine(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|"), trimmed.hasSuffix("|"), trimmed.contains("| |") else {
            return line
        }
        // Split at `| |` row boundaries (respecting backtick code spans).
        let rows = splitTableRowBoundaries(trimmed)
        guard rows.count >= 2, isGFMTableSeparatorRow(rows[1]) else { return line }
        let expectedPipes = countPipes(in: rows[1])
        guard expectedPipes >= 3, rows.allSatisfy({ countPipes(in: $0) == expectedPipes }) else {
            return line
        }
        return rows.joined(separator: "\n")
    }

    private static func splitTableRowBoundaries(_ text: String) -> [String] {
        var rows: [String] = []
        var cur = ""
        var inCode = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "`" {
                inCode.toggle()
                cur.append(ch)
                i += 1
                continue
            }
            if !inCode, ch == "|", i + 1 < chars.count, chars[i + 1] == " " {
                var j = i + 1
                while j < chars.count, chars[j] == " " { j += 1 }
                if j < chars.count, chars[j] == "|" {
                    cur.append("|")
                    rows.append(cur.trimmingCharacters(in: .whitespaces))
                    cur = ""
                    i = j
                    continue
                }
            }
            cur.append(ch)
            i += 1
        }
        let tail = cur.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { rows.append(tail) }
        return rows
    }

    static func isGFMTableSeparatorRow(_ row: String) -> Bool {
        let t = row.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("|"), t.hasSuffix("|") else { return false }
        let cells = t.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { raw in
            let c = raw.trimmingCharacters(in: .whitespaces)
            guard c.count >= 3 else { return false }
            let core = c.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return core.count >= 1 && core.allSatisfy { $0 == "-" }
        }
    }

    private static func countPipes(in row: String) -> Int {
        var count = 0
        var inCode = false
        for ch in row {
            if ch == "`" { inCode.toggle() } else if !inCode, ch == "|" { count += 1 }
        }
        return count
    }

    /// Expands `- [Item 1][ref1] - [Item 2][ref2] ...` (or `- [Item 1](url1) - [Item 2](url2)`)
    /// collapsed onto one line into a proper multi-line Markdown bullet list.
    static func expandCollapsedBulletLinksLine(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- [") || trimmed.hasPrefix("* [") else { return line }
        let bullet: Character = trimmed.first ?? "-"
        let sep = " \(bullet) ["
        guard trimmed.contains(sep) else { return line }

        var items: [String] = []
        var rest = Substring(trimmed)
        while let idx = findNextBulletLinkSeparator(in: rest, separator: sep) {
            items.append(String(rest[..<idx]).trimmingCharacters(in: .whitespaces))
            rest = rest[rest.index(after: idx)...]
        }
        items.append(String(rest).trimmingCharacters(in: .whitespaces))
        guard items.count >= 2 else { return line }
        return items.joined(separator: "\n")
    }

    private static func findNextBulletLinkSeparator(
        in text: Substring,
        separator: String
    ) -> Substring.Index? {
        var search = text.startIndex
        while let r = text[search...].range(of: separator) {
            // Only split immediately after a closed Markdown link `]` or `)` so prose dashes aren't split.
            if r.lowerBound > text.startIndex {
                let prev = text[text.index(before: r.lowerBound)]
                if prev == "]" || prev == ")" || prev == "." || prev == "`" {
                    return r.lowerBound
                }
            }
            search = r.upperBound
        }
        return nil
    }

    /// Collects all unique CommonMark reference-link definitions (`[label]: destination`) from
    /// `texts` outside fenced code blocks, expanding collapsed single-line definitions first.
    public static func extractReferenceDefinitions(from texts: [String]) -> String {
        var defs: [String] = []
        var seen: Set<String> = []
        for rawText in texts where rawText.contains("]:") {
            let text = expandCollapsedMarkdown(rawText)
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("["),
                    let close = line.range(of: "]: "),
                    close.lowerBound > line.index(after: line.startIndex)
                else { continue }
                let label = line[line.index(after: line.startIndex) ..< close.lowerBound].lowercased()
                guard !label.contains("["), !label.contains("]"), seen.insert(label).inserted else { continue }
                let rest = line[close.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !rest.isEmpty, isLikelyLinkDestination(rest[...]) else { continue }
                defs.append(line)
            }
        }
        return defs.joined(separator: "\n")
    }

    /// Scans `texts` for Swift Evolution proposal references (`[SE-0300]`, `[...][SE-0300]`) whose
    /// 4-digit proposal numbers are not already defined in `existingDefinitions`.
    public static func unresolvedSEProposalNumbers(
        in texts: [String],
        existingDefinitions: String
    ) -> [String] {
        let lowerDefs = existingDefinitions.lowercased()
        var found: [String] = []
        var seen: Set<String> = []
        for text in texts where text.contains("[SE-") || text.contains("[se-") {
            var cursor = text.startIndex
            while let open = text[cursor...].firstIndex(of: "[") {
                let start = text.index(after: open)
                guard text.distance(from: start, to: text.endIndex) >= 8 else { break }
                let prefixEnd = text.index(start, offsetBy: 3)
                let numEnd = text.index(prefixEnd, offsetBy: 4)
                let closeIdx = numEnd
                if text[start ..< prefixEnd].lowercased() == "se-",
                    text[prefixEnd ..< numEnd].allSatisfy(\.isASCII),
                    text[prefixEnd ..< numEnd].allSatisfy(\.isNumber),
                    text[closeIdx] == "]"
                {
                    let num = String(text[prefixEnd ..< numEnd])
                    let defNeedle = "[se-\(num)]:"
                    if !lowerDefs.contains(defNeedle), seen.insert(num).inserted {
                        found.append(num)
                    }
                    cursor = text.index(after: closeIdx)
                } else {
                    cursor = start
                }
            }
        }
        return found
    }
}
