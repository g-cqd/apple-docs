import AemiHTTP
import AppleDocsCommands
import AppleDocsOutput

/// Non-HTML resources: bundled assets, sandboxed SF Symbol SVGs, search & framework tree data, and sitemaps.
extension WebHTTPResponder {
    /// CSP for standalone SVG documents: no script, no subresources, inline styles only.
    static let svgContentSecurityPolicy = "default-src 'none'; style-src 'unsafe-inline'; sandbox"

    /// Serves `path` when it names a resource; `nil` hands the request to the page router.
    func handleResource(path: String) async -> ServerResponse? {
        if path == "/worker/search-worker.js" {
            return response(
                WebAssetCatalog.searchWorker.bytes,
                contentType: WebAssetCatalog.searchWorker.contentType,
                extraHeaders: [(.cacheControl, "public, max-age=86400")]
            )
        }
        if path.hasPrefix("/assets/") {
            let name = String(path.dropFirst("/assets/".count))
            guard let asset = WebAssetCatalog.asset(named: name) else { return .status(.notFound) }
            return response(
                asset.bytes,
                contentType: asset.contentType,
                extraHeaders: [(.cacheControl, "public, max-age=31536000, immutable")]
            )
        }
        if path.hasPrefix("/data/search/") {
            return await searchDataResource(path: path)
        }
        if path.hasPrefix("/data/frameworks/") {
            return await frameworkTreeResource(path: path)
        }
        if path.hasPrefix("/symbols/"), path.hasSuffix(".svg") {
            return await symbolSVG(path: path)
        }
        if path == "/sitemap.xml" || path.hasPrefix("/sitemaps/") {
            return await sitemap(path: path)
        }
        return nil
    }

    private func searchDataResource(path: String) async -> ServerResponse {
        let leaf = String(path.dropFirst("/data/search/".count))
        do {
            let artifacts = try await dataCache.searchArtifacts(using: reader)
            if leaf == "search-manifest.json" {
                return response(
                    artifacts.manifestJSON,
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: [(.cacheControl, "no-cache")]
                )
            }
            if leaf == "title-index.json" || (leaf.hasPrefix("title-index.") && leaf.hasSuffix(".json")) {
                return response(
                    artifacts.titleIndexJSON,
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: [(.cacheControl, "public, max-age=31536000, immutable")]
                )
            }
            if leaf == "aliases.json" || (leaf.hasPrefix("aliases.") && leaf.hasSuffix(".json")) {
                return response(
                    artifacts.aliasesJSON,
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: [(.cacheControl, "public, max-age=31536000, immutable")]
                )
            }
            return .status(.notFound)
        } catch {
            return .status(.internalServerError)
        }
    }

    private func frameworkTreeResource(path: String) async -> ServerResponse {
        // Expected shape: `/data/frameworks/<slug>/tree.<hash>.json` (or `tree.json`)
        let tail = String(path.dropFirst("/data/frameworks/".count))
        let parts = tail.split(separator: "/", maxSplits: 1)
        guard parts.count == 2,
            parts[1].hasPrefix("tree."),
            parts[1].hasSuffix(".json")
        else { return .status(.notFound) }
        let slug = String(parts[0])
        guard WebSitemap.isValidSlug(slug) else { return .status(.notFound) }
        do {
            guard let bytes = try await dataCache.frameworkTree(slug: slug, using: reader)
            else { return .status(.notFound) }
            return response(
                bytes,
                contentType: "application/json; charset=utf-8",
                extraHeaders: [(.cacheControl, "public, max-age=31536000, immutable")]
            )
        } catch {
            return .status(.internalServerError)
        }
    }

    private func symbolSVG(path: String) async -> ServerResponse {
        let parts = path.dropFirst("/symbols/".count).dropLast(".svg".count).split(separator: "/")
        guard parts.count == 2, parts[0] == "public" || parts[0] == "private",
            AssetRenderService.isValidSymbolName(String(parts[1]))
        else { return .status(.notFound) }
        do {
            let svg = try AssetRenderService.renderSFSymbolSVG(
                name: String(parts[1]),
                scope: String(parts[0]),
                size: 64,
                resourcesDirectory: reader.resourcesDirectory
            )
            return response(
                Array(svg.utf8),
                contentType: "image/svg+xml",
                extraHeaders: [(.contentSecurityPolicy, Self.svgContentSecurityPolicy)]
            )
        } catch {
            return .status(.notFound)
        }
    }

    private func sitemap(path: String) async -> ServerResponse {
        do {
            let slugs = try await reader.withStore { store in
                try CorpusQueryService.listFrameworks(on: store).map(\.slug)
            }
            let xml: String
            if path == "/sitemap.xml" {
                xml = WebSitemap.indexXML(baseURL: site.baseURL, frameworkSlugs: slugs)
            } else {
                let stem = String(path.dropFirst("/sitemaps/".count))
                guard stem.hasSuffix(".xml") else { return .status(.notFound) }
                let slug = String(stem.dropLast(".xml".count))
                if slug == WebSitemap.rootSitemapSlug {
                    xml = WebSitemap.urlSetXML(baseURL: site.baseURL, paths: WebSitemap.rootPaths)
                } else {
                    guard WebSitemap.isValidSlug(slug), slugs.contains(slug) else { return .status(.notFound) }
                    let keys = try await reader.withConnection { connection in
                        try CorpusQueryService.documentKeys(
                            framework: slug,
                            limit: WebSitemap.maxURLsPerSitemap - 1,
                            on: connection
                        )
                    }
                    let paths = ([WebDocPath.href(slug)] + keys.filter { $0 != slug }.map { WebDocPath.href($0) })
                    xml = WebSitemap.urlSetXML(baseURL: site.baseURL, paths: paths)
                }
            }
            return response(Array(xml.utf8), contentType: "application/xml; charset=utf-8")
        } catch {
            return .status(.internalServerError)
        }
    }
}
