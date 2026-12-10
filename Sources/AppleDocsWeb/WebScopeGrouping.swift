import AemiJSONCore
import AppleDocsCore
import AppleDocsStorage
import Foundation

/// Pure SQL loader + grouper for root collection pages (`/docs/<slug>/`).
///
/// Supports Bun's curated groupings (WWDC by year, Swift Evolution by status, Sample Code by framework,
/// App Store Review by section, Release Notes by major version, Swift Book by part, Packages by owner,
/// Technotes by TN number, Apple Archive by category, HIG `design` by category, and generic fallback by role).
enum WebScopeGrouping {
    struct Group: Sendable {
        struct Entry: Sendable {
            let key: String
            let title: String
            let framework: String
            let roleHeading: String?
            let meta: String?
            let abstract: String?
            let isDeprecated: Bool
            let isBeta: Bool
        }

        let id: String
        let label: String
        let entries: [Entry]
    }

    struct LoadedCollection: Sendable {
        let root: CorpusRootRecord
        let groups: [Group]
        let hasJumpNav: Bool
        let jumpNavMinCount: Int
        let treeSrc: String?
    }

    static func loadRoot(
        slug: String,
        treeSrc: String?,
        on connection: SQLiteConnection
    ) throws -> LoadedCollection? {
        guard
            let rootRow = try connection.queryOne(
                "SELECT slug, display_name, kind, source_type, page_count FROM roots WHERE slug = ? LIMIT 1",
                bindings: [.text(slug)]
            )
        else { return nil }
        let root = CorpusRootRecord(
            slug: try rootRow.text(at: 0),
            displayName: try rootRow.text(at: 1),
            kind: try rootRow.optionalText(at: 2) ?? "framework",
            sourceType: SourceKind(rawValue: try rootRow.optionalText(at: 3) ?? "apple-docc") ?? .appleDocC,
            pageCount: Int(try rootRow.integer(at: 4))
        )
        let rows = try loadRootDocuments(root: root, on: connection)
        guard !rows.isEmpty else { return nil }
        if rows.count == 1, rows[0].key == slug { return nil }

        let (groups, hasJumpNav, minJump) = group(root: root, rows: rows, on: connection)
        return LoadedCollection(
            root: root,
            groups: groups,
            hasJumpNav: hasJumpNav,
            jumpNavMinCount: minJump,
            treeSrc: treeSrc
        )
    }

    struct RawDoc {
        let key: String
        let title: String
        let framework: String
        let role: String?
        let roleHeading: String?
        let abstract: String?
        let isDeprecated: Bool
        let isBeta: Bool
        let sourceMetadata: String?
    }

    private static func loadRootDocuments(
        root: CorpusRootRecord,
        on connection: SQLiteConnection
    ) throws -> [RawDoc] {
        let sql: String
        let bindings: [SQLiteValue]
        if root.slug == "sample-code" || root.slug == "apple-archive" {
            // Sample code and archive docs store their target technology in `framework`, so query by key prefix / source_type.
            sql = """
                SELECT key, title, framework, role, role_heading, abstract_text, is_deprecated, is_beta, source_metadata
                FROM documents
                WHERE key LIKE ? OR source_type = ?
                ORDER BY title COLLATE NOCASE ASC, key ASC
                """
            bindings = [.text("\(root.slug)/%"), .text(root.sourceType.rawValue)]
        } else {
            sql = """
                SELECT key, title, framework, role, role_heading, abstract_text, is_deprecated, is_beta, source_metadata
                FROM documents
                WHERE framework = ? OR (key > ? AND key < ?)
                ORDER BY title COLLATE NOCASE ASC, key ASC
                """
            bindings = [.text(root.slug), .text("\(root.slug)/"), .text("\(root.slug)0")]
        }
        let rows = try connection.query(sql, bindings: bindings)
        // @dl:disable -- SQL row mapping for collection documents
        return try rows.map { row in
            RawDoc(
                key: try row.text(at: 0),
                title: try row.text(at: 1),
                framework: try row.optionalText(at: 2) ?? root.slug,
                role: try row.optionalText(at: 3),
                roleHeading: try row.optionalText(at: 4),
                abstract: try row.optionalText(at: 5),
                isDeprecated: try row.bool(at: 6),
                isBeta: try row.bool(at: 7),
                sourceMetadata: try row.optionalText(at: 8)
            )
        }
        // @dl:enable
    }
    private static func group(
        root: CorpusRootRecord,
        rows: [RawDoc],
        on connection: SQLiteConnection
    ) -> ([Group], Bool, Int) {
        let scope = root.sourceType.rawValue
        let slug = root.slug
        if scope == "wwdc" || slug == "wwdc" {
            return (groupWWDC(rows), true, 1)
        }
        if scope == "swift-evolution" || slug == "swift-evolution" {
            return (groupSwiftEvolution(rows), true, 1)
        }
        if scope == "sample-code" || slug == "sample-code" {
            return (groupSampleCode(rows), true, 1)
        }
        if scope == "guidelines" || slug == "app-store-review" {
            return (groupGuidelines(rows), true, 1)
        }
        if root.kind == "release-notes" {
            return (groupReleaseNotes(rows), true, 1)
        }
        if scope == "swift-book" || slug == "swift-book" {
            return (groupSwiftBook(rows), false, 1)
        }
        if scope == "packages" || slug == "packages" {
            return (groupPackages(rows), true, 20)
        }
        if slug == "technotes" {
            return (groupTechnotes(rows), false, 1)
        }
        if scope == "apple-archive" || slug == "apple-archive" {
            return (groupArchive(rows), true, 1)
        }
        if scope == "hig" || slug == "design" {
            return (groupHIG(rows, on: connection), false, 1)
        }
        return (groupByRole(rows), false, 1)
    }

