import Foundation

/// Renders the Markdown subset produced by the DocC, Swift Book, WWDC, Swift Evolution, and HTML
/// content converters into escaped HTML with `AemiLexers` syntax highlighting.
///
/// Supported: HTML comment stripping (`<!-- ... -->`), paragraphs, `#`-headings (`h3`…`h6`), fenced
/// code blocks (with DocC `<#placeholder#>` preservation), recursive `>` blockquotes & DocC callout
/// asides (`> Note:`, `> Important:`, `> Tip:`, `> Experiment:`, `> Warning:`), `-`/`*`/`N.` lists,
/// `|` tables, `---` horizontal rules, `<doc:Page#Section>` links, `[`code`](https://...)` links,
/// `**strong**`, `*em*`, `` `code` ``, and `<#placeholder#>` spans. All content text is HTML-escaped.
enum WebMarkdownBlockRenderer {
    private static let maxBlockquoteDepth = 16

    static func render(_ text: String, depth: Int = 0) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var state = WebMarkdownBlockState()
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingASCIIWhitespace
            if trimmed.hasPrefix("<!--") {
                state.flush()
                index = skipHTMLComment(in: lines, from: index)
                continue
            }
            if let fence = openingFence(trimmed) {
                state.flush()
                let (code, nextIndex) = collectFencedCode(in: lines, from: index + 1, marker: fence.marker)
                state.emitCode(code, language: fence.language)
                index = nextIndex
                continue
            }
            if trimmed.hasPrefix(">") {
                state.flush()
                let (quoted, nextIndex) = collectBlockquote(in: lines, from: index)
                state.emitBlockquote(quoted, depth: depth, maxDepth: maxBlockquoteDepth)
                index = nextIndex
                continue
            }
            if isHorizontalRule(trimmed) {
                state.flush()
                state.appendRaw("<hr>")
                index += 1
                continue
            }
            state.consume(line)
            index += 1
        }
        state.flush()
        return state.output.joined(separator: "\n")
    }

    private static func skipHTMLComment(in lines: [Substring], from start: Int) -> Int {
        var i = start
        if lines[i].contains("-->") { return i + 1 }
        i += 1
        while i < lines.count {
            if lines[i].contains("-->") { return i + 1 }
            i += 1
        }
        return i
    }

    private static func openingFence(_ trimmed: String) -> (marker: String, language: String)? {
        for ch in [Character("`"), Character("~")] {
            let count = trimmed.prefix(while: { $0 == ch }).count
            if count >= 3 {
                let lang = String(trimmed.dropFirst(count)).trimmingASCIIWhitespace
                if ch == "`", lang.contains("`") { return nil }
                return (String(repeating: ch, count: count), lang)
            }
        }
        return nil
    }

    private static func collectFencedCode(
        in lines: [Substring],
        from start: Int,
        marker: String
    ) -> (String, Int) {
        var codeLines: [Substring] = []
        var i = start
        while i < lines.count {
            let candidate = lines[i].trimmingASCIIWhitespace
            if candidate.hasPrefix(marker), candidate.allSatisfy({ $0 == marker.first }) {
                return (codeLines.joined(separator: "\n"), i + 1)
            }
            codeLines.append(lines[i])
            i += 1
        }
        return (codeLines.joined(separator: "\n"), i)
    }

    private static func collectBlockquote(in lines: [Substring], from start: Int) -> ([String], Int) {
        var inner: [String] = []
        var i = start
        while i < lines.count {
            let trimmed = lines[i].trimmingASCIIWhitespace
            guard trimmed.hasPrefix(">") else { break }
            var stripped = trimmed.dropFirst()
            if stripped.first == " " { stripped = stripped.dropFirst() }
            inner.append(String(stripped))
            i += 1
        }
        return (inner, i)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let nonSpace = trimmed.filter { $0 != " " && $0 != "\t" }
        guard nonSpace.count >= 3, let first = nonSpace.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return nonSpace.allSatisfy { $0 == first }
    }
}

extension StringProtocol {
    /// The receiver without leading/trailing ASCII spaces and tabs.
    var trimmingASCIIWhitespace: String {
        var view = Substring(self)
        while let first = view.first, first == " " || first == "\t" || first == "\r" { view = view.dropFirst() }
        while let last = view.last, last == " " || last == "\t" || last == "\r" { view = view.dropLast() }
        return String(view)
    }
}
