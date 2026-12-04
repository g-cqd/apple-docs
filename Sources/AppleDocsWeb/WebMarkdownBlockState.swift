import Foundation

/// Accumulates consecutive Markdown lines into one open block and emits HTML when the block kind changes.
struct WebMarkdownBlockState {
    private enum Kind { case none, paragraph, unordered, ordered, table }

    private(set) var output: [String] = []
    private var kind = Kind.none
    private var lines: [String] = []

    mutating func appendRaw(_ html: String) {
        output.append(html)
    }

    mutating func consume(_ line: Substring) {
        let trimmed = line.trimmingASCIIWhitespace
        if trimmed.isEmpty { return flush() }
        if let level = headingLevel(trimmed) {
            flush()
            let text = trimmed.drop(while: { $0 == "#" }).trimmingASCIIWhitespace
            output.append("<h\(level)>\(WebMarkdownBlockRenderer.renderInline(text))</h\(level)>")
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            append(String(trimmed.dropFirst(2)), as: .unordered)
        } else if let item = orderedItem(trimmed) {
            append(item, as: .ordered)
        } else if trimmed.hasPrefix("|") {
            append(trimmed, as: .table)
        } else {
            append(trimmed, as: kind == .unordered || kind == .ordered ? kind : .paragraph, continuation: true)
        }
    }

    mutating func emitCode(_ code: String, language: String) {
        flush()
        let safeLanguage = language.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "+" }
        let lang = language.isEmpty || !safeLanguage ? nil : language
        var placeholders: [String] = []
        let tokenized = replaceCodePlaceholders(code, into: &placeholders)
        var html = WebCodeHighlighter.renderCodeBlock(tokenized, language: lang)
        for (idx, name) in placeholders.enumerated() {
            html = html.replacing(
                "DoccPh\(idx)DoccPh",
                with: "<span class=\"placeholder\">\(WebHTMLRenderer.escapeHTML(name))</span>"
            )
        }
        output.append(html)
    }

    mutating func emitBlockquote(_ quotedLines: [String], depth: Int, maxDepth: Int) {
        flush()
        let inner = quotedLines.joined(separator: "\n")
        if depth >= maxDepth {
            let flat = quotedLines.map(\.trimmingASCIIWhitespace).filter { !$0.isEmpty }.joined(separator: " ")
            output.append("<blockquote><p>\(WebMarkdownBlockRenderer.renderInline(flat))</p></blockquote>")
            return
        }
        if let first = quotedLines.first, let aside = parseAsidePrefix(first) {
            var bodyLines = quotedLines
            bodyLines[0] = aside.remainder
            let rendered = WebMarkdownBlockRenderer.render(bodyLines.joined(separator: "\n"), depth: depth + 1)
            output.append(
                "<aside><p><strong>\(WebHTMLRenderer.escapeHTML(aside.label)):</strong></p>\(rendered)</aside>"
            )
            return
        }
        let rendered = WebMarkdownBlockRenderer.render(inner, depth: depth + 1)
        output.append("<blockquote>\(rendered)</blockquote>")
    }

    mutating func flush() {
        defer {
            kind = .none
            lines.removeAll(keepingCapacity: true)
        }
        switch kind {
            case .none: return
            case .paragraph:
                output.append("<p>\(WebMarkdownBlockRenderer.renderInline(lines.joined(separator: " ")))</p>")
            case .unordered, .ordered:
                let tag = kind == .ordered ? "ol" : "ul"
                let items = lines.map { "<li>\(WebMarkdownBlockRenderer.renderInline($0))</li>" }.joined()
                output.append("<\(tag)>\(items)</\(tag)>")
            case .table: output.append(renderTable())
        }
    }

    private func parseAsidePrefix(_ firstLine: String) -> (label: String, remainder: String)? {
        let trimmed = firstLine.trimmingASCIIWhitespace
        for label in ["Note", "Important", "Tip", "Experiment", "Warning"] where trimmed.hasPrefix("\(label):") {
            let rest = String(trimmed.dropFirst(label.count + 1)).trimmingASCIIWhitespace
            return (label, rest)
        }
        return nil
    }

    private func replaceCodePlaceholders(_ code: String, into placeholders: inout [String]) -> String {
        guard code.contains("<#") else { return code }
        var out = ""
        var rest = Substring(code)
        while let open = rest.range(of: "<#") {
            out += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "#>"), !after[..<close.lowerBound].contains("\n") else {
                out += rest[open.lowerBound...]
                return out
            }
            let idx = placeholders.count
            placeholders.append(String(after[..<close.lowerBound]))
            out += "DoccPh\(idx)DoccPh"
            rest = after[close.upperBound...]
        }
        out += rest
        return out
    }

    private mutating func append(_ text: String, as newKind: Kind, continuation: Bool = false) {
        if continuation, newKind == kind, newKind != .paragraph, let last = lines.popLast() {
            lines.append("\(last) \(text)")
            return
        }
        if newKind != kind { flush() }
        kind = newKind
        lines.append(text)
    }

    private func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1 ... 6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return min(6, max(3, hashes))
    }

    private func orderedItem(_ line: String) -> String? {
        let digits = line.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 4, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return String(line.dropFirst(digits.count + 2))
    }

    private func renderTable() -> String {
        let rows = lines.compactMap { line -> [String]? in
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast()
                .map { $0.trimmingASCIIWhitespace }
            let isSeparator = cells.allSatisfy { cell in !cell.isEmpty && cell.allSatisfy { "-: ".contains($0) } }
            return cells.isEmpty || isSeparator ? nil : cells
        }
        let body = rows.map { row in
            "<tr>" + row.map { "<td>\(WebMarkdownBlockRenderer.renderInline($0))</td>" }.joined() + "</tr>"
        }
        return "<table><tbody>\(body.joined())</tbody></table>"
    }
}
