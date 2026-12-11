import AppleDocsContent
import AppleDocsStorage
import Foundation

/// Page-level URL harvester and batched SQLite corpus verifier for ``WebCorpusLinkRewriter``.
extension WebCorpusLinkRewriter {
    /// Scans `markdownTexts` and `jsonTexts` for external/relative URLs, maps them to candidate
    /// corpus keys, verifies existence against `documents` in batched SQL queries, and returns a
    /// map `[normalizedBaseURL: "/docs/<canonicalKey>/"]`.
    static func buildRewriteMap(
        markdownTexts: [String],
        jsonTexts: [String],
        sourceURL: String?,
        documentKey: String?,
        on connection: SQLiteConnection,
        exportIndex: StaticSiteExportIndex? = nil
    ) throws(SQLiteError) -> [String: String] {
        let rawURLs = harvestURLs(markdownTexts: markdownTexts, jsonTexts: jsonTexts)
        guard !rawURLs.isEmpty else { return [:] }

        var lookupsByBase: [String: CandidateLookup] = [:]
        var allExactKeys: Set<String> = []
        for raw in rawURLs {
            let (base, _) = splitBaseAndFragment(raw)
            guard !base.isEmpty, lookupsByBase[base] == nil else { continue }
            if let lookup = candidates(for: raw, sourceURL: sourceURL, documentKey: documentKey) {
                lookupsByBase[base] = lookup
                if exportIndex == nil {
                    for k in lookup.exactKeys { allExactKeys.insert(k) }
                }
            }
        }
        guard !lookupsByBase.isEmpty else { return [:] }

        if let exportIndex {
            return try resolveLookups(
                lookupsByBase,
                exactLookup: { exportIndex.keysByLower[$0] },
                legacyLookup: { exportIndex.firstKey(inFramework: $0, withLowerPrefix: $1) }
            )
        }
        let existing = try batchLookupKeys(Array(allExactKeys), on: connection)
        return try resolveLookups(
            lookupsByBase,
            exactLookup: { existing[$0] },
            legacyLookup: { fw, prefix throws(SQLiteError) in
                try lookupLegacyNumericPrefix(framework: fw, prefix: prefix, on: connection)
            }
        )
    }

    private static func resolveLookups(
        _ lookupsByBase: [String: CandidateLookup],
        exactLookup: (String) -> String?,
        legacyLookup: (String, String) throws(SQLiteError) -> String?
    ) throws(SQLiteError) -> [String: String] {
        var rewritten: [String: String] = [:]
        rewritten.reserveCapacity(lookupsByBase.count)
        for (base, lookup) in lookupsByBase {
            if let hit = lookup.exactKeys.lazy.compactMap(exactLookup).first {
                rewritten[base] = WebDocPath.href(hit)
                continue
            }
            if let legacy = lookup.legacyNumericPrefix,
                let resolved = try legacyLookup(legacy.framework, legacy.prefix)
            {
                rewritten[base] = WebDocPath.href(resolved)
            }
        }
        return rewritten
    }

    private static func batchLookupKeys(
        _ keys: [String],
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> [String: String] {
        guard !keys.isEmpty else { return [:] }
        var found: [String: String] = [:]
        let chunkSize = 200
        var offset = 0
        while offset < keys.count {
            let end = min(offset + chunkSize, keys.count)
            let slice = Array(keys[offset ..< end])
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
            let bindings = slice.map(SQLiteValue.text)
            // Fast primary-key lookup on exact lowercase keys first
            let exactRows = try connection.query(
                "SELECT key FROM documents WHERE key IN (\(placeholders))",
                bindings: bindings
            )
            for row in exactRows {
                let k = try row.text(at: 0)
                found[k.lowercased()] = k
            }
            // Only query lower(key) for any remaining mixed-case candidates (e.g. swift-book/ReferenceManual/*)
            let missing = slice.filter { found[$0] == nil }
            if !missing.isEmpty {
                let mPlaceholders = Array(repeating: "?", count: missing.count).joined(separator: ",")
                let mRows = try connection.query(
                    "SELECT lower(key), key FROM documents WHERE lower(key) IN (\(mPlaceholders))",
                    bindings: missing.map(SQLiteValue.text)
                )
                for row in mRows {
                    found[try row.text(at: 0)] = try row.text(at: 1)
                }
            }
            offset = end
        }
        return found
    }

    private static func lookupLegacyNumericPrefix(
        framework: String,
        prefix: String,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> String? {
        let escaped = prefix.replacing("%", with: "\\%").replacing("_", with: "\\_")
        let row = try connection.queryOne(
            "SELECT key FROM documents WHERE framework = ? AND lower(key) LIKE ? ESCAPE '\\' LIMIT 1",
            bindings: [.text(framework), .text("\(escaped)%")]
        )
        return try row?.text(at: 0)
    }

    /// Extracts candidate URL destinations from Markdown (`](url)`, `]: url`) and DocC JSON
    /// (`"destination":"url"`, `"url":"url"`).
    static func harvestURLs(markdownTexts: [String], jsonTexts: [String]) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        func record(_ raw: Substring) {
            let s = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, seen.insert(s).inserted else { return }
            out.append(s)
        }
        for text in markdownTexts {
            harvestMarkdownLinks(in: text, record: record)
        }
        for json in jsonTexts where json.contains("http") || json.contains("doc://") || json.contains("/documentation/")
        {
            harvestJSONStrings(in: json, key: "\"destination\":", record: record)
            harvestJSONStrings(in: json, key: "\"url\":", record: record)
        }
        return out
    }

    private static func harvestMarkdownLinks(in text: String, record: (Substring) -> Void) {
        var rest = Substring(text)
        while let open = rest.range(of: "](") {
            let after = rest[open.upperBound...]
            let end = scanInlineLinkEnd(in: after)
            if end > after.startIndex { record(after[..<end]) }
            rest = after[end...]
        }
        let defs = MarkdownSanitizer.extractReferenceDefinitions(from: [text])
        for line in defs.split(separator: "\n", omittingEmptySubsequences: true) {
            if let close = line.range(of: "]: "),
                let token = line[close.upperBound...].split(whereSeparator: \.isWhitespace).first
            {
                record(token)
            }
        }
    }

    private static func scanInlineLinkEnd(in slice: Substring) -> Substring.Index {
        var end = slice.startIndex
        var depth = 0
        while end < slice.endIndex {
            let ch = slice[end]
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                if depth == 0 { break }
                depth -= 1
            } else if ch.isWhitespace {
                break
            }
            end = slice.index(after: end)
        }
        return end
    }

    private static func harvestJSONStrings(in json: String, key: String, record: (Substring) -> Void) {
        var rest = Substring(json)
        while let kRange = rest.range(of: key) {
            var after = rest[kRange.upperBound...]
            while let first = after.first, first == " " || first == "\t" { after = after.dropFirst() }
            guard after.first == "\"" else {
                rest = after
                continue
            }
            after = after.dropFirst()
            guard let closeQuote = after.firstIndex(of: "\"") else { break }
            let val = String(after[..<closeQuote]).replacing("\\/", with: "/")
            record(Substring(val))
            rest = after[after.index(after: closeQuote)...]
        }
    }
}
