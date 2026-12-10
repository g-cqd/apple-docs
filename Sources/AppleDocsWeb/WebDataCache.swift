import AemiJSONCore
import AppleDocsCommands
import AppleDocsContent
import AppleDocsCore
import AppleDocsOutput
import AppleDocsStorage
import Crypto
import Foundation
import OrderedCollections
import Synchronization

/// Cached, Bun-compatible web data payloads (`/data/search/*`, `/data/frameworks/<slug>/tree.<hash>.json`).
final class WebDataCache: Sendable {
    struct SearchArtifacts: Sendable {
        let manifestJSON: [UInt8]
        let titleIndexHash: String
        let titleIndexJSON: [UInt8]
        let aliasesHash: String
        let aliasesJSON: [UInt8]
    }

    struct FrameworkTreeEntry: Sendable {
        let hash: String
        let bytes: [UInt8]
    }

    private struct State: Sendable {
        var searchArtifacts: SearchArtifacts?
        var frameworkTrees: [String: FrameworkTreeEntry] = [:]
        var frameworkTreeOrder: [String] = []
    }

    private let mutex = Mutex(State())
    private let maxTrees = 64

    func searchArtifacts(using reader: CorpusReaderHandle) async throws -> SearchArtifacts {
        if let cached = mutex.withLock({ $0.searchArtifacts }) {
            return cached
        }
        let built = try await reader.withConnection { conn in
            try Self.buildSearchArtifacts(on: conn)
        }
        return mutex.withLock { state in
            if let cached = state.searchArtifacts { return cached }
            state.searchArtifacts = built
            return built
        }
    }

    func frameworkTreeEntry(
        slug: String,
        using reader: CorpusReaderHandle
    ) async throws -> FrameworkTreeEntry? {
        if let cached = mutex.withLock({ $0.frameworkTrees[slug] }) {
            return cached
        }
        let built: [UInt8]? = try await reader.withConnection { conn in
            try Self.buildFrameworkTree(slug: slug, on: conn)
        }
        guard let built else { return nil }
        let entry = FrameworkTreeEntry(hash: Self.shortSHA256(built), bytes: built)
        return mutex.withLock { state in
            if let existing = state.frameworkTrees[slug] {
                return existing
            }
            state.frameworkTreeOrder.append(slug)
            if state.frameworkTreeOrder.count > maxTrees {
                let evicted = state.frameworkTreeOrder.removeFirst()
                state.frameworkTrees.removeValue(forKey: evicted)
            }
            state.frameworkTrees[slug] = entry
            return entry
        }
    }

    func frameworkTree(slug: String, using reader: CorpusReaderHandle) async throws -> [UInt8]? {
        try await frameworkTreeEntry(slug: slug, using: reader)?.bytes
    }

    static func buildSearchArtifacts(on connection: SQLiteConnection) throws -> SearchArtifacts {
        let (titleCount, titleBytes) = try buildTitleIndex(on: connection)
        let titleHash = shortSHA256(titleBytes)
        let (aliasCount, aliasBytes) = try buildAliasMap(on: connection)
        let aliasHash = shortSHA256(aliasBytes)
        let manifest: OrderedDictionary<String, JSONValue> = [
            "version": .int(2),
            "titleCount": .int(Int64(titleCount)),
            "aliasCount": .int(Int64(aliasCount)),
            "shardCount": .int(0),
            "files": .object([
                "title-index": .string("title-index.\(titleHash).json"),
                "aliases": .string("aliases.\(aliasHash).json")
            ]),
            "generatedAt": .string(ISO8601DateFormatter().string(from: Date()))
        ]
        return SearchArtifacts(
            manifestJSON: Array(JavaScriptJSON.stringify(.object(manifest)).utf8),
            titleIndexHash: titleHash,
            titleIndexJSON: titleBytes,
            aliasesHash: aliasHash,
            aliasesJSON: aliasBytes
        )
    }

    static func buildFrameworkTreeEntry(slug: String, on connection: SQLiteConnection) throws -> FrameworkTreeEntry? {
        guard let bytes = try buildFrameworkTree(slug: slug, on: connection) else { return nil }
        return FrameworkTreeEntry(hash: shortSHA256(bytes), bytes: bytes)
    }

