import AppleDocsCore
import Foundation

/// Inline Markdown rendering (`<doc:...>`, `[`code`](url)`, inline `` `code` ``, `<#placeholder#>`,
/// `**strong**`, `*em*`) for ``WebMarkdownBlockRenderer``.
extension WebMarkdownBlockRenderer {
    /// Escapes `raw` and applies `<doc:...>`, `[title](target)`, inline `` `code` ``, `<#placeholder#>`,
    /// `**strong**`, and `*em*` markup (links may wrap inline `` `code` `` titles).
    static func renderInline(_ raw: some StringProtocol) -> String {
        let strippedComments = stripInlineHTMLComments(String(raw))
        let expanded = expandDocReferences(strippedComments)
        return linkedAndCoded(Substring(expanded))
    }

    private static func stripInlineHTMLComments(_ text: String) -> String {
        guard text.contains("<!--") else { return text }
        var out = ""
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
        guard text.contains("<doc:") else { return text }
        var out = ""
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

    private static func linkedAndCoded(_ text: Substring) -> String {
        var out = ""
        var cursor = text.startIndex
        var plainStart = cursor
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "`" {
                let afterTick = text.index(after: cursor)
                if let close = text[afterTick...].firstIndex(of: "`") {
                    out += formatPlain(text[plainStart ..< cursor])
                    out += "<code>\(WebHTMLRenderer.escapeHTML(String(text[afterTick ..< close])))</code>"
                    cursor = text.index(after: close)
                    plainStart = cursor
                    continue
                }
            } else if ch == "[",
                let close = findClosingBracket(in: text, from: text.index(after: cursor)),
                text.index(after: close) < text.endIndex,
                text[text.index(after: close)] == "(",
                let end = matchingParenthesis(in: text, from: text.index(after: close))
            {
                let title = text[text.index(after: cursor) ..< close]
                let target = String(text[text.index(close, offsetBy: 2) ..< end])
                out += formatPlain(text[plainStart ..< cursor])
                if let href = resolveHref(target) {
                    let isExternal = href.hasPrefix("http://") || href.hasPrefix("https://")
                    let rel = isExternal ? " rel=\"noopener noreferrer\"" : ""
                    out += "<a href=\"\(WebHTMLRenderer.escapeHTML(href))\"\(rel)>\(linkedAndCoded(title))</a>"
                } else {
                    out += formatPlain(text[cursor ... end])
                }
                cursor = text.index(after: end)
                plainStart = cursor
                continue
            }
            cursor = text.index(after: cursor)
        }
        out += formatPlain(text[plainStart...])
        return out
    }

    private static func findClosingBracket(in text: Substring, from start: Substring.Index) -> Substring.Index? {
        var i = start
        var inCode = false
        while i < text.endIndex {
            let ch = text[i]
            if ch == "`" {
                inCode.toggle()
            } else if ch == "]", !inCode {
                return i
            } else if ch == "\n" {
                return nil
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func resolveHref(_ target: String) -> String? {
        let trimmed = target.trimmingASCIIWhitespace
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("/") || lower.hasPrefix("#") {
            return trimmed
        }
        if let key = try? DocumentKey(trimmed) {
            return WebDocPath.href(key.rawValue)
        }
        return nil
    }

    private static func formatPlain(_ segment: Substring) -> String {
        guard !segment.isEmpty else { return "" }
        let escaped = WebHTMLRenderer.escapeHTML(String(segment))
        return emphasize(renderPlaceholders(escaped))
    }

    private static func renderPlaceholders(_ escaped: String) -> String {
        guard escaped.contains("&lt;#") else { return escaped }
        var out = ""
        var rest = Substring(escaped)
        while let open = rest.range(of: "&lt;#") {
            out += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "#&gt;") else {
                out += rest[open.lowerBound...]
                return out
            }
            out += "<span class=\"placeholder\">\(after[..<close.lowerBound])</span>"
            rest = after[close.upperBound...]
        }
        out += rest
        return out
    }

    private static func matchingParenthesis(in text: Substring, from start: Substring.Index) -> Substring.Index? {
        var depth = 0
        var index = start
        while index < text.endIndex {
            switch text[index] {
                case "(": depth += 1
                case ")":
                    depth -= 1
                    if depth == 0 { return index }
                default: break
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func emphasize(_ escaped: String) -> String {
        let strong = toggle(escaped, marker: "**", open: "<strong>", close: "</strong>")
        return toggle(strong, marker: "*", open: "<em>", close: "</em>")
    }

    private static func toggle(_ text: String, marker: String, open: String, close: String) -> String {
        let parts = text.components(separatedBy: marker)
        guard parts.count >= 3 else { return text }
        var out = parts[0]
        let pairedCount = parts.count.isMultiple(of: 2) ? parts.count - 1 : parts.count
        for index in 1 ..< parts.count {
            if index >= pairedCount {
                out += marker + parts[index]
            } else {
                out += (index.isMultiple(of: 2) ? close : open) + parts[index]
            }
        }
        return out
    }
}
