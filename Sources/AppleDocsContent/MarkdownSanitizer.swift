import Foundation

/// Generalized, corpus-wide Markdown and abstract normalizer shared by ingestion
/// (`AppleDocsContent`) and web rendering (`AppleDocsWeb`).
public enum MarkdownSanitizer: Sendable {
    /// Replaces every `open ... close` delimited span in `text` via `transform`.
    public static func replaceDelimited(
        in text: String,
        open openDelim: String,
        close closeDelim: String,
        transform: (Substring) -> String?
    ) -> String {
        guard text.contains(openDelim) else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var rest = Substring(text)
        while let open = rest.range(of: openDelim) {
            out += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: closeDelim),
                let replacement = transform(after[..<close.lowerBound])
            else {
                out += rest[open.lowerBound...]
                return out
            }
            out += replacement
            rest = after[close.upperBound...]
        }
        out += rest
        return out
    }

    /// Whether `dest` looks like a CommonMark link destination (URL, path, fragment, or `.md`).
    public static func isLikelyLinkDestination(_ dest: Substring) -> Bool {
        dest.hasPrefix("http://") || dest.hasPrefix("https://") || dest.hasPrefix("/")
            || dest.hasPrefix("#") || dest.hasPrefix("<") || dest.hasPrefix(".")
            || dest.hasSuffix(".md")
    }

    /// Strips `<!-- ... -->` comments from arbitrary text (including unclosed trailing comments).
    public static func stripHTMLComments(_ text: String) -> String {
        guard text.contains("<!--") else { return text }
        var stripped = replaceDelimited(in: text, open: "<!--", close: "-->") { _ in "" }
        if let unclosed = stripped.range(of: "<!--") {
            stripped = String(stripped[..<unclosed.lowerBound])
        }
        return stripped
    }

    /// Strips `<!-- ... -->` comments outside fenced code blocks (` ``` ` / `~~~`), including
    /// multiline comments that contain code fences (such as Swift Book hidden test blocks).
    public static func stripHTMLCommentsOutsideFences(_ text: String) -> String {
        guard text.contains("<!--") else { return text }
        var out: [String] = []
        var fence = FenceTracker()
        var inComment = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if inComment {
                if let close = line.range(of: "-->") {
                    inComment = false
                    let tail = stripLineComments(String(line[close.upperBound...]), opensComment: &inComment)
                    if !tail.isEmpty { out.append(tail) }
                }
                continue
            }
            if fence.step(line) || fence.inFence {
                out.append(line)
                continue
            }
            if line.contains("<!--") {
                let cleaned = stripLineComments(line, opensComment: &inComment)
                if !cleaned.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cleaned) }
            } else {
                out.append(line)
            }
        }
        return out.joined(separator: "\n")
    }

    /// Removes bare DocC metadata/comment directive blocks (`@Metadata`, `@Options`, `@Comment`)
    /// outside fenced code blocks.
    public static func stripDocCDirectiveBlocks(_ text: String) -> String {
        guard text.contains("@Metadata") || text.contains("@Options") || text.contains("@Comment") else {
            return text
        }
        var out: [String] = []
        var fence = FenceTracker()
        var skipBraceDepth = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if skipBraceDepth == 0, fence.step(line) || fence.inFence {
                out.append(line)
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if skipBraceDepth > 0 {
                skipBraceDepth = max(0, skipBraceDepth + braceDelta(trimmed))
                continue
            }
            if trimmed.hasPrefix("@Metadata") || trimmed.hasPrefix("@Options") || trimmed.hasPrefix("@Comment") {
                skipBraceDepth = max(0, braceDelta(trimmed))
                continue
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// Generalized render-time & ingestion-time recovery for Markdown collapsed onto single lines
    /// (reference definitions, GFM pipe tables, and bullet link lists) outside code fences.
    public static func expandCollapsedMarkdown(_ text: String) -> String {
        let stripped = stripDocCDirectiveBlocks(stripHTMLCommentsOutsideFences(text))
        return mapOutsideFences(stripped) { chunk in
            chunk.split(separator: "\n", omittingEmptySubsequences: false)
                .map { rawLine -> String in
                    let line = String(rawLine)
                    var expanded = expandCollapsedRefDefsLine(line)
                    if expanded == line { expanded = expandCollapsedTableLine(line) }
                    if expanded == line { expanded = expandCollapsedBulletLinksLine(line) }
                    return expanded
                }
                .joined(separator: "\n")
        }
    }

    static func mapOutsideFences(_ text: String, transform: (String) -> String) -> String {
        var out: [String] = []
        var buf: [String] = []
        var fence = FenceTracker()
        func flushBuf() {
            guard !buf.isEmpty else { return }
            out.append(transform(buf.joined(separator: "\n")))
            buf.removeAll(keepingCapacity: true)
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if fence.step(line) {
                if fence.inFence { flushBuf() }
                out.append(line)
                continue
            }
            if fence.inFence { out.append(line) } else { buf.append(line) }
        }
        flushBuf()
        return out.joined(separator: "\n")
    }

    private struct FenceTracker {
        var inFence = false
        var fenceChar: Character = "`"

        mutating func step(_ line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let fc: Character? = trimmed.hasPrefix("```") ? "`" : (trimmed.hasPrefix("~~~") ? "~" : nil)
            guard let fc else { return false }
            if !inFence {
                inFence = true
                fenceChar = fc
                return true
            }
            if fc == fenceChar {
                inFence = false
                return true
            }
            return false
        }
    }

    private static func stripLineComments(_ line: String, opensComment: inout Bool) -> String {
        let cleaned = replaceDelimited(in: line, open: "<!--", close: "-->") { _ in "" }
        if let open = cleaned.range(of: "<!--") {
            opensComment = true
            return String(cleaned[..<open.lowerBound])
        }
        return cleaned
    }

    private static func braceDelta(_ line: String) -> Int {
        line.reduce(0) { $0 + ($1 == "{" ? 1 : ($1 == "}" ? -1 : 0)) }
    }
}
