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
    static func renderStructuredSection(kind: String, heading: String?, contentJSON: String) -> String? {
        guard let root = try? AemiJSON.parse(Array(contentJSON.utf8)).root,
            let items = root.array, !items.isEmpty
        else { return nil }
        switch kind {
            case "parameters":
                return renderParameters(items)
            case "properties":
                return renderProperties(items, heading: heading ?? "Properties")
            case "rest_endpoint":
                return renderRestEndpoint(items, heading: heading ?? "URL")
            case "rest_parameters":
                return renderRestParameters(items, heading: heading ?? "Parameters")
            case "rest_responses":
                return renderRestResponses(items, heading: heading ?? "Response Codes")
            case "possible_values":
                return renderPossibleValues(items, heading: heading ?? "Possible Values")
            case "discussion":
                guard items.allSatisfy({ $0["type"].string != nil }) else { return nil }
                let label = heading ?? "Overview"
                let filtered = skipDuplicateHeading(items, heading: label)
                let body = renderBlocks(filtered, depth: 0)
                guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return
                    "<section id=\"\(WebHTMLRenderer.slugify(label))\"><h2>\(WebHTMLRenderer.escapeHTML(label))</h2>\(body)</section>"
            default:
                return nil
        }
    }

    private static func renderParameters(_ items: [JSON]) -> String {
        let rows = items.map { item -> String in
            let name = WebHTMLRenderer.escapeHTML(item["name"].string ?? "Value")
            let body = renderBlocks(item["content"].array ?? [], depth: 0)
            return "<li><strong>\(name)</strong>: \(body)</li>"
        }
        return "<section id=\"parameters\"><h2>Parameters</h2><ul>\(rows.joined())</ul></section>"
    }

    private static func renderProperties(_ items: [JSON], heading: String) -> String {
        let rows = items.map { item -> String in
            let name = WebHTMLRenderer.escapeHTML(item["name"].string ?? "")
            let req = item["required"].bool == true ? " <span class=\"badge badge-required\">Required</span>" : ""
            let typeHTML = renderTypeTokens(item["type"].array ?? [])
            let desc = renderBlocks(item["content"].array ?? [], depth: 0)
            return "<tr><td><code>\(name)</code>\(req)</td><td>\(typeHTML)</td><td>\(desc)</td></tr>"
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<table class=\"properties-table\"><thead><tr><th>Name</th><th>Type</th><th>Description</th></tr></thead>"
            + "<tbody>\(rows.joined())</tbody></table></section>"
    }

    private static func renderRestEndpoint(_ tokens: [JSON], heading: String) -> String {
        let spans = tokens.map { token -> String in
            let text = WebHTMLRenderer.escapeHTML(token["text"].string ?? "")
            switch token["kind"].string {
                case "method": return "<span class=\"rest-method\">\(text)</span>"
                case "baseURL": return "<span class=\"rest-base-url\">\(text)</span>"
                case "path": return "<span class=\"rest-path\">\(text)</span>"
                case "parameter": return "<span class=\"rest-param\">\(text)</span>"
                default: return text
            }
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<pre class=\"rest-endpoint\"><code>\(spans.joined())</code></pre></section>"
    }

    private static func renderRestParameters(_ items: [JSON], heading: String) -> String {
        let rows = items.map { item -> String in
            let name = WebHTMLRenderer.escapeHTML(item["name"].string ?? "")
            let badge =
                item["required"].bool == true
                ? "<span class=\"badge badge-required\">Required</span>"
                : "<span class=\"badge badge-optional\">Optional</span>"
            let typeHTML = renderTypeTokens(item["type"].array ?? [])
            let desc = renderBlocks(item["content"].array ?? [], depth: 0)
            return "<tr><td><code>\(name)</code> \(badge)</td><td>\(typeHTML)</td><td>\(desc)</td></tr>"
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<table class=\"params-table\"><thead><tr><th>Name</th><th>Type</th><th>Description</th></tr></thead>"
            + "<tbody>\(rows.joined())</tbody></table></section>"
    }

    private static func renderRestResponses(_ items: [JSON], heading: String) -> String {
        let rows = items.map { item -> String in
            let status = WebHTMLRenderer.escapeHTML(
                item["status"].int.map(String.init) ?? item["status"].string ?? ""
            )
            let reason = WebHTMLRenderer.escapeHTML(item["reason"].string ?? "")
            let mime =
                item["mimeType"].string
                .map {
                    "<div class=\"rest-mime\">Content-Type: \(WebHTMLRenderer.escapeHTML($0))</div>"
                } ?? ""
            let typeHTML = renderTypeTokens(item["type"].array ?? [])
            let desc = renderBlocks(item["content"].array ?? [], depth: 0)
            return
                "<tr><td><strong>\(status)</strong></td><td>\(reason)\(mime)</td><td>\(typeHTML)</td><td>\(desc)</td></tr>"
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<table class=\"responses-table\"><thead><tr><th>Status</th><th>Reason</th><th>Type</th><th>Description</th></tr></thead>"
            + "<tbody>\(rows.joined())</tbody></table></section>"
    }

    private static func renderPossibleValues(_ items: [JSON], heading: String) -> String {
        let rows = items.map { item -> String in
            let name = WebHTMLRenderer.escapeHTML(item["name"].string ?? "")
            let desc = renderBlocks(item["content"].array ?? [], depth: 0)
            return "<dt><code>\(name)</code></dt><dd>\(desc)</dd>"
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<dl class=\"possible-values\">\(rows.joined())</dl></section>"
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
