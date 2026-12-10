import AemiJSONCore
import AppleDocsCore
import Foundation

/// Direct DocC structured JSON → HTML renderer matching Bun's `src/content/render-html/`
/// (semantic declaration tokens with type links, properties/REST/possible-values tables,
/// callout asides, code listings highlighted via `WebCodeHighlighter` / `AemiLexers`, and
/// rich inline markup).
enum WebDocCRenderer {
    private static let semanticKinds: Set<String> = [
        "keyword", "attribute", "typeIdentifier", "identifier",
        "genericParameter", "externalParam", "internalParam", "number"
    ]

    /// Renders a DocC `declaration` token array into `<pre class="decl-tokens"><code>…</code></pre>`
    /// when structured tokens are present, or falls back to `WebCodeHighlighter` (`AemiLexers`).
    static func renderDeclarationTokens(_ tokens: [JSON], language: String) -> String {
        let hasSemantic = tokens.contains { t in
            let k = t["kind"].string ?? ""
            return k == "typeIdentifier" || k == "keyword" || k == "attribute" || t["_resolvedKey"].string != nil
        }
        guard hasSemantic else {
            let code = joinTokenTexts(tokens).trimmingCharacters(in: .whitespacesAndNewlines)
            return WebCodeHighlighter.renderCodeBlock(code, language: language)
        }
        var out = ""
        var prevSemantic = false
        var prevText = ""
        for token in tokens {
            guard let raw = token["text"].string, !raw.isEmpty else { continue }
            let kind = token["kind"].string ?? "text"
            let isSemantic = semanticKinds.contains(kind)
            if isSemantic, prevSemantic, !prevText.hasSuffix("@") { out += " " }
            prevSemantic = isSemantic
            prevText = raw
            let escaped = WebHTMLRenderer.escapeHTML(raw)
            if let resolved = token["_resolvedKey"].string, !resolved.isEmpty,
                kind == "typeIdentifier" || kind == "attribute"
            {
                let href = WebDocPath.href(resolved)
                let cssClass = kind == "typeIdentifier" ? "decl-type" : "decl-keyword"
                out +=
                    "<a href=\"\(WebHTMLRenderer.escapeHTML(href))\" class=\"code-type-link\"><span class=\"\(cssClass)\">\(escaped)</span></a>"
                continue
            }
            switch kind {
                case "keyword", "attribute": out += "<span class=\"decl-keyword\">\(escaped)</span>"
                case "typeIdentifier": out += "<span class=\"decl-type\">\(escaped)</span>"
                case "identifier": out += "<span class=\"decl-identifier\">\(escaped)</span>"
                case "genericParameter": out += "<span class=\"decl-generic\">\(escaped)</span>"
                case "externalParam", "internalParam": out += "<span class=\"decl-param\">\(escaped)</span>"
                case "number": out += "<span class=\"decl-number\">\(escaped)</span>"
                default: out += escaped
            }
        }
        return "<pre class=\"decl-tokens\"><code>\(out)</code></pre>"
    }

    static func joinTokenTexts(_ tokens: [JSON]) -> String {
        var out = ""
        var prevSemantic = false
        var prevText = ""
        for token in tokens {
            guard let raw = token["text"].string, !raw.isEmpty else { continue }
            let isSemantic = semanticKinds.contains(token["kind"].string ?? "text")
            if isSemantic, prevSemantic, !prevText.hasSuffix("@") { out += " " }
            prevSemantic = isSemantic
            prevText = raw
            out += raw
        }
        return out
    }

    /// Renders a structured section (`parameters`, `properties`, `rest_endpoint`, `rest_parameters`,
    /// `rest_responses`, `possible_values`, `discussion`) from `contentJSON`, returning `nil` if
    /// the section should fall back to Markdown rendering.
    static func renderStructuredSection(
        kind: String,
        heading: String?,
        contentJSON: String,
        rewrittenLinks: [String: String] = [:]
    ) -> String? {
        guard let root = try? AemiJSON.parse(Array(contentJSON.utf8)).root,
            let items = root.array, !items.isEmpty
        else { return nil }
        switch kind {
            case "parameters":
                return renderParameters(items, rewrittenLinks: rewrittenLinks)
            case "properties":
                return renderNamedFieldTable(
                    items,
                    heading: heading ?? "Properties",
                    tableClass: "properties-table",
                    showOptionalBadge: false,
                    rewrittenLinks: rewrittenLinks
                )
            case "rest_endpoint":
                return renderRestEndpoint(items, heading: heading ?? "URL")
            case "rest_parameters":
                return renderNamedFieldTable(
                    items,
                    heading: heading ?? "Parameters",
                    tableClass: "params-table",
                    showOptionalBadge: true,
                    rewrittenLinks: rewrittenLinks
                )
            case "rest_responses":
                return renderRestResponses(items, heading: heading ?? "Response Codes", rewrittenLinks: rewrittenLinks)
            case "possible_values":
                return renderPossibleValues(
                    items,
                    heading: heading ?? "Possible Values",
                    rewrittenLinks: rewrittenLinks
                )
            case "discussion":
                guard items.allSatisfy({ $0["type"].string != nil }) else { return nil }
                let label = heading ?? "Overview"
                let filtered = skipDuplicateHeading(items, heading: label)
                let body = renderBlocks(filtered, depth: 0, rewrittenLinks: rewrittenLinks)
                guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return
                    "<section id=\"\(WebHTMLRenderer.slugify(label))\"><h2>\(WebHTMLRenderer.escapeHTML(label))</h2>\(body)</section>"
            default:
                return nil
        // @dl:disable -- DocC properties, REST, response, and possible-value HTML tables
        }
    }

    static func renderTypeTokens(_ tokens: [JSON]) -> String {
        tokens.map { token -> String in
            guard let raw = token["text"].string, !raw.isEmpty else { return "" }
            let escaped = WebHTMLRenderer.escapeHTML(raw)
            if token["kind"].string == "typeIdentifier" {
                if let resolved = token["_resolvedKey"].string, !resolved.isEmpty {
                    let href = "/docs/\(WebHTMLRenderer.escapeHTML(WebDocPath.safeKey(resolved)))/"
                    return "<a href=\"\(href)\" class=\"code-type-link\"><code>\(escaped)</code></a>"
                }
                return "<code>\(escaped)</code>"
            }
            return escaped
        }
        .joined()
        // @dl:enable
    }

    private static func skipDuplicateHeading(_ nodes: [JSON], heading: String) -> [JSON] {
        guard let first = nodes.first, first["type"].string == "heading" else { return nodes }
        let text = first["text"].string ?? ""
        if text.caseInsensitiveCompare(heading) == .orderedSame {
            return Array(nodes.dropFirst())
        }
        return nodes
    }
}
