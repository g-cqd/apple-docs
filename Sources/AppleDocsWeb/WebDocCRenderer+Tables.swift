import AemiJSONCore
import AppleDocsCore
import Foundation

/// Structured DocC table & REST section renderers for ``WebDocCRenderer``.
// @dl:disable -- DocC properties, REST, response, and possible-value HTML tables
extension WebDocCRenderer {
    static func renderParameters(_ items: [JSON], rewrittenLinks: [String: String]) -> String {
        let rows = items.map { item -> String in
            let name = WebHTMLRenderer.escapeHTML(item["name"].string ?? "Value")
            let body = renderBlocks(item["content"].array ?? [], depth: 0, rewrittenLinks: rewrittenLinks)
            return "<li><strong>\(name)</strong>: \(body)</li>"
        }
        return "<section id=\"parameters\"><h2>Parameters</h2><ul>\(rows.joined())</ul></section>"
    }

    static func renderNamedFieldTable(
        _ items: [JSON],
        heading: String,
        tableClass: String,
        showOptionalBadge: Bool,
        rewrittenLinks: [String: String]
    ) -> String {
        let rows = items.map { item -> String in
            let name = WebHTMLRenderer.escapeHTML(item["name"].string ?? "")
            let badge: String
            if item["required"].bool == true {
                badge = " <span class=\"badge badge-required\">Required</span>"
            } else if showOptionalBadge {
                badge = " <span class=\"badge badge-optional\">Optional</span>"
            } else {
                badge = ""
            }
            let typeHTML = renderTypeTokens(item["type"].array ?? [])
            let desc = renderBlocks(item["content"].array ?? [], depth: 0, rewrittenLinks: rewrittenLinks)
            return "<tr><td><code>\(name)</code>\(badge)</td><td>\(typeHTML)</td><td>\(desc)</td></tr>"
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<table class=\"\(tableClass)\"><thead><tr><th>Name</th><th>Type</th><th>Description</th></tr></thead>"
            + "<tbody>\(rows.joined())</tbody></table></section>"
    }

    static func renderRestEndpoint(_ tokens: [JSON], heading: String) -> String {
        let spans = tokens.map { token -> String in
            let text = WebHTMLRenderer.escapeHTML(token["text"].string ?? "")
            switch token["kind"].string ?? "" {
                case "method": return "<span class=\"rest-method\">\(text)</span>"
                case "baseURL": return "<span class=\"rest-base-url\">\(text)</span>"
                case "path": return "<span class=\"rest-path\">\(text)</span>"
                case "parameter": return "<span class=\"rest-param\">\(text)</span>"
                default: return text
            }
        }
        return
            "<section id=\"\(WebHTMLRenderer.slugify(heading))\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<pre class=\"rest-endpoint\"><code>\(spans.joined())</code></pre></section>"
    }

    static func renderRestResponses(_ items: [JSON], heading: String, rewrittenLinks: [String: String]) -> String {
        let rows = items.map { item -> String in
            let status = item["status"].int.map(String.init) ?? ""
            let reason = WebHTMLRenderer.escapeHTML(item["reason"].string ?? "")
            let statusClass =
                if status.hasPrefix("2") { "status-2xx" } else if status.hasPrefix("4") {
                    "status-4xx"
                } else if status.hasPrefix("5") { "status-5xx" } else { "status-other" }
            let typeHTML = renderTypeTokens(item["type"].array ?? [])
            let desc = renderBlocks(item["content"].array ?? [], depth: 0, rewrittenLinks: rewrittenLinks)
            return
                "<tr><td><span class=\"badge \(statusClass)\">\(WebHTMLRenderer.escapeHTML(status)) \(reason)</span></td>"
                + "<td>\(typeHTML)</td><td>\(desc)</td></tr>"
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<table class=\"responses-table\"><thead><tr><th>Status</th><th>Type</th><th>Description</th></tr></thead>"
            + "<tbody>\(rows.joined())</tbody></table></section>"
    }

    static func renderPossibleValues(_ items: [JSON], heading: String, rewrittenLinks: [String: String]) -> String {
        let rows = items.map { item -> String in
            let name = WebHTMLRenderer.escapeHTML(item["name"].string ?? "")
            let desc = renderBlocks(item["content"].array ?? [], depth: 0, rewrittenLinks: rewrittenLinks)
            return "<tr><td><code>\(name)</code></td><td>\(desc)</td></tr>"
        }
        let id = WebHTMLRenderer.slugify(heading)
        return
            "<section id=\"\(id)\"><h2>\(WebHTMLRenderer.escapeHTML(heading))</h2>"
            + "<table class=\"values-table\"><thead><tr><th>Value</th><th>Description</th></tr></thead>"
            + "<tbody>\(rows.joined())</tbody></table></section>"
    }
}
