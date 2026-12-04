import AemiMarkdown
import Foundation

/// Leaf, link, image, code-block, and HTML-sanitization helpers for ``WebMarkdownHTMLEmitter``.
extension WebMarkdownHTMLEmitter {
    mutating func emitTextLeaf(_ raw: String, parent: NodeKind?) {
        if awaitingAsideCheck, parent == .paragraph {
            awaitingAsideCheck = false
            if let aside = parseAsidePrefix(raw), out.hasSuffix("<blockquote><p>") {
                out.removeLast("<blockquote><p>".count)
                if !blockquoteIsAsideStack.isEmpty {
                    blockquoteIsAsideStack[blockquoteIsAsideStack.count - 1] = true
                }
                out += "<aside><p><strong>\(WebHTMLRenderer.escapeHTML(aside.label)):</strong></p><p>"
                out += renderEscapedWithPlaceholders(aside.remainder)
                return
            }
        }
        out += parent == .codeSpan ? WebHTMLRenderer.escapeHTML(raw) : renderEscapedWithPlaceholders(raw)
    }

    mutating func flushPendingLink(for event: MarkdownEvent) {
        guard let pending = pendingLink else { return }
        if case .leaf(let node) = event, node.kind == .linkDestination || node.kind == .linkTitle { return }
        pendingLink = nil
        if let href = WebMarkdownLinkResolver.resolve(pending.destination, context: context) {
            let isExternal = href.hasPrefix("http://") || href.hasPrefix("https://")
            let rel = isExternal ? " rel=\"noopener noreferrer\"" : ""
            let titleAttr = pending.title.map { " title=\"\(WebHTMLRenderer.escapeHTML($0))\"" } ?? ""
            out += "<a href=\"\(WebHTMLRenderer.escapeHTML(href))\"\(titleAttr)\(rel)>"
            linkOpenStack.append(true)
        } else {
            linkOpenStack.append(false)
        }
    }

    mutating func emitAutolink(_ node: MarkdownNode) {
        let kind = stack.last?.payload ?? 0
        let raw = String(decoding: document.source[node.range], as: UTF8.self)
        let candidate = kind == 1 ? "mailto:\(raw)" : (kind == 2 ? "https://\(raw)" : raw)
        if let href = WebMarkdownLinkResolver.resolve(candidate, context: context) {
            let isExternal = href.hasPrefix("http://") || href.hasPrefix("https://")
            let rel = isExternal ? " rel=\"noopener noreferrer\"" : ""
            out += "<a href=\"\(WebHTMLRenderer.escapeHTML(href))\"\(rel)>\(WebHTMLRenderer.escapeHTML(raw))"
            linkOpenStack.append(true)
        } else {
            out += WebHTMLRenderer.escapeHTML(raw)
            linkOpenStack.append(false)
        }
    }

    mutating func handleImageEvent(_ event: MarkdownEvent) {
        switch event {
            case .enter(let node):
                imageDepth += 1
                if node.kind == .image { images.append(("", nil, "")) }
            case .exit(let node):
                imageDepth -= 1
                guard node.kind == .image else { return }
                let img = images.removeLast()
                if !images.isEmpty {
                    images[images.count - 1].alt += img.alt
                    return
                }
                if !stack.isEmpty { stack.removeLast() }
                if !img.alt.isEmpty { out += WebHTMLRenderer.escapeHTML(img.alt) }
            case .leaf(let node):
                guard !images.isEmpty else { return }
                let last = images.count - 1
                switch node.kind {
                    case .linkDestination where imageDepth == 1:
                        images[last].destination = String(decoding: document.decode(node.range), as: UTF8.self)
                    case .linkTitle where imageDepth == 1:
                        images[last].title = String(decoding: document.decode(node.range), as: UTF8.self)
                    case .text:
                        images[last].alt += String(decoding: document.source[node.range], as: UTF8.self)
                    case .entity:
                        images[last].alt += String(decoding: document.decode(node.range), as: UTF8.self)
                    case .softBreak, .hardBreak:
                        images[last].alt += " "
                    default: break
                }
        }
    }

