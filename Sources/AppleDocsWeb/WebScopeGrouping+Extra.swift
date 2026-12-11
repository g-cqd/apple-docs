import AppleDocsCore
import AppleDocsStorage
import Foundation

/// Remaining scope-aware groupers for ``WebScopeGrouping`` (guidelines, release notes, Swift Book,
/// packages, technotes, archive, HIG, and generic DocC role buckets).
extension WebScopeGrouping {
    private static func entry(from d: RawDoc) -> Group.Entry {
        Group.Entry(
            key: d.key,
            title: d.title,
            framework: d.framework,
            roleHeading: d.roleHeading ?? d.role,
            meta: nil,
            abstract: d.abstract,
            isDeprecated: d.isDeprecated,
            isBeta: d.isBeta
        )
    }

    static func groupGuidelines(_ rows: [RawDoc]) -> [Group] {
        var buckets: [Int: [RawDoc]] = [:]
        var rest: [RawDoc] = []
        for d in rows {
            let last = d.key.split(separator: "/").last.map(String.init) ?? ""
            let parts = last.split(separator: ".").compactMap { Int($0) }
            if let major = parts.first, parts.count == last.split(separator: ".").count {
                buckets[major, default: []].append(d)
            } else {
                rest.append(d)
            }
        }
        // @dl:disable -- collection-specific grouping rules
        var out = buckets.keys.sorted()
            .map { major -> Group in
                let sorted = (buckets[major] ?? []).sorted { compareDotted($0.key, $1.key) }
                let header = sorted.first { $0.key.split(separator: "/").last == Substring(String(major)) }
                return Group(
                    id: "section-\(major)",
                    label: header?.title ?? "Section \(major)",
                    entries: sorted.map(entry)
                )
            }
        if !rest.isEmpty { out.append(Group(id: "section-other", label: "Other", entries: rest.map(entry))) }
        return out
    }

    static func groupReleaseNotes(_ rows: [RawDoc]) -> [Group] {
        var buckets: [Int: (product: String, docs: [(version: [Int], doc: RawDoc)])] = [:]
        var rest: [RawDoc] = []
        for d in rows {
            if let match = firstVersion(in: d.title), let major = match.parts.first {
                var cur = buckets[major] ?? (product: match.prefix, docs: [])
                if cur.product.isEmpty { cur.product = match.prefix }
                cur.docs.append((match.parts, d))
                buckets[major] = cur
            } else {
                rest.append(d)
            }
        }
        var out = buckets.keys.sorted(by: >)
            .compactMap { major -> Group? in
                guard let item = buckets[major] else { return nil }
                let sorted = item.docs.sorted { compareParts($0.version, $1.version) > 0 }
                let label = item.product.isEmpty ? "Version \(major)" : "\(item.product) \(major)"
                return Group(id: "v-\(major)", label: label, entries: sorted.map { entry(from: $0.doc) })
            }
        if !rest.isEmpty { out.append(Group(id: "v-other", label: "Other", entries: rest.map(entry))) }
        return out
    }

    static func groupSwiftBook(_ rows: [RawDoc]) -> [Group] {
        let partNames: [(String, String)] = [
            ("the-swift-programming-language", "Welcome to Swift"),
            ("guidedtour", "A Swift Tour"),
            ("languageguide", "Language Guide"),
            ("referencemanual", "Language Reference"),
            ("revisionhistory", "Revision History")
        ]
        let map = Dictionary(uniqueKeysWithValues: partNames)
        let order = Dictionary(uniqueKeysWithValues: partNames.enumerated().map { ($1.1, $0) })
        var buckets: [String: [Group.Entry]] = [:]
        for d in rows {
            let part = d.key.split(separator: "/").dropFirst().first.map { String($0).lowercased() } ?? ""
            let label = map[part] ?? (part.isEmpty ? "Other" : part)
            buckets[label, default: []].append(entry(from: d))
        }
        return buckets.keys
            .sorted { lhs, rhs in
                let lo = order[lhs] ?? 99
                let ro = order[rhs] ?? 99
                return lo != ro ? lo < ro : lhs < rhs
            }
            .map { label in
                Group(id: "part-\(WebHTMLRenderer.slugify(label))", label: label, entries: buckets[label] ?? [])
            }
    }

