import AppleDocsCore
import AppleDocsStorage
import Foundation

/// Loads the dedicated Unlinked / Orphan Pages catalog (`/orphans` and `/orphans/<framework>/`),
/// surfacing corpus documents that lack an incoming `child` relationship in Apple's upstream graph.
public enum WebOrphanCatalog: Sendable {
    public struct FrameworkSummary: Sendable, Equatable {
        public let slug: String
        public let displayName: String
        public let orphanCount: Int
    }

    public struct Summary: Sendable, Equatable {
        public let totalOrphans: Int
        public let frameworks: [FrameworkSummary]
    }

    struct FrameworkDetail: Sendable {
        let slug: String
        let displayName: String
        let totalOrphans: Int
        let groups: [WebScopeGrouping.Group]
    }

    /// Source types that already have dedicated flat/grouped collection catalogs rather than
    /// parent-child DocC hierarchies.
    private static let excludedSourceTypesSQL =
        "'packages', 'wwdc', 'apple-archive', 'swift-evolution', 'swift-org', 'sample-code', 'hig', 'guidelines', 'swift-book'"

    /// Loads per-framework orphan counts across the entire corpus.
    static func loadSummary(on connection: SQLiteConnection) throws(SQLiteError) -> Summary {
        let rows = try connection.query(
            """
            SELECT d.framework, COALESCE(r.display_name, d.framework), COUNT(*) AS cnt
            FROM documents d
            LEFT JOIN roots r ON r.slug = d.framework
            WHERE d.key != d.framework
              AND d.source_type NOT IN (\(excludedSourceTypesSQL))
              AND NOT EXISTS (
                  SELECT 1 FROM document_relationships rel
                  WHERE rel.to_key = d.key AND rel.relation_type = 'child'
              )
            GROUP BY d.framework
            ORDER BY cnt DESC, d.framework ASC
            """
        )
        var frameworks: [FrameworkSummary] = []
        frameworks.reserveCapacity(rows.count)
        var total = 0
        for row in rows {
            let count = Int(try row.integer(at: 2))
            total += count
            frameworks.append(
                FrameworkSummary(
                    slug: try row.text(at: 0),
                    displayName: try row.text(at: 1),
                    orphanCount: count
                )
            )
        }
        return Summary(totalOrphans: total, frameworks: frameworks)
    }

    /// Loads all unlinked documents for a single framework slug, grouped by role heading.
    static func loadFramework(
        slug: String,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> FrameworkDetail? {
        let nameRow = try connection.queryOne(
            "SELECT display_name FROM roots WHERE slug = ? LIMIT 1",
            bindings: [.text(slug)]
        )
        let displayName = (try nameRow?.optionalText(at: 0)) ?? slug
        let rows = try connection.query(
            """
            SELECT d.key, d.title, d.framework, d.role, d.role_heading, d.abstract_text, d.is_deprecated, d.is_beta
            FROM documents d
            WHERE d.framework = ?
              AND d.key != d.framework
              AND d.source_type NOT IN (\(excludedSourceTypesSQL))
              AND NOT EXISTS (
                  SELECT 1 FROM document_relationships rel
                  WHERE rel.to_key = d.key AND rel.relation_type = 'child'
              )
            ORDER BY d.title COLLATE NOCASE, d.key
            """,
            bindings: [.text(slug)]
        )
        guard !rows.isEmpty else { return nil }

        var byRole: [String: [WebScopeGrouping.Group.Entry]] = [:]
        var order: [String] = []
        for row in rows {
            let explicitHeading = try row.optionalText(at: 4)
            let role = try row.optionalText(at: 3)
            let roleHeading = explicitHeading ?? role ?? "Other"
            if byRole[roleHeading] == nil { order.append(roleHeading) }
            byRole[roleHeading, default: []]
                .append(
                    WebScopeGrouping.Group.Entry(
                        key: try row.text(at: 0),
                        title: try row.text(at: 1),
                        framework: try row.text(at: 2),
                        roleHeading: roleHeading,
                        meta: nil,
                        abstract: try row.optionalText(at: 5),
                        isDeprecated: try row.bool(at: 6),
                        isBeta: try row.bool(at: 7)
                    )
                )
        }
        let groups = order.sorted()
            .map { heading in
                WebScopeGrouping.Group(
                    id: WebHTMLRenderer.slugify(heading),
                    label: heading,
                    entries: byRole[heading] ?? []
                )
            }
        return FrameworkDetail(slug: slug, displayName: displayName, totalOrphans: rows.count, groups: groups)
    }
}
