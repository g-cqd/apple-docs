import Foundation

/// Plain-text catalog/search abstract extraction for ``MarkdownSanitizer``.
extension MarkdownSanitizer {
    /// Converts a raw abstract string (which may contain HTML comments, raw HTML tags, DocC
    /// `<doc:...>` references, or inline Markdown formatting) into clean single-line plain text,
    /// returning `nil` if nothing meaningful remains.
    public static func extractPlainAbstract(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var s = stripHTMLComments(raw)
        s = replaceDelimited(in: s, open: "<doc:", close: ">") { target in
            let last = target.split(separator: "/").last.map(String.init) ?? String(target)
            return last.replacing("#", with: " — ").replacing("-", with: " ")
        }
        s = stripHTMLTags(s)
        s = stripInlineMarkdownLinks(s)
        s = s.replacing("@@FENCE", with: "").replacing("@@/FENCE", with: "")
        s = s.replacing("**", with: "").replacing("__", with: "").replacing("`", with: "")
        var trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("#") || trimmed.hasPrefix(">") {
            trimmed = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            trimmed = String(trimmed.dropFirst(2))
        }
        let collapsed = trimmed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func stripHTMLTags(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var inTag = false
        for ch in text {
            if ch == "<" {
                inTag = true
                continue
            }
            if ch == ">" {
                inTag = false
                continue
            }
            if !inTag { out.append(ch) }
        }
        return out
    }

    private static func stripInlineMarkdownLinks(_ text: String) -> String {
        guard text.contains("[") else { return text }
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "[", let closeB = text[text.index(after: i)...].firstIndex(of: "]") {
                let afterB = text.index(after: closeB)
                if afterB < text.endIndex, text[afterB] == "(" || text[afterB] == "[" {
                    let closeChar: Character = text[afterB] == "(" ? ")" : "]"
                    if let endTarget = text[text.index(after: afterB)...].firstIndex(of: closeChar) {
                        out += text[text.index(after: i) ..< closeB]
                        i = text.index(after: endTarget)
                        continue
                    }
                }
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }
}
