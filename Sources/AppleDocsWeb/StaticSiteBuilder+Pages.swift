import AppleDocsCore
import AppleDocsStorage

extension StaticSiteBuilder {
    /// Renders `keys` to `docs/<key>/index.html` with `concurrency` workers, each owning one read-only store
    /// and a strided share of the keys. Top-level roots emit curated collection/tree pages plus their lazy
    /// `/data/frameworks/<slug>/tree.<hash>.json` payload so interactive scopes work identically to `web serve`.
    static func exportPages(
        _ keys: [String],
        roots: [CorpusRootRecord],
        databasePath: String,
        output: StaticSiteOutput,
        concurrency: Int
    ) async throws -> (exported: [String], failures: Int) {
        let workers = max(1, min(concurrency, keys.count))
        let rootsBySlug = Dictionary(roots.map { ($0.slug, $0) }, uniquingKeysWith: { _, latest in latest })
        return try await withThrowingTaskGroup(of: (exported: [String], failures: Int).self) { group in
            for worker in 0 ..< workers {
                group.addTask {
                    try exportSlice(
                        keys,
                        worker: worker,
                        stride: workers,
                        rootsBySlug: rootsBySlug,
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

    private static func exportSlice(
        _ keys: [String],
        worker: Int,
        stride step: Int,
        rootsBySlug: [String: CorpusRootRecord],
        databasePath: String,
        output: StaticSiteOutput
    ) throws -> (exported: [String], failures: Int) {
        let store: CorpusStore
        do { store = try CorpusStore(path: databasePath, options: .readOnly) } catch {
            throw BuildError.database("\(error)")
        }
        defer { store.close() }
        var rootTitlesBySlug: [String: String] = [:]
        var exported: [String] = []
        var failures = 0
        for index in Swift.stride(from: worker, to: keys.count, by: step) {
            do {
                let key = try DocumentKey(keys[index])
                let slug = key.rootSlug
                if !key.rawValue.contains("/"),
                    try exportRootCollectionIfPresent(slug: slug, store: store, output: output)
                {
                    exported.append(key.rawValue)
                    continue
                }
                if rootsBySlug[slug]?.displayName == slug, rootTitlesBySlug[slug] == nil,
                    let rootKey = try? DocumentKey(slug)
                {
                    rootTitlesBySlug[slug] = (try? store.document(forKey: rootKey))?.title ?? slug
                }
                guard
                    let view = try WebDocumentView.load(
                        key: key,
                        store: store,
                        rootsBySlug: rootsBySlug,
                        rootTitlesBySlug: rootTitlesBySlug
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
