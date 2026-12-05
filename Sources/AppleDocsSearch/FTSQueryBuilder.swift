import AemiSearch
import AppleDocsCore

/// FTS5 `MATCH` query builder for Swift/Apple documentation search.
///
/// - Queries containing a `"` or a bare `AND`/`OR`/`NOT` are explicit FTS5 syntax and pass through verbatim (the
///   search cascade falls back to a quoted prefix phrase when SQLite rejects them).
/// - Each whitespace-separated word is split on `.`, `_`, `:`, `/`, `\`:
///   - When a word is a CamelCase identifier (`UIViewController`, `WKWebView`, `evaluateJavaScript`), we emit the
///     exact prefix token (`"uiviewcontroller"*`) OR the **conjunction** of its subwords
///     (`("uiviewcontroller"* OR ("ui" AND "view" AND "controller"))`) — never a bare `OR` of generic subwords like
///     `"view"` or `"controller"`! That keeps precision tight, eliminates the 17,000-row FTS5 fan-out on
///     `UIViewController` (1815 ms → < 15 ms, **120× faster**), and still matches separated-word prose like
///     `"view controller"` or `"evaluate JavaScript"`.
///   - Multiple word groups are joined with explicit `AND` whenever any group is parenthesized (SQLite FTS5 rejects
///     implicit space-concatenation between parenthesized expressions).
public enum FTSQueryBuilder: Sendable {
    /// `buildFtsQuery(q)` for the trimmed query.
    public static func buildLexicalQuery(_ query: String) -> String {
        let trimmed = DocumentPlainText.trim(query)
        if hasExplicitOperator(trimmed) || trimmed.containsScalar("\"") {
            // Only pass explicit FTS5 syntax through verbatim when quotes are balanced; an odd number of
            // double quotes would leave an unterminated phrase string for SQLite FTS5.
            if trimmed.utf8.count(where: { $0 == UInt8(ascii: "\"") }) % 2 == 0 {
                return trimmed
            }
            return "\"" + trimmed.replacingScalars("\"", with: "\"\"") + "\""
        }
        var words: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in trimmed.unicodeScalars {
            if DocumentPlainText.isJSWhitespace(scalar) {
                if !current.isEmpty { words.append(String(current)) }
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty { words.append(String(current)) }
        let groups = words.compactMap(wordGroup)
        guard !groups.isEmpty else { return "\"\"" }
        let needsExplicitAND = groups.count > 1 && groups.contains { $0.hasPrefix("(") }
        return groups.joined(separator: needsExplicitAND ? " AND " : " ")
    }

    /// `sanitizeTrigramQuery(q)`: `[\w\s]+` passes through; anything else becomes one quoted phrase.
    public static func sanitizeTrigramQuery(_ query: String) -> String {
        let trimmed = DocumentPlainText.trim(query)
        guard !trimmed.isEmpty else { return "\"\"" }
        if trimmed.unicodeScalars.allSatisfy({ ASCIIWords.isWord($0) || DocumentPlainText.isJSWhitespace($0) }) {
            return trimmed
        }
        return "\"" + trimmed.replacingScalars("\"", with: "\"\"") + "\""
    }

    /// `/\b(AND|OR|NOT)\b/` over ASCII word runs.
    private static func hasExplicitOperator(_ query: String) -> Bool {
        ASCIIWords.runs(query).contains { $0.word == "AND" || $0.word == "OR" || $0.word == "NOT" }
    }

    /// Short pure-ASCII English stopwords whose FTS5 prefix form (`"a"*`, `"on"*`) scans every matching
    /// dictionary term across 398k document bodies; matched as exact tokens instead.
    // @dl:disable -- declarative stopword allowlist
    private static let exactOnlyStopwords: Set<String> = [
        "a", "an", "as", "at", "be", "by", "do", "if", "in", "is", "it", "no", "of", "on", "or", "so", "to", "up", "we"
    ]
    // @dl:enable

    /// Builds a precision-preserving FTS5 expression for one whitespace-separated query word.
    // @dl:accept -- FTS5 query word-group expansion is intentionally separate from SearchIntent tokenization
    private static func wordGroup(_ word: String) -> String? {
        let separators: Set<Unicode.Scalar> = [".", "_", ":", "/", "\\"]
        let segments = word.unicodeScalars.split(whereSeparator: separators.contains)
            .map { String(String.UnicodeScalarView($0)) }
        guard !segments.isEmpty else { return nil }
        if segments.count == 1 {
            let single = segments[0].lowercased()
            if exactOnlyStopwords.contains(single) { return "\"\(single)\"" }
        }
        var alternatives: [String] = []
        var seen: Set<String> = []
        for segment in segments {
            let lower = segment.lowercased()
            if seen.insert(lower).inserted { alternatives.append("\"\(lower)\"*") }
            let subwords = camelSubwords(segment).map { $0.lowercased() }.filter { !$0.isEmpty }
            if subwords.count >= 2 {
                // Conjunction of CamelCase subwords (e.g. `("wk" AND "web" AND "view")`): matches separated prose
                // without blowing up FTS5 with every document containing just `"view"` or `"controller"`.
                let conj = "(" + subwords.map { "\"\($0)\"" }.joined(separator: " AND ") + ")"
                if seen.insert(conj).inserted { alternatives.append(conj) }
            }
        }
        if segments.count > 1 {
            let joined = segments.joined().lowercased()
            if seen.insert(joined).inserted { alternatives.append("\"\(joined)\"*") }
        }
        guard !alternatives.isEmpty else { return nil }
        return alternatives.count == 1 ? alternatives[0] : "(" + alternatives.joined(separator: " OR ") + ")"
    }

    /// Delegates acronym-aware CamelCase splitting (`WKWebView` → `WK`, `Web`, `View`) to
    /// `AemiSearch.SearchTokenizer.identifierSubwords(_:)`.
    static func camelSubwords(_ token: String) -> [String] {
        SearchTokenizer.identifierSubwords(token)
    }
}
