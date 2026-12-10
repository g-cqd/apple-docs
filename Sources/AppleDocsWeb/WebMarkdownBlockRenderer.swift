import AemiMarkdown
import AppleDocsContent
import AppleDocsCore
import Foundation

/// Full CommonMark + GFM Markdown-to-HTML renderer backed by `g-cqd/AemiMarkdown` and `AemiLexers`.
///
/// Features:
/// - `AemiMarkdown`'s linear-time, spec-compliant CommonMark + GFM parser (including cross-section
///   reference-style links `[label][ref]` / `[ref]` whose definitions live in another section).
/// - `AemiLexers` semantic syntax highlighting (`.shiki span.hl-*`, zero inline `style=`, strict CSP safe),
///   plus lightweight `diff` line highlighting (`diff-add` / `diff-del` / `diff-hunk`).
/// - DocC callout asides (`> Note:`, `> Important:`, `> Tip:`, `> Experiment:`, `> Warning:`).
/// - DocC `<doc:Page#Section>` and `<#placeholder#>` support.
/// - Legacy Bun `@@FENCE ... @@/FENCE` artifact cleanup, HTML comment stripping, and raw HTML sanitization.
/// - Safe relative link resolution against `sourceURL` or canonical corpus key.
/// - Accessible responsive tables (`<div class="table-wrapper" tabindex="0" role="region" aria-label="Data table">`).
enum WebMarkdownBlockRenderer {
    struct Context: Sendable {
        let documentKey: String?
        let sourceURL: String?
        /// Document-wide Markdown reference link definitions (`[id]: url`) collected across all sections so
        /// `[upcoming features][SE-0362]` in section 1 resolves when `[SE-0362]: https://…` is in section 10.
        let referenceDefinitions: String

        init(documentKey: String? = nil, sourceURL: String? = nil, referenceDefinitions: String = "") {
            self.documentKey = documentKey
            self.sourceURL = sourceURL
            self.referenceDefinitions = referenceDefinitions
        }

        static let none = Self()
    }

    /// Scans all section Markdown strings for CommonMark link reference definitions (`[label]: destination`).
    static func extractReferenceDefinitions(from texts: [String]) -> String {
        var defs: [String] = []
        var seen: Set<String> = []
        for rawText in texts where rawText.contains("]:") {
            let text = MarkdownSanitizer.expandCollapsedMarkdown(rawText)
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("["),
                    let close = line.range(of: "]: "),
                    close.lowerBound > line.index(after: line.startIndex)
                else { continue }
                let label = line[line.index(after: line.startIndex) ..< close.lowerBound].lowercased()
                guard !label.contains("["), !label.contains("]"), seen.insert(label).inserted else { continue }
                let rest = line[close.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !rest.isEmpty, MarkdownSanitizer.isLikelyLinkDestination(rest[...]) else { continue }
                defs.append(line)
            }
        }
        return defs.joined(separator: "\n")
    }

    static func render(_ text: String, context: Context = .none) -> String {
        let prepared = attachReferenceDefinitions(preprocess(text), from: context)
        let document = MarkdownParser.parse(Array(prepared.utf8))
        var emitter = WebMarkdownHTMLEmitter(document: document, context: context)
        return emitter.render()
    }

    static func renderInline(_ raw: some StringProtocol, context: Context = .none) -> String {
        let text = String(raw)
        guard !text.isEmpty else { return "" }
        let prepared = attachReferenceDefinitions(preprocess(text), from: context)
        let document = MarkdownParser.parse(Array(prepared.utf8))
        var emitter = WebMarkdownHTMLEmitter(document: document, context: context, inlineOnly: true)
        return emitter.render()
    }

    /// Renders sanitized inline Markdown (`<code>`, `<strong>`, `<em>`) for catalog/search card
    /// descriptions without emitting nested `<a>` anchors or HTML comments.
    static func renderInlineCatalogSummary(_ raw: some StringProtocol) -> String {
        let cleaned = MarkdownSanitizer.stripHTMLComments(String(raw))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !cleaned.isEmpty else { return "" }
        let html = renderInline(cleaned)
        return stripAnchorTags(html).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripAnchorTags(_ html: String) -> String {
        guard html.contains("<a ") || html.contains("</a>") else { return html }
        var out = ""
        out.reserveCapacity(html.count)
        var rest = Substring(html)
        while let open = rest.range(of: "<a ") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: ">") else { break }
            rest = rest[close.upperBound...]
        }
        out += rest
        return out.replacing("</a>", with: "")
    }

    private static func attachReferenceDefinitions(_ text: String, from context: Context) -> String {
        guard !context.referenceDefinitions.isEmpty, text.contains("[") else { return text }
        return text + "\n\n" + context.referenceDefinitions
    }

    /// Cleans legacy `@@FENCE` markers, strips HTML comments, expands `<doc:Page#Section>` references,
    /// and wraps bare spaced link targets (`[t](a b)` → `[t](<a b>)`) for CommonMark compliance.
    private static func preprocess(_ text: String) -> String {
        var out = MarkdownSanitizer.expandCollapsedMarkdown(text)
        if out.contains("@@FENCE") || out.contains("@@/FENCE") {
            out = cleanLegacyFenceMarkers(out)
        }
        if out.contains("<doc:") {
            out = expandDocReferences(out)
        }
        if out.contains("](") {
            out = angleWrapSpacedDestinations(out)
        }
        return out
    }

    static func replaceDelimited(
        in text: String,
        open openDelim: String,
        close closeDelim: String,
        transform: (Substring) -> String?
    ) -> String {
        MarkdownSanitizer.replaceDelimited(in: text, open: openDelim, close: closeDelim, transform: transform)
    }

    /// Converts leaked Bun v31 HTML-converter `@@FENCE ... @@/FENCE` tokens into inline code spans.
    private static func cleanLegacyFenceMarkers(_ text: String) -> String {
        replaceDelimited(in: text, open: "@@FENCE", close: "@@/FENCE") { inner in
            let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "" : "`\(trimmed)`"
        }
        .replacing("@@/FENCE", with: "")
    }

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
        replaceDelimited(in: text, open: "<!--", close: "-->") { _ in "" }
    }

    private static func expandDocReferences(_ text: String) -> String {
        replaceDelimited(in: text, open: "<doc:", close: ">") { rawRef in
            let parts = String(rawRef).split(separator: "#", maxSplits: 1)
            let page = String(parts[0])
            let section = parts.count > 1 ? String(parts[1]) : nil
            let label =
                if let section {
                    "\(WebHTMLRenderer.humanizeSlug(page)) — \(WebHTMLRenderer.humanizeSlug(section))"
                } else {
                    WebHTMLRenderer.humanizeSlug(page)
                }
            let encoded = page.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? page
            return "[\(label)](/search?q=\(encoded))"
        }
    }
}
