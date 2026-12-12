import AemiJSONCore
import AppleDocsContent
import AppleDocsCore
import AppleDocsStorage
import Crypto
import Foundation
import SourceCorpus

extension ProjectExtensionIndexer {
    struct CandidateSyncOutcome {
        let updated: Int
        let unchanged: Int
        let docsWritten: Int
    }

    static func validatedDirectory(_ path: String) throws(ExtensionError) -> String {
        let canonical = SourcePath.canonical(path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else {
            throw .sourceNotFound(canonical)
        }
        return canonical
    }

    static func openWritableStore(at databasePath: String) throws(ExtensionError) -> CorpusStore {
        let dbDir = URL(fileURLWithPath: databasePath).deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(atPath: dbDir, withIntermediateDirectories: true)
        } catch {
            throw .ioFailed("Failed to create \(dbDir): \(error)")
        }
        do {
            return try CorpusStore(path: databasePath, options: .readWrite)
        } catch {
            throw .databaseError("\(error)")
        }
    }

    static func ensureSyncTable(on connection: SQLiteConnection) throws(ExtensionError) {
        do {
            try connection.executeScript(
                """
                CREATE TABLE IF NOT EXISTS extension_sync_files (
                    rel_path TEXT PRIMARY KEY,
                    sha256 TEXT NOT NULL,
                    doc_keys_json TEXT NOT NULL,
                    size INTEGER NOT NULL,
                    mtime_ns INTEGER NOT NULL
                );
                """
            )
        } catch {
            throw .databaseError("\(error)")
        }
    }

    static func runInTransaction(
        on connection: SQLiteConnection,
        _ body: () throws -> Void
    ) throws(ExtensionError) {
        do throws(any Error) {
            try connection.execute("BEGIN IMMEDIATE")
            var committed = false
            defer {
                if !committed { try? connection.execute("ROLLBACK") }
            }
            try body()
            try connection.execute("COMMIT")
            committed = true
        } catch let extErr as ExtensionError {
            throw extErr
        } catch {
            throw .databaseError("\(error)")
        }
    }

    static func removeDeletedFiles(
        previous: [String: SyncFileState],
        currentKeys: Set<String>,
        on connection: SQLiteConnection
    ) throws -> Int {
        var removed = 0
        for (relPath, oldState) in previous where !currentKeys.contains(relPath) {
            try deleteDocuments(keys: oldState.docKeys, on: connection)
            try connection.execute("DELETE FROM extension_sync_files WHERE rel_path = ?", bindings: [.text(relPath)])
            removed += 1
        }
        return removed
    }

    static func syncCandidate(
        _ candidate: CandidateFile,
        previous: SyncFileState?,
        includeInternal: Bool,
        on store: CorpusStore
    ) throws -> CandidateSyncOutcome {
        let meta = fileStat(candidate.absolutePath)
        if let prev = previous, prev.size == meta.size, prev.mtimeNS == meta.mtimeNS {
            return CandidateSyncOutcome(updated: 0, unchanged: 1, docsWritten: 0)
        }
        guard let bytes = try? BoundedFileReader.read(path: candidate.absolutePath, cap: 4 << 20) else {
            return CandidateSyncOutcome(updated: 0, unchanged: 0, docsWritten: 0)
        }
        let hash = sha256Hex(bytes)
        if let prev = previous, prev.sha256 == hash {
            try store.connection.execute(
                "UPDATE extension_sync_files SET size = ?, mtime_ns = ? WHERE rel_path = ?",
                bindings: [.integer(meta.size), .integer(meta.mtimeNS), .text(candidate.relativeKey)]
            )
            return CandidateSyncOutcome(updated: 0, unchanged: 1, docsWritten: 0)
        }
        if let prev = previous {
            try deleteDocuments(keys: prev.docKeys, on: store.connection)
        }
        let docs = convertCandidate(candidate, bytes: bytes, includeInternal: includeInternal)
        var newKeys: [String] = []
        for converted in docs {
            let docID = try store.upsertDocument(converted.document)
            try store.replaceSections(forDocumentID: docID, sections: converted.sections, document: converted.document)
            try store.connection.execute(
                """
                INSERT OR REPLACE INTO crawl_state (root_slug, path, status, depth)
                VALUES (?, ?, 'done', ?)
                """,
                bindings: [
                    .text(converted.document.key.rootSlug),
                    .text(converted.document.key.rawValue),
                    .integer(Int64(converted.document.urlDepth))
                ]
            )
            newKeys.append(converted.document.key.rawValue)
        }
        let keysJSON = String(
            decoding: (try? JSONValue.array(newKeys.map(JSONValue.string)).encodedBytes()) ?? [0x5B, 0x5D],
            as: UTF8.self
        )
        try store.connection.execute(
            """
            INSERT OR REPLACE INTO extension_sync_files (rel_path, sha256, doc_keys_json, size, mtime_ns)
            VALUES (?, ?, ?, ?, ?)
            """,
            bindings: [
                .text(candidate.relativeKey), .text(hash), .text(keysJSON),
                .integer(meta.size), .integer(meta.mtimeNS)
            ]
        )
        return CandidateSyncOutcome(updated: 1, unchanged: 0, docsWritten: newKeys.count)
    }

