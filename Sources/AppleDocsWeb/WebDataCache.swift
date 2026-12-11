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
        var orphanSummary: WebOrphanCatalog.Summary?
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

    func orphanSummary(using reader: CorpusReaderHandle) async throws -> WebOrphanCatalog.Summary {
        if let cached = mutex.withLock({ $0.orphanSummary }) {
            return cached
        }
        let built = try await reader.withConnection { conn in
            try WebOrphanCatalog.loadSummary(on: conn)
        }
        return mutex.withLock { state in
            if let cached = state.orphanSummary { return cached }
            state.orphanSummary = built
            return built
        }
    }

    static func buildSearchArtifacts(
        on connection: SQLiteConnection,
        exportIndex: StaticSiteExportIndex? = nil
    ) throws -> SearchArtifacts {
        let (titleCount, titleBytes) =
            if let exportIndex {
                buildTitleIndex(from: exportIndex)
            } else {
                try buildTitleIndex(on: connection)
            }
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

    private static func buildTitleIndex(from exportIndex: StaticSiteExportIndex) -> (Int, [UInt8]) {
        encodeTitleIndex(exportIndex.searchRows)
    }

    private static func buildTitleIndex(on connection: SQLiteConnection) throws -> (Int, [UInt8]) {
        let sqlRows = try connection.query(
            "SELECT key, title, abstract_text, framework, kind, role_heading FROM documents ORDER BY key"
        )
        let rows = try sqlRows.map { row throws(SQLiteError) -> StaticSiteExportIndex.SearchRow in
            StaticSiteExportIndex.SearchRow(
                key: try row.text(at: 0),
                title: try row.text(at: 1),
                rawAbstract: try row.optionalText(at: 2) ?? "",
                framework: try row.optionalText(at: 3),
                kind: try row.optionalText(at: 4) ?? "",
                roleHeading: try row.optionalText(at: 5) ?? ""
            )
        }
        return encodeTitleIndex(rows)
    }

    private static func encodeTitleIndex(_ rows: [StaticSiteExportIndex.SearchRow]) -> (Int, [UInt8]) {
        var frameworksSet: Set<String> = []
        var keys: [JSONValue] = []
        var titles: [JSONValue] = []
        var abstracts: [JSONValue] = []
        var kinds: [JSONValue] = []
        var roleHeadings: [JSONValue] = []
        keys.reserveCapacity(rows.count)
        titles.reserveCapacity(rows.count)
        abstracts.reserveCapacity(rows.count)
        kinds.reserveCapacity(rows.count)
        roleHeadings.reserveCapacity(rows.count)
        for row in rows {
            if let fw = row.framework, !fw.isEmpty { frameworksSet.insert(fw) }
            keys.append(.string(row.key))
            titles.append(.string(row.title))
            abstracts.append(.string(String(decoding: Array(row.rawAbstract.utf16.prefix(80)), as: UTF16.self)))
            kinds.append(.string(row.kind))
            roleHeadings.append(.string(row.roleHeading))
        }
        let frameworks = frameworksSet.sorted()
        let fwIndex = Dictionary(uniqueKeysWithValues: frameworks.enumerated().map { ($1, $0) })
        let titleObj: OrderedDictionary<String, JSONValue> = [
            "v": .int(2),
            "frameworks": .array(frameworks.map(JSONValue.string)),
            "keys": .array(keys),
            "titles": .array(titles),
            "abstracts": .array(abstracts),
            "fwIndices": .array(rows.map { .int(Int64($0.framework.flatMap { fwIndex[$0] } ?? -1)) }),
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