    static func makeEntry(_ d: RawDoc, meta: String? = nil) -> Group.Entry {
        Group.Entry(
            key: d.key,
            title: d.title,
            framework: d.framework,
            roleHeading: d.roleHeading ?? d.role,
            meta: meta,
            abstract: d.abstract,
            isDeprecated: d.isDeprecated,
            isBeta: d.isBeta
        )
    }
}

extension WebScopeGrouping {
    static func groupWWDC(_ rows: [RawDoc]) -> [Group] {
        var byYear: [Int: [Group.Entry]] = [:]
        var rest: [Group.Entry] = []
        for d in rows {
            if d.key.hasPrefix("wwdc/wwdc"),
                let year = Int(d.key.dropFirst("wwdc/wwdc".count).prefix(4))
            {
                byYear[year, default: []].append(makeEntry(d))
            } else {
                rest.append(makeEntry(d))
            }
        }
        var out = byYear.keys.sorted(by: >)
            .map { year in
                Group(id: "year-\(year)", label: String(year), entries: byYear[year] ?? [])
            }
        if !rest.isEmpty { out.append(Group(id: "year-other", label: "Other", entries: rest)) }
        return out
    }

    static func groupSwiftEvolution(_ rows: [RawDoc]) -> [Group] {
        let families: [(String, String)] = [
            ("active review", "Active Review"), ("scheduled for review", "Scheduled for Review"),
            ("awaiting review", "Awaiting Review"), ("accepted", "Accepted"), ("previewing", "Previewing"),
            ("partially implemented", "Partially Implemented"), ("implemented", "Implemented"),
            ("returned for revision", "Returned for Revision"), ("deferred", "Deferred"),
            ("rejected", "Rejected"), ("withdrawn", "Withdrawn"), ("expired", "Expired")
        ]
        var buckets: [String: [(Int, Group.Entry)]] = [:]
        for d in rows {
            let json = d.sourceMetadata.flatMap { try? AemiJSON.parse(Array($0.utf8)).root }
            let rawStatus = (json?["status"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let label = families.first { rawStatus.hasPrefix($0.0) }?.1 ?? "Other"
            let seNum = json?["seNumber"].string
            let swiftVer = json?["swiftVersion"].string.map { "Swift \($0)" }
            let meta = [seNum, swiftVer].compactMap { $0 }.joined(separator: " · ")
            let num = seNum?.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) } ?? -1
            buckets[label, default: []].append((num, makeEntry(d, meta: meta.isEmpty ? nil : meta)))
        }
        let order = Dictionary(uniqueKeysWithValues: families.enumerated().map { ($1.1, $0) })
        return buckets.keys.sorted { (order[$0] ?? 99) < (order[$1] ?? 99) }
            .map { label in
                let sorted = (buckets[label] ?? []).sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.title < $1.1.title }
                return Group(
                    id: "status-\(WebHTMLRenderer.slugify(label))",
                    label: label,
                    entries: sorted.map(\.1)
                )
            }
    }

    static func groupSampleCode(_ rows: [RawDoc]) -> [Group] {
        var buckets: [String: [Group.Entry]] = [:]
        for d in rows {
            let json = d.sourceMetadata.flatMap { try? AemiJSON.parse(Array($0.utf8)).root }
            let firstFW = json?["frameworks"][index: 0].string?.trimmingCharacters(in: .whitespaces)
            let label = (firstFW?.isEmpty == false ? firstFW : nil) ?? (d.framework.isEmpty ? "Other" : d.framework)
            buckets[label, default: []].append(makeEntry(d))
        }
        return buckets.keys
            .sorted { a, b in
                if a == "Other" { return false }
                if b == "Other" { return true }
                return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
            .map { label in
                Group(id: "fw-\(WebHTMLRenderer.slugify(label))", label: label, entries: buckets[label] ?? [])
            }
    }
}
