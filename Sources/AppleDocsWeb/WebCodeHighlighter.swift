import AemiKernel
public import AemiLexers
import Foundation

/// Fast, zero-inline-style HTML syntax highlighter powered by `AemiLexers` (`g-cqd/Aemi`).
///
/// Scans 22 languages in a single pass over UTF-8 bytes and wraps recognized tokens in compact
/// semantic `<span class="hl-...">` elements styled in `style.css` for both light and dark modes.
/// Because no inline `style="..."` attributes are emitted, pages remain compatible with strict
/// `style-src 'self'` Content-Security-Policy (improving on Shiki's inline CSS variable spans).
public enum WebCodeHighlighter: Sendable {
    /// Hard cap per block (256 KiB): larger listings fall back to escaped plain text.
    public static let byteLimit = 256 << 10

    /// Resolves a Markdown fence or DocC `syntax` tag (`"swift"`, `"occ"`, `"objc"`, `"metal"`, etc.)
    /// to an `AemiLexers.Language`, or `nil` when plain text.
    public static func language(for raw: String?) -> Language? {
        guard let raw else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if let mapped = extraAliases[key] { return mapped }
        if let byName = Language(name: key), byName != .plain { return byName }
        let byExt = Language(fileExtension: key)
        return byExt == .plain ? nil : byExt
    }

    // @dl:disable -- declarative language alias map
    private static let extraAliases: [String: Language] = [
        "occ": .objectiveC,
        "obj-c": .objectiveC,
        "metal": .cpp,
        "glsl": .c,
        "hlsl": .c,
        "console": .shell,
        "shellscript": .shell,
        "terminal": .shell,
        "xml": .html,
        "plist": .html,
        "svg": .html,
        "jsonc": .json,
        "json5": .json,
        "scss": .css,
        "less": .css,
        "node": .javascript,
        "jsx": .javascript,
        "tsx": .typescript
    ]
    // @dl:enable

    /// Highlights `code` in `language` into `<pre class="shiki"><code class="language-...">…</code></pre>`.
    /// Supports `diff` line highlighting (`+`/`-`/`@@`), `AemiLexers` 22-language token highlighting, and
    /// lightweight language heuristics for untagged code fences (C/ObjC/XML/Swift snippets in Apple Archive).
    public static func renderCodeBlock(_ code: String, language rawLanguage: String?) -> String {
        let langTag = (rawLanguage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if langTag.lowercased() == "diff" {
            return "<pre class=\"shiki\"><code class=\"language-diff\">\(renderDiff(code))</code></pre>"
        }
        let effectiveLang = langTag.isEmpty ? guessLanguage(for: code) : rawLanguage
        let cls = langTag.isEmpty ? "" : " class=\"language-\(XMLEscape.escaped(langTag))\""
        let inner = highlightInnerHTML(code, language: effectiveLang)
        return "<pre class=\"shiki\"><code\(cls)>\(inner)</code></pre>"
    }

    private static func renderDiff(_ code: String) -> String {
        code.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let escaped = XMLEscape.escaped(String(line))
                if line.hasPrefix("@@") {
                    return "<span class=\"hl-c\">\(escaped)</span>"
                }
                if line.hasPrefix("+"), !line.hasPrefix("+++") {
                    return "<span class=\"hl-g\">\(escaped)</span>"
                }
                if line.hasPrefix("-"), !line.hasPrefix("---") {
                    return "<span class=\"hl-s\">\(escaped)</span>"
                }
                return escaped
            }
            .joined(separator: "\n")
    }

    /// Lightweight language heuristic for untagged code blocks (e.g. Apple Archive C/XML/Swift snippets).
    /// Deliberately conservative: single-line URLs, CLI usage blocks, and plain text stay unhighlighted.
    // @dl:disable -- conservative language keyword heuristics
    private static func guessLanguage(for code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12, trimmed.count <= byteLimit else { return nil }
        if trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<!ELEMENT") || trimmed.hasPrefix("<!ATTLIST")
            || (trimmed.hasPrefix("<") && trimmed.contains("</") && trimmed.hasSuffix(">"))
        {
            return "xml"
        }
        if trimmed.contains("/*") && trimmed.contains("*/") && trimmed.contains(";") {
            return "c"
        }
        if (trimmed.contains("OSErr ") || trimmed.contains("OSStatus ") || trimmed.contains("typedef ")
            || trimmed.contains("#include ") || trimmed.contains("enum "))
            && trimmed.contains(";")
        {
            return "c"
        }
        if (trimmed.contains("func ") || trimmed.contains("struct ") || trimmed.contains("protocol ")
            || trimmed.contains("extension ") || trimmed.contains(".target("))
            && (trimmed.contains("{") || trimmed.contains("("))
        {
            return "swift"
        }
        return nil
    }
    // @dl:enable

    /// Returns escaped HTML with `<span class="hl-...">` token spans (no wrapping `<pre><code>`).
    public static func highlightInnerHTML(_ code: String, language rawLanguage: String?) -> String {
        let bytes = Array(code.utf8)
        guard bytes.count <= byteLimit, let lang = language(for: rawLanguage) else {
            return XMLEscape.escaped(code)
        }
        let tokens = SyntaxHighlighter.tokens(utf8: bytes, language: lang)
        guard !tokens.isEmpty else { return XMLEscape.escaped(code) }

        var out = ""
        out.reserveCapacity(bytes.count + tokens.count * 24)
        let utf8 = code.utf8
        var pos = 0
        for token in tokens {
            let range = token.byteRange
            guard range.lowerBound >= pos, range.upperBound <= bytes.count, !range.isEmpty,
                let cssClass = cssClass(for: token.role)
            else { continue }
            if range.lowerBound > pos {
                let s = utf8.index(utf8.startIndex, offsetBy: pos)
                let e = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
                out += XMLEscape.escaped(String(code[s ..< e]))
            }
            let ts = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
            let te = utf8.index(utf8.startIndex, offsetBy: range.upperBound)
            out += "<span class=\"\(cssClass)\">"
            out += XMLEscape.escaped(String(code[ts ..< te]))
            out += "</span>"
            pos = range.upperBound
        }
        if pos < bytes.count {
            let tailStart = utf8.index(utf8.startIndex, offsetBy: pos)
            out += XMLEscape.escaped(String(code[tailStart...]))
        }
        return out
    }

    private static func cssClass(for role: HighlightRole) -> String? {
        switch role {
            case .keyword, .keywordFunction, .keywordReturn, .keywordOperator, .declarationOther, .boolean,
                .constantBuiltin:
                "hl-k"
            case .string, .stringSpecial, .regex: "hl-s"
            case .stringEscape, .escape: "hl-e"
            case .number, .numberFloat, .constant: "hl-n"
            case .comment, .commentDocumentation: "hl-c"
            case .type, .typeBuiltin, .typeParameter, .typeDeclaration, .constructor, .namespace: "hl-t"
            case .attribute, .label: "hl-a"
            case .tag: "hl-g"
            case .property, .propertyBuiltin: "hl-p"
            default: nil
        }
    }
}