    static func groupPackages(_ rows: [RawDoc]) -> [Group] {
        var buckets: [String: [Group.Entry]] = [:]
        var rest: [Group.Entry] = []
        for d in rows {
            let owner = d.key.split(separator: "/").dropFirst().first.map(String.init)
            if let owner, !owner.isEmpty {
                buckets[owner, default: []].append(entry(from: d))
            } else {
                rest.append(entry(from: d))
            }
        }
        var out = buckets.keys
            .sorted { a, b in
                let ca = buckets[a]?.count ?? 0
                let cb = buckets[b]?.count ?? 0
                return ca != cb ? ca > cb : a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
            .map { owner in
                Group(id: "owner-\(WebHTMLRenderer.slugify(owner))", label: owner, entries: buckets[owner] ?? [])
            }
        if !rest.isEmpty { out.append(Group(id: "owner-other", label: "Other", entries: rest)) }
        return out
    }

    static func groupTechnotes(_ rows: [RawDoc]) -> [Group] {
        let sorted = rows.sorted { tnNumber($0.title) > tnNumber($1.title) }
        return [Group(id: "technotes-all", label: "All technotes — newest first", entries: sorted.map(entry))]
    }

    static func groupArchive(_ rows: [RawDoc]) -> [Group] {
        let labels = [
            "cocoa": "Cocoa", "carbon": "Carbon", "quicktime": "QuickTime", "webobjects": "WebObjects",
            "appleapplications": "Apple Applications", "graphicsimaging": "Graphics & Imaging",
            "networkinginternet": "Networking & Internet", "hardwaredrivers": "Hardware & Drivers",
            "devicedrivers": "Device Drivers", "developertools": "Developer Tools",
            "userexperience": "User Experience", "internetweb": "Internet & Web", "macosx": "Mac OS X"
        ]
        var buckets: [String: [Group.Entry]] = [:]
        for d in rows {
            let raw = d.framework.trimmingCharacters(in: .whitespaces).lowercased()
            let label = labels[raw] ?? (raw.isEmpty ? "Other" : raw.prefix(1).uppercased() + raw.dropFirst())
            buckets[label, default: []].append(entry(from: d))
        }
        return buckets.keys
            .sorted { a, b in
                if a == "Other" { return false }
                if b == "Other" { return true }
                let ca = buckets[a]?.count ?? 0
                let cb = buckets[b]?.count ?? 0
                return ca != cb ? ca > cb : a < b
            }
            .map { label in
                Group(id: "cat-\(WebHTMLRenderer.slugify(label))", label: label, entries: buckets[label] ?? [])
            }
    }

    static func groupHIG(_ rows: [RawDoc], on connection: SQLiteConnection) -> [Group] {
        // Group HIG topics by their parent category via document_relationships under design/human-interface-guidelines.
        let rootKey = "design/human-interface-guidelines"
        let topCats =
            (try? connection.query(
                """
                SELECT r.to_key, COALESCE(d.title, r.to_key)
                FROM document_relationships r
                LEFT JOIN documents d ON d.key = r.to_key
                WHERE r.from_key = ? AND r.relation_type = 'child'
                ORDER BY r.sort_order ASC
                """,
                bindings: [.text(rootKey)]
            )) ?? []
        var childToCat: [String: (order: Int, label: String, parent: String)] = [:]
        for (idx, row) in topCats.enumerated() {
            guard let catKey = try? row.text(at: 0), let title = try? row.text(at: 1) else { continue }
            childToCat[catKey] = (idx, title, catKey)
            let kids =
                (try? connection.query(
                    "SELECT to_key FROM document_relationships WHERE from_key = ? AND relation_type = 'child'",
                    bindings: [.text(catKey)]
                )) ?? []
            for k in kids {
                if let child = try? k.text(at: 0) { childToCat[child] = (idx, title, catKey) }
            }
        }
        guard !childToCat.isEmpty else { return groupByRole(rows) }
        var buckets: [String: (order: Int, entries: [Group.Entry])] = [:]
        var rest: [Group.Entry] = []
        for d in rows {
            if let info = childToCat[d.key] {
                var b = buckets[info.label] ?? (info.order, [])
                if d.key == info.parent {
                    b.entries.insert(entry(from: d), at: 0)
                } else {
                    b.entries.append(entry(from: d))
                }
                buckets[info.label] = b
            } else {
                rest.append(entry(from: d))
            }
        }
        var out = buckets.keys.sorted { (buckets[$0]?.order ?? 99) < (buckets[$1]?.order ?? 99) }
            .map { label in
                Group(
                    id: "hig-\(WebHTMLRenderer.slugify(label))",
                    label: label,
                    entries: buckets[label]?.entries ?? []
                )
            }
        if !rest.isEmpty { out.append(Group(id: "hig-other", label: "Other", entries: rest)) }
        return out
    }

    static func groupByRole(_ rows: [RawDoc]) -> [Group] {
        let labels = [
            "symbol": "Symbols", "collection": "Collections", "collectionGroup": "Collection Groups",
            "sampleCode": "Sample Code", "article": "Articles", "dictionarySymbol": "Dictionary Symbols",
            "overview": "Overview", "pseudoSymbol": "Pseudo Symbols", "restRequestSymbol": "REST Requests"
        ]
        var order: [String] = []
        var buckets: [String: [Group.Entry]] = [:]
        for d in rows {
            let raw = d.role ?? d.roleHeading ?? "Other"
            let label = labels[raw] ?? raw
            if buckets[label] == nil { order.append(label) }
            buckets[label, default: []].append(entry(from: d))
        }
        return order.map { label in
            Group(id: WebHTMLRenderer.slugify(label), label: label, entries: buckets[label] ?? [])
        }
    }

    private static func compareDotted(_ a: String, _ b: String) -> Bool {
        let pa = (a.split(separator: "/").last ?? "").split(separator: ".").compactMap { Int($0) }
        let pb = (b.split(separator: "/").last ?? "").split(separator: ".").compactMap { Int($0) }
        return compareParts(pa, pb) < 0
    }
    private static func compareParts(_ a: [Int], _ b: [Int]) -> Int {
        for i in 0 ..< max(a.count, b.count) {
            let d = (i < a.count ? a[i] : 0) - (i < b.count ? b[i] : 0)
            if d != 0 { return d }
        }
        return 0
    }
    // @dl:enable
    private static func firstVersion(in title: String) -> (prefix: String, parts: [Int])? {
        guard let idx = title.firstIndex(where: \.isNumber) else { return nil }
        let tail = title[idx...].prefix { $0.isNumber || $0 == "." || $0 == "_" }
        let parts = tail.split { $0 == "." || $0 == "_" }.compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        return (String(title[..<idx]).trimmingCharacters(in: .whitespaces), parts)
    }
    private static func tnNumber(_ title: String) -> Int {
        guard let range = title.range(of: "TN", options: .caseInsensitive) else { return -1 }
        let digits = title[range.upperBound...].prefix(while: \.isNumber)
        return Int(digits) ?? -1
    }
}
