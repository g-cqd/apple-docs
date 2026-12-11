import AppleDocsCore
import AppleDocsOutput
import AppleDocsStorage
import Foundation

/// Read-only in-memory index preloaded once in a single sequential scan of `documents` before
/// parallel static-site workers start. Eliminates per-page N+1 SQLite queries for child listings,
/// link-rewriter key verification, `SE-NNNN` proposal resolution, relationship title joins, and
/// duplicate full-table search-index scans.
struct StaticSiteExportIndex: Sendable {
    struct SearchRow: Sendable {
        let key: String
        let title: String
        let rawAbstract: String
        let framework: String?
        let kind: String
        let roleHeading: String

        init(from row: SQLiteRow) throws(SQLiteError) {
            self.key = try row.text(at: 0)
            self.title = try row.text(at: 1)
            self.rawAbstract = try row.optionalText(at: 2) ?? ""
            self.framework = try row.optionalText(at: 3)
            self.kind = try row.optionalText(at: 4) ?? ""
            self.roleHeading = try row.optionalText(at: 5) ?? ""
        }
    }

    struct LowerKeyEntry: Sendable {
        let lower: String
        let key: String
    }

    let keysByLower: [String: String]
    let titleByKey: [String: String]
    let rootTitlesBySlug: [String: String]
    let childrenByParent: [String: [PublicDocumentSummary]]
    let sortedLowerKeysByFramework: [String: [LowerKeyEntry]]
    let searchRows: [SearchRow]

    static func load(on connection: SQLiteConnection) throws(SQLiteError) -> StaticSiteExportIndex {
        let sqlRows = try connection.query(
            """
            SELECT key, title, abstract_text, framework, kind, role_heading, source_type, is_deprecated, is_beta
            FROM documents
            ORDER BY key
            """
        )
        var keysByLower: [String: String] = [:]
        var titleByKey: [String: String] = [:]
        var rootTitlesBySlug: [String: String] = [:]
        var rawChildren: [String: [PublicDocumentSummary]] = [:]
        var lowerByFramework: [String: [LowerKeyEntry]] = [:]
        var searchRows: [SearchRow] = []

        keysByLower.reserveCapacity(sqlRows.count)
        titleByKey.reserveCapacity(sqlRows.count)
        searchRows.reserveCapacity(sqlRows.count)

        for row in sqlRows {
            let item = try SearchRow(from: row)
            let lower = item.key.lowercased()
            keysByLower[lower] = item.key
            titleByKey[item.key] = item.title
            if !item.key.contains("/") {
                rootTitlesBySlug[item.key] = item.title
            } else if let slash = item.key.lastIndex(of: "/"), let docKey = try? DocumentKey(item.key) {
                rawChildren[String(item.key[..<slash]), default: []]
                    .append(
                        PublicDocumentSummary(
                            key: docKey,
                            title: item.title,
                            sourceType: SourceKind(rawValue: try row.text(at: 6)) ?? .appleDocC,
                            isDeprecated: try row.bool(at: 7),
                            isBeta: try row.bool(at: 8)
                        )
                    )
            }
            if let framework = item.framework, !framework.isEmpty {
                lowerByFramework[framework, default: []].append(LowerKeyEntry(lower: lower, key: item.key))
            }
            searchRows.append(item)
        }

        return StaticSiteExportIndex(
            keysByLower: keysByLower,
            titleByKey: titleByKey,
            rootTitlesBySlug: rootTitlesBySlug,
            childrenByParent: sortChildren(rawChildren),
            sortedLowerKeysByFramework: lowerByFramework.mapValues { $0.sorted { $0.lower < $1.lower } },
            searchRows: searchRows
        )
    }

    /// O(1) direct children matching `CorpusQueryService.childDocuments(of:limit:500)`.
    func children(of key: DocumentKey) -> [PublicDocumentSummary] {
        childrenByParent[key.rawValue] ?? []
    }

    /// Batch-loads outgoing relationships for `keys` in a single query without `LEFT JOIN documents`.
    func relatedDocumentsByKey(
        forKeys keys: [String],
        limitPerKey: Int = 1_000,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> [String: [PublicRelatedDocument]] {
        guard !keys.isEmpty else { return [:] }
        let sql =
            "SELECT from_key, to_key, relation_type, section FROM document_relationships "
            + "WHERE from_key IN (\(SQLiteConnection.placeholders(keys.count))) "
            + "ORDER BY from_key ASC, relation_type ASC, sort_order ASC, to_key ASC"
        let rows = try connection.query(sql, bindings: keys.map(SQLiteValue.text))
        var grouped: [String: [PublicRelatedDocument]] = [:]
        grouped.reserveCapacity(keys.count)
        for row in rows {
            let fromKey = try row.text(at: 0)
            if (grouped[fromKey]?.count ?? 0) >= limitPerKey { continue }
            let target = try row.text(at: 1)
            let resolvedTitle = titleByKey[target]
            let fallbackTitle = target.split(separator: "/").last.map(String.init) ?? target
            let entry = PublicRelatedDocument(
                path: target,
                title: resolvedTitle ?? fallbackTitle,
                relationType: try row.text(at: 2),
                section: try row.optionalText(at: 3),
                isAvailable: resolvedTitle != nil
            )
            grouped[fromKey, default: []].append(entry)
        }
        return grouped
    }

    /// O(log N) binary search matching `WHERE framework = ? AND lower(key) LIKE '<prefix>%' LIMIT 1`.
    func firstKey(inFramework framework: String, withLowerPrefix prefix: String) -> String? {
        guard let entries = sortedLowerKeysByFramework[framework], !entries.isEmpty else { return nil }
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].lower < prefix { lo = mid + 1 } else { hi = mid }
        }
        guard lo < entries.count, entries[lo].lower.hasPrefix(prefix) else { return nil }
        return entries[lo].key
    }

    private static func sortChildren(
        _ rawChildren: [String: [PublicDocumentSummary]]
    ) -> [String: [PublicDocumentSummary]] {
        var result: [String: [PublicDocumentSummary]] = [:]
        result.reserveCapacity(rawChildren.count)
        for (parent, list) in rawChildren {
            let sorted = list.sorted { lhs, rhs in
                let cmp = compareASCIICaseInsensitive(lhs.title, rhs.title)
                return cmp != 0 ? cmp < 0 : lhs.path < rhs.path
            }
            result[parent] = sorted.count > 500 ? Array(sorted.prefix(500)) : sorted
        }
        return result
    }

    /// Matches SQLite's ASCII-only `COLLATE NOCASE` comparison.
    private static func compareASCIICaseInsensitive(_ lhs: String, _ rhs: String) -> Int {
        var i = lhs.utf8.startIndex
        var j = rhs.utf8.startIndex
        while i < lhs.utf8.endIndex, j < rhs.utf8.endIndex {
            var a = lhs.utf8[i]
            var b = rhs.utf8[j]
            if a >= 65 && a <= 90 { a &+= 32 }
            if b >= 65 && b <= 90 { b &+= 32 }
            if a != b { return a < b ? -1 : 1 }
            i = lhs.utf8.index(after: i)
            j = rhs.utf8.index(after: j)
        }
        if i == lhs.utf8.endIndex && j == rhs.utf8.endIndex { return 0 }
        return i == lhs.utf8.endIndex ? -1 : 1
    }
}
