import AemiMarkdown
import AppleDocsCore
import Foundation

/// Full CommonMark + GFM Markdown-to-HTML renderer backed by `g-cqd/AemiMarkdown` and `AemiLexers`.
///
/// Replaces ad-hoc line scanning with `AemiMarkdown`'s linear-time, spec-compliant CommonMark + GFM
/// parser, adding:
/// - `AemiLexers` semantic syntax highlighting (`.shiki span.hl-*`, zero inline `style=`, strict CSP safe).
/// - DocC callout asides (`> Note:`, `> Important:`, `> Tip:`, `> Experiment:`, `> Warning:`).
/// - DocC `<doc:Page#Section>` and `<#placeholder#>` support.
/// - Safe HTML stripping for raw HTML blocks/tags (GitHub README `<p align="center">`, `<br>`, comments)
///   so raw HTML never leaks as `&lt;p align=...&gt;` and never bypasses XSS sanitization.
/// - Safe relative link resolution (resolving `../...` against the current document's `sourceURL` or
///   canonical corpus key, and rejecting `javascript:` / `data:` / `vbscript:` schemes).
/// - Accessible responsive tables (`<div class="table-wrapper" tabindex="0" role="region" aria-label="Table">`
///   with `<thead>` + `<tbody>`, per Chrome Modern Web Guidance).
enum WebMarkdownBlockRenderer {
    struct Context: Sendable {
        let documentKey: String?
        let sourceURL: String?

        static let none = Self(documentKey: nil, sourceURL: nil)
    }

    static func render(_ text: String, context: Context = .none) -> String {
        let prepared = preprocess(text)
        let document = MarkdownParser.parse(Array(prepared.utf8))
        var emitter = WebMarkdownHTMLEmitter(document: document, context: context)
        return emitter.render()
    }

    static func renderInline(_ raw: some StringProtocol, context: Context = .none) -> String {
        let text = String(raw)
        guard !text.isEmpty else { return "" }
        let prepared = preprocess(text)
        let document = MarkdownParser.parse(Array(prepared.utf8))
        var emitter = WebMarkdownHTMLEmitter(document: document, context: context, inlineOnly: true)
        return emitter.render()
    }

    /// Expands `<doc:Page#Section>` references, wraps bare Markdown link targets containing spaces
    /// (`[text](a/b c)` → `[text](<a/b c>)` for CommonMark compatibility), and strips HTML comments.
    private static func preprocess(_ text: String) -> String {
        var out = stripHTMLComments(text)
        if out.contains("<doc:") {
            out = expandDocReferences(out)
        }
        if out.contains("](") {
            out = angleWrapSpacedDestinations(out)
        }
        return out
    }

    /// CommonMark §6.3 forbids raw spaces inside bare `(dest)` unless wrapped in `<dest>`.
    /// Wrapping bare destinations that contain spaces (and no quotes/newlines) preserves legacy
    /// DocC/archive links like `[Title](swibtui/view oneiew)`.
    private static func angleWrapSpacedDestinations(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var cursor = text.startIndex
        while let marker = text[cursor...].range(of: "](") {
            out += text[cursor ..< marker.upperBound]
            let destStart = marker.upperBound
            var idx = destStart
            var depth = 1
            while idx < text.endIndex, depth > 0 {
                let ch = text[idx]
                if ch == "\n" { break }
                if ch == "(" {
                    depth += 1
                } else if ch == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                idx = text.index(after: idx)
            }
            guard depth == 0 else {
                cursor = destStart
                continue
            }
            let dest = text[destStart ..< idx]
            if dest.contains(" "), !dest.hasPrefix("<"), !dest.contains("\""), !dest.contains("'") {
                out += "<\(dest)>"
            } else {
                out += dest
            }
            cursor = idx
        }
        out += text[cursor...]
        return out
    }

    private static func stripHTMLComments(_ text: String) -> String {
        guard text.contains("<!--") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var rest = Substring(text)
        while let open = rest.range(of: "<!--") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: "-->") else {
                return out
            }
            rest = rest[close.upperBound...]
        }
        out += rest
        return out
    }

    private static func expandDocReferences(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var rest = Substring(text)
        while let open = rest.range(of: "<doc:") {
            out += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.firstIndex(of: ">") else {
                out += rest[open.lowerBound...]
                return out
            }
            let rawRef = String(after[..<close])
            let parts = rawRef.split(separator: "#", maxSplits: 1)
            let page = String(parts[0])
            let section = parts.count > 1 ? String(parts[1]) : nil
            let label =
                if let section {
                    "\(humanizeDocSlug(page)) — \(humanizeDocSlug(section))"
                } else {
                    humanizeDocSlug(page)
                }
            let encoded = page.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? page
            out += "[\(label)](/search?q=\(encoded))"
            rest = after[after.index(after: close)...]
        }
        out += rest
        return out
    }

    private static func humanizeDocSlug(_ raw: String) -> String {
        var out = ""
        var prevLower = false
        for ch in raw {
            if ch == "-" || ch == "_" {
                out.append(" ")
                prevLower = false
            } else if ch.isUppercase, prevLower {
                out.append(" ")
                out.append(ch)
                prevLower = false
            } else {
                out.append(ch)
                prevLower = ch.isLowercase
            }
        }
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
