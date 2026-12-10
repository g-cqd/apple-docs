import AemiJSONCore
import AppleDocsCore
import AppleDocsOutput
import AppleDocsStorage
import OrderedCollections

/// Framework navigation tree builder with automatic detached-root and orphan re-attachment so
/// every indexed document in a framework is reachable through the sidebar/tree UI.
extension WebDataCache {
    static func buildFrameworkTree(
        slug: String,
        on connection: SQLiteConnection
    ) throws -> [UInt8]? {
        guard try connection.queryOne("SELECT slug FROM roots WHERE slug = ? LIMIT 1", bindings: [.text(slug)]) != nil
        else { return nil }
        let docRows = try connection.query(
            "SELECT key, title, role, role_heading FROM documents WHERE framework = ? ORDER BY key",
            bindings: [.text(slug)]
        )
        guard !docRows.isEmpty else { return nil }

        var docs: OrderedDictionary<String, JSONValue> = [:]
        var docKeys: [String] = []
        var docKeySet: Set<String> = []
        docKeys.reserveCapacity(docRows.count)
        for row in docRows {
            let key = try row.text(at: 0)
            let title = try row.text(at: 1)
            let role = try row.optionalText(at: 2)
            let roleHeading = try row.optionalText(at: 3)
            docKeys.append(key)
            docKeySet.insert(key)
            docs[key] = .object([
                "title": .string(title),
                "role_heading": .string(roleHeading ?? role ?? "Other"),
                "href": .string(WebDocPath.href(key))
            ])
        }

        // @dl:disable -- SQLite tree-child query and JSON projection
        let edgeRows = try connection.query(
            """
            SELECT r.from_key, r.to_key
            FROM document_relationships r
            JOIN documents d ON d.key = r.from_key
            WHERE d.framework = ? AND r.relation_type = 'child'
            ORDER BY r.from_key, r.sort_order, r.to_key
            """,
            bindings: [.text(slug)]
        )
        var rawEdges: [(from: String, to: String)] = []
        rawEdges.reserveCapacity(edgeRows.count)
        for row in edgeRows {
            rawEdges.append((try row.text(at: 0), try row.text(at: 1)))
        }
        // @dl:enable

        let completedEdges = attachUnreachableNodes(
            rootSlug: slug,
            docKeys: docKeys,
            docKeySet: docKeySet,
            existingEdges: rawEdges
        )
        let edges: [JSONValue] = completedEdges.map { edge in
            .object(["from_key": .string(edge.from), "to_key": .string(edge.to)])
        }
        let payload: OrderedDictionary<String, JSONValue> = [
            "edges": .array(edges),
            "docs": .object(docs)
        ]
        return Array(JavaScriptJSON.stringify(.object(payload)).utf8)
    }

    /// Computes BFS reachability from `rootSlug` over `existingEdges` and synthesizes edges for:
    /// 1. Detached component roots (e.g. `swift-compiler/documentation/diagnostics`,
    ///    `swift-package-manager/documentation`, `foundation/document-reading-option-keys`),
    /// 2. Any remaining unlinked documents in `docKeys` (attached to their path parent if present
    ///    in `docKeySet`, else directly under `rootSlug`).
    static func attachUnreachableNodes(
        rootSlug: String,
        docKeys: [String],
        docKeySet: Set<String>,
        existingEdges: [(from: String, to: String)]
    ) -> [(from: String, to: String)] {
        var childrenByParent: [String: [String]] = [:]
        var hasIncoming: Set<String> = []
        for e in existingEdges {
            childrenByParent[e.from, default: []].append(e.to)
            hasIncoming.insert(e.to)
        }

        var reachable: Set<String> = []
        func markSubtree(from start: String) {
            var queue: [String] = [start]
            var head = 0
            reachable.insert(start)
            while head < queue.count {
                let cur = queue[head]
                head += 1
                for next in childrenByParent[cur] ?? [] where reachable.insert(next).inserted {
                    queue.append(next)
                }
            }
        }
        markSubtree(from: rootSlug)

        var synthetic: [(from: String, to: String)] = []

        // Pass 1: attach detached component roots (nodes that have children but no incoming edge)
        let detachedRoots = childrenByParent.keys
            .filter { $0 != rootSlug && !hasIncoming.contains($0) && !reachable.contains($0) }
            .sorted()
        for compRoot in detachedRoots {
            synthetic.append((from: rootSlug, to: compRoot))
            markSubtree(from: compRoot)
        }

        // Pass 2: attach any remaining unlinked leaf/node to its path parent (if indexed) else rootSlug
        let remaining =
            docKeys
            .filter { $0 != rootSlug && !reachable.contains($0) }
            .sorted { a, b in a.count == b.count ? a < b : a.count < b.count }
        for key in remaining where !reachable.contains(key) {
            let parent = parentPathKey(of: key, in: docKeySet) ?? rootSlug
            synthetic.append((from: parent, to: key))
            markSubtree(from: key)
        }

        return existingEdges + synthetic
    }

    private static func parentPathKey(of key: String, in docKeySet: Set<String>) -> String? {
        guard let slash = key.lastIndex(of: "/") else { return nil }
        let candidate = String(key[..<slash])
        guard !candidate.isEmpty, candidate != key, docKeySet.contains(candidate) else { return nil }
        return candidate
    }
}
