import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import AppleDocsStorage

extension StaticSiteBuilder {
    /// Writes everything that is not a document page: landing/search/symbols/fonts/404 pages, assets,
    /// sitemaps, discovery files, `api/frameworks.json`, and the export marker.
    static func writeSiteFiles(
        plan: ExportPlan,
        exportedKeys: [String],
        exportIndex: StaticSiteExportIndex,
        databasePath: String,
        output: StaticSiteOutput,
        options: Options
    ) async throws {
        let base = options.site.baseURL
        func write(_ text: String, _ path: String) throws { try output.write(Array(text.utf8), to: path) }
        func page(_ html: String, _ path: String) throws { try output.writeHTML(html, to: path) }

        try writeCoreHTMLPages(plan: plan, output: output, page: page)
        try write(
            StaticSearchIndex.build(keys: exportedKeys, from: exportIndex),
            "search/title-index.json"
        )
        try writeSearchWorkerArtifacts(databasePath: databasePath, exportIndex: exportIndex, output: output)
        for (name, asset) in WebAssetCatalog.assets { try output.write(asset.bytes, to: "assets/\(name)") }
        try output.write(WebAssetCatalog.searchWorker.bytes, to: "worker/search-worker.js")
        try write(WebAgentReadiness.robotsTxt(baseURL: base), "robots.txt")
        let baseTrim = base.hasSuffix("/") ? String(base.dropLast()) : base
        let openSearch = """
            <?xml version="1.0" encoding="UTF-8"?>
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <ShortName>Apple Docs</ShortName>
              <LongName>Apple Developer Docs</LongName>
              <Description>Search Apple Developer Docs</Description>
              <InputEncoding>UTF-8</InputEncoding>
              <Url type="text/html" template="\(baseTrim)/search?q={searchTerms}"/>
            </OpenSearchDescription>
            """
        try write(openSearch, "opensearch.xml")
        try write(WebAgentReadiness.renderRootLLMsTxt(frameworks: plan.frameworks, baseURL: base), "llms.txt")
        try write("Contact: https://github.com/g-cqd/apple-docs/security/advisories\n", ".well-known/security.txt")
        try write(WebAgentReadiness.apiCatalogJSON(baseURL: base), ".well-known/api-catalog")
        try write(WebAgentReadiness.mcpServerCardJSON(baseURL: base), ".well-known/mcp/server-card.json")
        try write(WebAgentReadiness.ardCatalogJSON(baseURL: base), ".well-known/ai-catalog.json")
        try write(WebAgentReadiness.a2aAgentCardJSON(baseURL: base), ".well-known/agent-card.json")
        try write(WebAgentReadiness.agentSkillsIndexJSON(baseURL: base), ".well-known/agent-skills/index.json")
        for skill in WebAgentReadiness.skills(baseURL: base) {
            try write(skill.markdown, String(skill.path.dropFirst()))
        }
        try write(try PublicProjection.encodeJSON(plan.frameworks, pretty: true), "api/frameworks.json")

        var byFramework: [String: [String]] = [:]
        for key in exportedKeys {
            byFramework[key.split(separator: "/").first.map(String.init) ?? key, default: []].append(key)
        }
        let slugs = byFramework.keys.filter(WebSitemap.isValidSlug).sorted()
        try write(WebSitemap.indexXML(baseURL: base, frameworkSlugs: slugs), "sitemap.xml")
        try write(
            WebSitemap.urlSetXML(baseURL: base, paths: WebSitemap.rootPaths),
            "sitemaps/\(WebSitemap.rootSitemapSlug).xml"
        )
        for slug in slugs {
            let paths = (byFramework[slug] ?? []).map { WebDocPath.href($0) }
            try write(WebSitemap.urlSetXML(baseURL: base, paths: paths), "sitemaps/\(slug).xml")
        }
        try await writeAssetPages(
            databasePath: databasePath,
            output: output,
            resourcesDirectory: options.resourcesDirectory,
            concurrency: options.concurrency
        )
        try output.writeMarkerManifest(to: markerFileName)
    }

    private static func writeSearchWorkerArtifacts(
        databasePath: String,
        exportIndex: StaticSiteExportIndex,
        output: StaticSiteOutput
    ) throws {
        let store = try CorpusStore(path: databasePath, options: .readOnly)
        defer { store.close() }
        let artifacts = try WebDataCache.buildSearchArtifacts(on: store.connection, exportIndex: exportIndex)
        try output.write(artifacts.manifestJSON, to: "data/search/search-manifest.json")
        try output.write(artifacts.titleIndexJSON, to: "data/search/title-index.\(artifacts.titleIndexHash).json")
        try output.write(artifacts.aliasesJSON, to: "data/search/aliases.\(artifacts.aliasesHash).json")
    }

    private static func writeAssetPages(
        databasePath: String,
        output: StaticSiteOutput,
        resourcesDirectory: String?,
        concurrency: Int
    ) async throws {
        let store = try CorpusStore(path: databasePath, options: .readOnly)
        defer { store.close() }
        let symbols = try AssetQueryService.searchSFSymbols(query: "", limit: 300, on: store.connection)
        let families = try AssetQueryService.listAppleFonts(on: store.connection)
        let resources = resourcesDirectory ?? CorpusPaths.defaultResourcesDirectory()

        let workers = max(1, min(concurrency, symbols.count))
        var renderedByIndex: [Int: PublicSFSymbol] = [:]
        renderedByIndex.reserveCapacity(symbols.count)
        try await withThrowingTaskGroup(of: [(Int, PublicSFSymbol)].self) { group in
            for worker in 0 ..< workers {
                group.addTask {
                    var local: [(Int, PublicSFSymbol)] = []
                    for idx in Swift.stride(from: worker, to: symbols.count, by: workers) {
                        let symbol = symbols[idx]
                        guard
                            let svg = try? AssetRenderService.renderSFSymbolSVG(
                                name: symbol.name,
                                scope: symbol.scope,
                                size: 64,
                                resourcesDirectory: resources
                            )
                        else { continue }
                        try output.write(Array(svg.utf8), to: "symbols/\(symbol.scope)/\(symbol.name).svg")
                        local.append((idx, symbol))
                    }
                    return local
                }
            }
            for try await batch in group {
                for (idx, sym) in batch { renderedByIndex[idx] = sym }
            }
        }
        let rendered = symbols.indices.compactMap { renderedByIndex[$0] }
        let symbolsPage = WebHTMLRenderer.renderSymbolsPage(
            query: "",
            scope: "public",
            symbols: rendered,
            provenance: output.site.provenance
        )
        try output.writeHTML(symbolsPage, to: "symbols/index.html")
        try output.writeHTML(
            WebHTMLRenderer.renderFontsPage(families: families, provenance: output.site.provenance),
            to: "fonts/index.html"
        )
    }

    private static func writeCoreHTMLPages(
        plan: ExportPlan,
        output: StaticSiteOutput,
        page: (String, String) throws -> Void
    ) throws {
        let prov = output.site.provenance
        try page(WebHTMLRenderer.renderIndexPage(frameworks: plan.frameworks, provenance: prov), "index.html")
        try page(WebHTMLRenderer.renderNotFoundPage(path: "this address", provenance: prov), "404.html")
        try page(
            WebHTMLRenderer.renderStaticSearchPage(indexPath: "/search/title-index.json", provenance: prov),
            "search/index.html"
        )
    }
}
