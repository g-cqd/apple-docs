import AppleDocsContent
import AppleDocsCore
import AppleDocsStorage
import Foundation
import SourceCorpus

/// Incremental indexer turning a Swift project (Markdown + DocC articles + Swift declarations +
/// optional `.doccarchive` + optional SwiftPM dependencies) into a self-contained `CorpusSchemaV1`
/// SQLite extension database.
public enum ProjectExtensionIndexer: Sendable {
    /// Options controlling what ``sync(projectRoot:databasePath:options:)`` indexes.
    public struct Options: Hashable, Sendable {
        public var id: ExtensionID
        public var displayName: String
        public var includeDependencies: Bool
        public var includeInternal: Bool
        public var doccArchivePath: String?

        public init(
            id: ExtensionID,
            displayName: String,
            includeDependencies: Bool = false,
            includeInternal: Bool = false,
            doccArchivePath: String? = nil
        ) {
            self.id = id
            self.displayName = displayName
            self.includeDependencies = includeDependencies
            self.includeInternal = includeInternal
            self.doccArchivePath = doccArchivePath
        }
    }

    struct CandidateFile: Sendable {
        enum Kind: Sendable {
            case markdown(rootSlug: String, displayName: String, keyPath: String)
            case swift(moduleSlug: String, moduleDisplayName: String)
        }
        let absolutePath: String
        let relativeKey: String
        let kind: Kind
    }

    struct SyncFileState: Sendable {
        let sha256: String
        let docKeys: [String]
        let size: Int64
        let mtimeNS: Int64
    }

    private struct SyncCounters {
        var updated = 0
        var unchanged = 0
        var removed = 0
        var docsWritten = 0
    }

    /// Performs an incremental sync of `projectRoot` into `databasePath`.
    public static func sync(
        projectRoot: String,
        databasePath: String,
        options: Options
    ) throws(ExtensionError) -> ExtensionSyncReport {
        let canonicalRoot = try validatedDirectory(projectRoot)
        let store = try openWritableStore(at: databasePath)
        defer { store.close() }
        try ensureSyncTable(on: store.connection)

        let candidates = discoverCandidates(projectRoot: canonicalRoot, options: options)
        let previous = try loadPreviousState(on: store.connection)
        var counters = SyncCounters()
        var discoveredRoots: [String: String] = [options.id.rawValue: options.displayName]

        try runInTransaction(on: store.connection) {
            counters.removed = try removeDeletedFiles(
                previous: previous,
                currentKeys: Set(candidates.map(\.relativeKey)),
                on: store.connection
            )
            for candidate in candidates {
                recordRoot(for: candidate, into: &discoveredRoots)
                let outcome = try syncCandidate(
                    candidate,
                    previous: previous[candidate.relativeKey],
                    includeInternal: options.includeInternal,
                    on: store
                )
                counters.updated += outcome.updated
                counters.unchanged += outcome.unchanged
                counters.docsWritten += outcome.docsWritten
            }
            if let archivePath = options.doccArchivePath, FileManager.default.fileExists(atPath: archivePath) {
                let imported = try DocCArchiveImporter.importArchive(at: archivePath, into: store)
                counters.docsWritten += imported.documents
                for slug in imported.rootSlugs where discoveredRoots[slug] == nil {
                    discoveredRoots[slug] = slug
                }
            }
            try refreshRootsAndMeta(
                discoveredRoots: discoveredRoots,
                canonicalRoot: canonicalRoot,
                options: options,
                on: store
            )
        }

        let totalDocs = try countTotalDocuments(on: store.connection)
        return ExtensionSyncReport(
            id: options.id.rawValue,
            databasePath: databasePath,
            filesScanned: candidates.count,
            filesUpdated: counters.updated,
            filesUnchanged: counters.unchanged,
            filesRemoved: counters.removed,
            documentsWritten: counters.docsWritten,
            totalDocuments: totalDocs
        )
    }

    /// Lightweight staleness check (`stat` only, no parsing) returning `true` when any tracked file
    /// in `projectRoot` was added, removed, resized, or modified since the last sync.
    public static func isStale(
        projectRoot: String,
        databasePath: String,
        options: Options
    ) -> Bool {
        guard FileManager.default.fileExists(atPath: databasePath),
            let store = try? CorpusStore(path: databasePath, options: .readOnly)
        else { return true }
        defer { store.close() }
        guard let previous = try? loadPreviousState(on: store.connection) else { return true }
        let candidates = discoverCandidates(projectRoot: SourcePath.canonical(projectRoot), options: options)
        guard candidates.count == previous.count else { return true }
        return candidates.contains { candidate in
            guard let prev = previous[candidate.relativeKey] else { return true }
            let meta = fileStat(candidate.absolutePath)
            return meta.size != prev.size || meta.mtimeNS != prev.mtimeNS
        }
    }

    private static func recordRoot(for candidate: CandidateFile, into roots: inout [String: String]) {
        switch candidate.kind {
            case .markdown(let slug, let display, _), .swift(let slug, let display):
                roots[slug] = display
        }
    }
}