    private static func buildTitleIndex(on connection: SQLiteConnection) throws -> (Int, [UInt8]) {
        let rows = try connection.query(
            "SELECT key, title, abstract_text, framework, kind, role_heading FROM documents ORDER BY key"
        )
        var frameworksSet: Set<String> = []
        var keys: [JSONValue] = []
        var titles: [JSONValue] = []
        var abstracts: [JSONValue] = []
        var rawFrameworks: [String?] = []
        var kinds: [JSONValue] = []
        var roleHeadings: [JSONValue] = []
        for row in rows {
            let abstract = try row.optionalText(at: 2) ?? ""
            let fw = try row.optionalText(at: 3)
            if let fw, !fw.isEmpty { frameworksSet.insert(fw) }
            keys.append(.string(try row.text(at: 0)))
            titles.append(.string(try row.text(at: 1)))
            abstracts.append(.string(String(decoding: Array(abstract.utf16.prefix(80)), as: UTF16.self)))
            rawFrameworks.append(fw)
            kinds.append(.string(try row.optionalText(at: 4) ?? ""))
            roleHeadings.append(.string(try row.optionalText(at: 5) ?? ""))
        }
        let frameworks = frameworksSet.sorted()
        let fwIndex = Dictionary(uniqueKeysWithValues: frameworks.enumerated().map { ($1, $0) })
        let titleObj: OrderedDictionary<String, JSONValue> = [
            "v": .int(2),
            "frameworks": .array(frameworks.map(JSONValue.string)),
            "keys": .array(keys),
            "titles": .array(titles),
            "abstracts": .array(abstracts),
            "fwIndices": .array(rawFrameworks.map { .int(Int64($0.flatMap { fwIndex[$0] } ?? -1)) }),
            "kinds": .array(kinds),
            "roleHeadings": .array(roleHeadings)
        ]
        return (rows.count, Array(JavaScriptJSON.stringify(.object(titleObj)).utf8))
    }

    private static func buildAliasMap(on connection: SQLiteConnection) throws -> (Int, [UInt8]) {
        let synRows = try connection.query("SELECT canonical, alias FROM framework_synonyms ORDER BY alias")
        var aliasMap: OrderedDictionary<String, JSONValue> = [:]
        for row in synRows {
            aliasMap[try row.text(at: 1)] = .string(try row.text(at: 0))
        }
        return (aliasMap.count, Array(JavaScriptJSON.stringify(.object(aliasMap)).utf8))
    }

    private static func buildFrameworkTree(
        slug: String,
        on connection: SQLiteConnection
    ) throws -> [UInt8]? {
        guard try connection.queryOne("SELECT slug FROM roots WHERE slug = ? LIMIT 1", bindings: [.text(slug)]) != nil
        else { return nil }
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
        guard !edgeRows.isEmpty else { return nil }
        let edges: [JSONValue] = try edgeRows.map { row in
            .object([
                "from_key": .string(try row.text(at: 0)),
                "to_key": .string(try row.text(at: 1))
            ])
        }
        let docRows = try connection.query(
            "SELECT key, title, role, role_heading FROM documents WHERE framework = ?",
            bindings: [.text(slug)]
        )
        var docs: OrderedDictionary<String, JSONValue> = [:]
        for row in docRows {
            let key = try row.text(at: 0)
            let title = try row.text(at: 1)
            let role = try row.optionalText(at: 2)
            let roleHeading = try row.optionalText(at: 3)
            docs[key] = .object([
                "title": .string(title),
                "role_heading": .string(roleHeading ?? role ?? "Other"),
                "href": .string(WebDocPath.href(key))
            ])
        }
        let payload: OrderedDictionary<String, JSONValue> = [
            "edges": .array(edges),
            "docs": .object(docs)
        ]
        // @dl:enable
        return Array(JavaScriptJSON.stringify(.object(payload)).utf8)
    }

    private static func shortSHA256(_ bytes: [UInt8]) -> String {
        let digest = SHA256.hash(data: bytes)
        return digest.prefix(5)
            .map { b in
                let s = String(b, radix: 16)
                return s.count == 1 ? "0" + s : s
            }
            .joined()
    }
}
