import AemiJSONCore
import AppleDocsCore
import Foundation

/// Block and inline DocC content-node walkers for ``WebDocCRenderer``.
// @dl:disable -- DocC block and inline AST tag walkers
extension WebDocCRenderer {
    static func renderBlocks(_ nodes: [JSON], depth: Int, rewrittenLinks: [String: String] = [:]) -> String {
        guard depth <= 128 else { return "" }
        return nodes.map { renderBlock($0, depth: depth, rewrittenLinks: rewrittenLinks) }.joined()
    }

    private static func renderBlock(_ node: JSON, depth: Int, rewrittenLinks: [String: String]) -> String {
        guard let type = node["type"].string else { return "" }
        switch type {
            case "paragraph":
                return
                    "<p>\(renderInlines(node["inlineContent"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks))</p>"
            case "heading":
                return renderHeadingBlock(node, depth: depth, rewrittenLinks: rewrittenLinks)
            case "codeListing":
                let lang = node["syntax"].string ?? "swift"
                let code = (node["code"].array ?? []).compactMap(\.string).joined(separator: "\n")
                return WebCodeHighlighter.renderCodeBlock(code, language: lang)
            case "unorderedList", "orderedList":
                let tag = type == "orderedList" ? "ol" : "ul"
                let items = (node["items"].array ?? [])
                    .map {
                        "<li>\(renderBlocks($0["content"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks))</li>"
                    }
                return "<\(tag)>\(items.joined())</\(tag)>"
            case "aside":
                let style = WebHTMLRenderer.escapeHTML(node["style"].string ?? "Note")
                let inner = renderBlocks(node["content"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks)
                return "<aside><p><strong>\(style):</strong></p>\(inner)</aside>"
            case "table":
                return renderTable(node, depth: depth, rewrittenLinks: rewrittenLinks)
            case "termList":
                let items = (node["items"].array ?? [])
                    .map { item -> String in
                        let term = renderInlines(
                            item["term"]["inlineContent"].array ?? [],
                            depth: depth + 1,
                            rewrittenLinks: rewrittenLinks
                        )
                        let def = renderBlocks(
                            item["definition"]["content"].array ?? [],
                            depth: depth + 1,
                            rewrittenLinks: rewrittenLinks
                        )
                        return "<dt>\(term)</dt><dd>\(def)</dd>"
                    }
                return "<dl>\(items.joined())</dl>"
            case "links":
                return renderLinksBlock(node["items"].array ?? [])
            default:
                if let content = node["content"].array {
                    return renderBlocks(content, depth: depth + 1, rewrittenLinks: rewrittenLinks)
                }
                if let inlines = node["inlineContent"].array {
                    return "<p>\(renderInlines(inlines, depth: depth + 1, rewrittenLinks: rewrittenLinks))</p>"
                }
                if let text = node["text"].string { return "<p>\(WebHTMLRenderer.escapeHTML(text))</p>" }
                return ""
        }
    }

    private static func renderLinksBlock(_ items: [JSON]) -> String {
        let rows = items.map { item -> String in
            if let key = item["_resolvedKey"].string, !key.isEmpty {
                let title = WebHTMLRenderer.escapeHTML(item["_resolvedTitle"].string ?? key)
                return "<li><a href=\"\(WebHTMLRenderer.escapeHTML(WebDocPath.href(key)))\">\(title)</a></li>"
            }
            let label = item["title"].string ?? item.string ?? ""
            return "<li>\(WebHTMLRenderer.escapeHTML(label))</li>"
        }
        return "<ul>\(rows.joined())</ul>"
    }

    private static func renderHeadingBlock(_ node: JSON, depth: Int, rewrittenLinks: [String: String]) -> String {
        let level = max(2, min(node["level"].int ?? 3, 6))
        let text =
            node["text"].string.map(WebHTMLRenderer.escapeHTML)
            ?? renderInlines(node["inlineContent"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks)
        let anchor = node["anchor"].string.map { " id=\"\(WebHTMLRenderer.escapeHTML($0))\"" } ?? ""
        return "<h\(level)\(anchor)>\(text)</h\(level)>"
    }

    private static func renderTable(_ node: JSON, depth: Int, rewrittenLinks: [String: String]) -> String {
        let rows = node["rows"].array ?? []
        guard !rows.isEmpty else { return "" }
        let header = node["header"].string ?? "none"
        var parts = ["<table>"]
        for (idx, row) in rows.enumerated() {
            let cells = row.array ?? row["cells"].array ?? []
            let isHead = (header == "row" || header == "both") && idx == 0
            let tag = isHead ? "th" : "td"
            if isHead { parts.append("<thead>") }
            if !isHead, idx == 1, header != "none" { parts.append("<tbody>") }
            parts.append("<tr>")
            for cell in cells {
                let nodes = cell["content"].array ?? cell.array ?? []
                parts.append(
                    "<\(tag)>\(renderBlocks(nodes, depth: depth + 1, rewrittenLinks: rewrittenLinks))</\(tag)>"
                )
            }
            parts.append("</tr>")
            if isHead { parts.append("</thead>") }
        }
        if header != "none", rows.count > 1 { parts.append("</tbody>") }
        parts.append("</table>")
        return parts.joined()
    }

    static func renderInlines(_ nodes: [JSON], depth: Int, rewrittenLinks: [String: String] = [:]) -> String {
        guard depth <= 128 else { return "" }
        return nodes.map { renderInline($0, depth: depth, rewrittenLinks: rewrittenLinks) }.joined()
    }

    private static func renderInline(_ node: JSON, depth: Int, rewrittenLinks: [String: String]) -> String {
        guard let type = node["type"].string else { return "" }
        switch type {
            case "text":
                return WebHTMLRenderer.escapeHTML(node["text"].string ?? "")
            case "codeVoice":
                return "<code>\(WebHTMLRenderer.escapeHTML(node["code"].string ?? ""))</code>"
            case "emphasis", "newTerm":
                return
                    "<em>\(renderInlines(node["inlineContent"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks))</em>"
            case "strong", "inlineHead":
                return
                    "<strong>\(renderInlines(node["inlineContent"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks))</strong>"
            case "superscript":
                return
                    "<sup>\(renderInlines(node["inlineContent"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks))</sup>"
            case "subscript":
                return
                    "<sub>\(renderInlines(node["inlineContent"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks))</sub>"
            case "strikethrough":
                return
                    "<s>\(renderInlines(node["inlineContent"].array ?? [], depth: depth + 1, rewrittenLinks: rewrittenLinks))</s>"
            case "reference":
                if let key = node["_resolvedKey"].string, !key.isEmpty {
                    let title = WebHTMLRenderer.escapeHTML(node["_resolvedTitle"].string ?? key)
                    return "<a href=\"\(WebHTMLRenderer.escapeHTML(WebDocPath.href(key)))\">\(title)</a>"
                }
                let fallback = node["_resolvedTitle"].string ?? node["identifier"].string ?? ""
                return "<code>\(WebHTMLRenderer.escapeHTML(fallback))</code>"
            case "link":
                let title = WebHTMLRenderer.escapeHTML(node["title"].string ?? node["destination"].string ?? "")
                if let key = node["_resolvedKey"].string, !key.isEmpty {
                    return "<a href=\"\(WebHTMLRenderer.escapeHTML(WebDocPath.href(key)))\">\(title)</a>"
                }
                if let dest = node["destination"].string {
                    let (base, frag) = WebCorpusLinkRewriter.splitBaseAndFragment(dest)
                    if let internalHref = rewrittenLinks[base] {
                        return "<a href=\"\(WebHTMLRenderer.escapeHTML(internalHref + frag))\">\(title)</a>"
                    }
                    if isSafeHref(dest) {
                        return
                            "<a href=\"\(WebHTMLRenderer.escapeHTML(dest))\" rel=\"noopener noreferrer\">\(title)</a>"
                    }
                }
                return title
            default:
                if let inlines = node["inlineContent"].array {
                    return renderInlines(inlines, depth: depth + 1, rewrittenLinks: rewrittenLinks)
                }
                if let text = node["text"].string { return WebHTMLRenderer.escapeHTML(text) }
                return ""
        }
    }

    // @dl:enable
    private static func isSafeHref(_ href: String) -> Bool {
        let lower = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("/")
            || lower.hasPrefix("#")
    }
}