    mutating func emitHighlightedCodeBlock() {
        let code = codeLines.joined(separator: "\n")
        let lang = codeInfo.flatMap { raw in
            let safe = raw.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "+" || $0 == "#" }
            return safe && !raw.isEmpty ? raw : nil
        }
        var placeholders: [String] = []
        let tokenized = replaceCodePlaceholders(code, into: &placeholders)
        var html = WebCodeHighlighter.renderCodeBlock(tokenized, language: lang)
        for (idx, name) in placeholders.enumerated() {
            html = html.replacing(
                "DoccPh\(idx)DoccPh",
                with: "<span class=\"placeholder\">\(WebHTMLRenderer.escapeHTML(name))</span>"
            )
        }
        out += html + "\n"
    }

    mutating func emitSanitizedInlineHTML(_ raw: String) {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "<br>" || lower == "<br/>" || lower == "<br />" {
            out += "<br>"
            return
        }
        if lower == "<sup>" || lower == "</sup>" || lower == "<sub>" || lower == "</sub>"
            || lower == "<kbd>" || lower == "</kbd>"
        {
            out += lower
            return
        }
        // Drop GitHub README layout/badge tags (`<img ...>`, `<a ...>`, `<p align=...>`, `<div ...>`)
        // silently; escape other inline angle-bracket snippets (`<b>`, `<T>`, `<script>`) visibly as text
        // so documentation prose mentioning HTML/XML tags keeps them intact and XSS-safe.
        let layoutPrefixes = [
            "<a ", "</a>", "<img ", "<p ", "</p>", "<div", "</div", "<span", "</span", "<picture", "</picture",
            "<source"
        ]
        if layoutPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return
        }
        out += WebHTMLRenderer.escapeHTML(raw)
    }

    mutating func emitSanitizedHTMLBlockLine(_ line: String) {
        var plain = ""
        var inTag = false
        for ch in line {
            if ch == "<" {
                inTag = true
            } else if ch == ">" {
                inTag = false
            } else if !inTag {
                plain.append(ch)
            }
        }
        let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            out += "<p>\(WebHTMLRenderer.escapeHTML(trimmed))</p>\n"
        }
    }

    private func parseAsidePrefix(_ firstText: String) -> (label: String, remainder: String)? {
        let trimmed = firstText.trimmingCharacters(in: .whitespaces)
        for label in ["Note", "Important", "Tip", "Experiment", "Warning"] where trimmed.hasPrefix("\(label):") {
            let rest = String(trimmed.dropFirst(label.count + 1)).trimmingCharacters(in: .whitespaces)
            return (label, rest)
        }
        return nil
    }

    private func renderEscapedWithPlaceholders(_ raw: String) -> String {
        let escaped = WebHTMLRenderer.escapeHTML(raw)
        guard escaped.contains("&lt;#") else { return escaped }
        var result = ""
        var rest = Substring(escaped)
        while let open = rest.range(of: "&lt;#") {
            result += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "#&gt;") else {
                result += rest[open.lowerBound...]
                return result
            }
            result += "<span class=\"placeholder\">\(after[..<close.lowerBound])</span>"
            rest = after[close.upperBound...]
        }
        result += rest
        return result
    }

    private func replaceCodePlaceholders(_ code: String, into placeholders: inout [String]) -> String {
        guard code.contains("<#") else { return code }
        var result = ""
        var rest = Substring(code)
        while let open = rest.range(of: "<#") {
            result += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "#>"), !after[..<close.lowerBound].contains("\n") else {
                result += rest[open.lowerBound...]
                return result
            }
            let idx = placeholders.count
            placeholders.append(String(after[..<close.lowerBound]))
            result += "DoccPh\(idx)DoccPh"
            rest = after[close.upperBound...]
        }
        result += rest
        return result
    }
}
