import AppleDocsCore
import AppleDocsStorage

extension StaticSiteBuilder {
    /// Renders `keys` to `docs/<key>/index.html` with `concurrency` workers using framework-contiguous
    /// LPT-balanced partitions and a shared read-only ``StaticSiteExportIndex`` so each worker hits
    /// contiguous SQLite B-tree pages and performs zero per-page SQLite queries for link verification,
    /// child listings, or SE proposal references.
    static func exportPages(
        _ keys: [String],
        roots: [CorpusRootRecord],
        exportIndex: StaticSiteExportIndex,
        databasePath: String,
        output: StaticSiteOutput,
        concurrency: Int
    ) async throws -> (exported: [String], failures: Int) {
        let partitions = partitionByFramework(keys, workers: max(1, min(concurrency, keys.count)))
        let rootsBySlug = Dictionary(roots.map { ($0.slug, $0) }, uniquingKeysWith: { _, latest in latest })
        return try await withThrowingTaskGroup(of: (exported: [String], failures: Int).self) { group in
            for bucket in partitions where !bucket.isEmpty {
                group.addTask {
                    try exportBucket(
                        bucket,
                        rootsBySlug: rootsBySlug,
                        exportIndex: exportIndex,
                        databasePath: databasePath,
                        output: output
                    )
                }
            }
            var exported: [String] = []
            exported.reserveCapacity(keys.count)
            var failures = 0
            for try await result in group {
                exported += result.exported
                failures += result.failures
            }
            return (exported.sorted(), failures)
        }
    }

    /// Groups keys by framework (keeping keys sorted within each framework for B-tree and directory locality)
    /// and distributes chunks across `workers` using longest-processing-time-first balancing.
    private static func partitionByFramework(_ keys: [String], workers: Int) -> [[String]] {
        guard workers > 1, !keys.isEmpty else { return keys.isEmpty ? [] : [keys] }
        var byFramework: [String: [String]] = [:]
        for key in keys {
            let slug = key.split(separator: "/").first.map(String.init) ?? key
            byFramework[slug, default: []].append(key)
        }
        let targetChunk = max(64, (keys.count + workers * 4 - 1) / (workers * 4))
        var chunks: [[String]] = []
        for (_, fwKeys) in byFramework.sorted(by: { $0.value.count > $1.value.count }) {
            let sorted = fwKeys.sorted()
            var start = 0
            while start < sorted.count {
                let end = min(start + targetChunk, sorted.count)
                chunks.append(Array(sorted[start ..< end]))
                start = end
            }
        }
        chunks.sort { $0.count > $1.count }
        var buckets = Array(repeating: [String](), count: workers)
        var loads = Array(repeating: 0, count: workers)
        for chunk in chunks {
            var lightest = 0
            for idx in 1 ..< workers where loads[idx] < loads[lightest] {
                lightest = idx
            }
            buckets[lightest].append(contentsOf: chunk)
            loads[lightest] += chunk.count
        }
        return buckets
    }

    private static func exportBucket(
        _ keys: [String],
        rootsBySlug: [String: CorpusRootRecord],
        exportIndex: StaticSiteExportIndex,
        databasePath: String,
        output: StaticSiteOutput
    ) throws -> (exported: [String], failures: Int) {
        let store: CorpusStore
        do { store = try CorpusStore(path: databasePath, options: .readOnly) } catch {
            throw BuildError.database("\(error)")
        }
        defer { store.close() }

        var exported: [String] = []
        exported.reserveCapacity(keys.count)
        var failures = 0
        var leafKeys: [String] = []
        leafKeys.reserveCapacity(keys.count)

        for rawKey in keys {
            if !rawKey.contains("/") {
                do {
                    let key = try DocumentKey(rawKey)
                    if try exportRootCollectionIfPresent(slug: key.rootSlug, store: store, output: output) {
                        exported.append(key.rawValue)
                        continue
                    }
                } catch {
                    failures += 1
                    continue
                }
            }
            leafKeys.append(rawKey)
        }

        var offset = 0
        while offset < leafKeys.count {
            let end = min(offset + 256, leafKeys.count)
            let batch = Array(leafKeys[offset ..< end])
            offset = end
            let res = exportLeafBatch(
                batch,
                store: store,
                rootsBySlug: rootsBySlug,
                exportIndex: exportIndex,
                output: output
            )
            exported.append(contentsOf: res.exported)
            failures += res.failures
        }
        return (exported, failures)
    }

    private static func exportLeafBatch(
        _ batch: [String],
        store: CorpusStore,
        rootsBySlug: [String: CorpusRootRecord],
        exportIndex: StaticSiteExportIndex,
        output: StaticSiteOutput
    ) -> (exported: [String], failures: Int) {
        let docsByKey = (try? store.documentsWithIDs(forKeys: batch)) ?? [:]
        let sectionsByID = (try? store.sectionsByDocumentID(forDocumentIDs: docsByKey.values.map(\.id))) ?? [:]
        let relatedByKey = (try? exportIndex.relatedDocumentsByKey(forKeys: batch, on: store.connection)) ?? [:]
        var exported: [String] = []
        exported.reserveCapacity(batch.count)
        var failures = 0
        for rawKey in batch {
            do {
                let key = try DocumentKey(rawKey)
                let found = docsByKey[key.rawValue]
                let source = WebDocumentView.BatchedSource(
                    document: found?.document,
                    sections: found.flatMap { sectionsByID[$0.id] } ?? [],
                    related: found == nil ? [] : (relatedByKey[key.rawValue] ?? [])
                )
                guard
                    let view = try WebDocumentView.loadBatched(
                        key: key,
                        source: source,
                        rootsBySlug: rootsBySlug,
                        exportIndex: exportIndex,
                        on: store.connection
                    )
                else {
                    failures += 1
                    continue
                }
                try output.writeHTML(
                    WebHTMLRenderer.renderDocumentPage(
                        view,
                        baseURL: output.site.baseURL,
                        provenance: output.site.provenance
                    ),
                    to: "docs/\(WebDocPath.safeKey(key.rawValue))/index.html"
                )
                exported.append(key.rawValue)
            } catch {
                failures += 1
            }
        }
        return (exported, failures)
    }

    private static func exportRootCollectionIfPresent(
        slug: String,
        store: CorpusStore,
        output: StaticSiteOutput
    ) throws -> Bool {
        var treeSrc: String?
        if let tree = try WebDataCache.buildFrameworkTreeEntry(slug: slug, on: store.connection) {
            let rel = "data/frameworks/\(slug)/tree.\(tree.hash).json"
            try output.write(tree.bytes, to: rel)
            treeSrc = "/\(rel)"
        }
        guard let loaded = try WebScopeGrouping.loadRoot(slug: slug, treeSrc: treeSrc, on: store.connection) else {
            return false
        }
        try output.writeHTML(
            WebHTMLRenderer.renderCollectionPage(
                loaded,
                baseURL: output.site.baseURL,
                provenance: output.site.provenance
            ),
            to: "docs/\(WebDocPath.safeKey(slug))/index.html"
        )
        return true
    }
}