    static func refreshRootsAndMeta(
        discoveredRoots: [String: String],
        canonicalRoot: String,
        options: Options,
        on store: CorpusStore
    ) throws {
        for (slug, displayName) in discoveredRoots {
            let row = try store.connection.queryOne(
                "SELECT COUNT(*) FROM crawl_state WHERE root_slug = ? AND status = 'done'",
                bindings: [.text(slug)]
            )
            let count = Int((try row?.integer(at: 0)) ?? 0)
            guard count > 0 else { continue }
            try store.upsertRoot(
                CorpusRootRecord(
                    slug: slug,
                    displayName: displayName,
                    kind: "package",
                    sourceType: .packages,
                    seedPath: slug,
                    pageCount: count,
                    status: "active"
                )
            )
        }
        try store.connection.execute(
            """
            INSERT OR REPLACE INTO snapshot_meta (key, value) VALUES
                ('extension_id', ?), ('extension_name', ?), ('extension_source_root', ?)
            """,
            bindings: [.text(options.id.rawValue), .text(options.displayName), .text(canonicalRoot)]
        )
    }

    static func loadPreviousState(on connection: SQLiteConnection) throws(ExtensionError) -> [String: SyncFileState] {
        do {
            let rows = try connection.query(
                "SELECT rel_path, sha256, doc_keys_json, size, mtime_ns FROM extension_sync_files"
            )
            var map: [String: SyncFileState] = [:]
            for row in rows {
                let rel = try row.text(at: 0)
                let sha = try row.text(at: 1)
                let keysRaw = try row.text(at: 2)
                var keys: [String] = []
                if let parsed = try? AemiJSON.parse(Array(keysRaw.utf8)).root, let arr = parsed.array {
                    keys = arr.compactMap(\.string)
                }
                map[rel] = SyncFileState(
                    sha256: sha,
                    docKeys: keys,
                    size: try row.integer(at: 3),
                    mtimeNS: try row.integer(at: 4)
                )
            }
            return map
        } catch {
            throw .databaseError("\(error)")
        }
    }

    static func deleteDocuments(keys: [String], on connection: SQLiteConnection) throws(SQLiteError) {
        for key in keys {
            try connection.execute("DELETE FROM documents WHERE key = ?", bindings: [.text(key)])
            try connection.execute("DELETE FROM crawl_state WHERE path = ?", bindings: [.text(key)])
        }
    }

    static func countTotalDocuments(on connection: SQLiteConnection) throws(ExtensionError) -> Int {
        do {
            let row = try connection.queryOne("SELECT COUNT(*) FROM documents")
            return Int((try row?.integer(at: 0)) ?? 0)
        } catch {
            throw .databaseError("\(error)")
        }
    }

    static func fileStat(_ path: String) -> (size: Int64, mtimeNS: Int64) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return (0, 0) }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return (size, Int64(modDate * 1_000_000_000))
    }

    private static func sha256Hex(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: bytes)
            .map { byte in
                let hi = byte >> 4
                let lo = byte & 0x0F
                let chars: [UInt8] = [hi < 10 ? 0x30 + hi : 0x57 + hi, lo < 10 ? 0x30 + lo : 0x57 + lo]
                return String(decoding: chars, as: UTF8.self)
            }
            .joined()
    }
}
