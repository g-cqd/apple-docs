import AemiHTTP
import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import AppleDocsSearch
import AppleDocsStorage
import Foundation

/// Server-rendered HTML and raw Markdown pages (`/docs/<key>/`, `/docs/<key>.md`, and `/doc/<key>` compat).
extension WebHTTPResponder {
    func handlePage(_ target: WebRequestTarget) async -> ServerResponse {
        let path = target.path
        do {
            switch path {
                case "/", "/index.html":
                    let roots = try await reader.withStore { try CorpusQueryService.listFrameworks(on: $0) }
                    return htmlResponse(WebHTMLRenderer.renderIndexPage(frameworks: roots))
                case "/search":
                    return try await searchPage(query: target.query)
                case "/symbols":
                    let query = target.query["q"] ?? ""
                    let scope = target.query["scope"] == "private" ? "private" : (target.query["scope"] ?? "")
                    let (symbols, pubCount, privCount) = try await reader.withConnection { connection in
                        let syms = try AssetQueryService.searchSFSymbols(
                            query: query,
                            scope: scope.isEmpty ? "public" : scope,
                            limit: 60,
                            on: connection
                        )
                        let pub =
                            (try? connection.queryOne("SELECT COUNT(*) FROM sf_symbols WHERE scope = 'public'")?
                                .integer(at: 0)) ?? 0
                        let priv =
                            (try? connection.queryOne("SELECT COUNT(*) FROM sf_symbols WHERE scope = 'private'")?
                                .integer(at: 0)) ?? 0
                        return (syms, Int(pub), Int(priv))
                    }
                    return htmlResponse(
                        WebHTMLRenderer.renderSymbolsPage(
                            query: query,
                            scope: scope,
                            symbols: symbols,
                            publicCount: pubCount,
                            privateCount: privCount
                        )
                    )
                case "/fonts":
                    let families = try await reader.withConnection { try AssetQueryService.listAppleFonts(on: $0) }
                    return htmlResponse(WebHTMLRenderer.renderFontsPage(families: families))
                default:
                    if path.hasPrefix("/docs/") {
                        return try await documentOrMarkdownPage(path: path, prefix: "/docs/")
                    }
                    if path.hasPrefix("/doc/") {
                        return try await documentOrMarkdownPage(path: path, prefix: "/doc/")
                    }
                    return notFoundPage(path)
            }
        } catch {
            return htmlResponse(WebHTMLRenderer.renderNotFoundPage(path: path), status: .internalServerError)
        }
    }

    private func searchPage(query: [String: String]) async throws -> ServerResponse {
        let text = (query["q"] ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return htmlResponse(WebHTMLRenderer.renderSearchPage(query: "", results: [])) }
        let request = CorpusSearchRequest(
            query: text,
            framework: query["framework"],
            kind: query["kind"],
            language: query["language"],
            limit: 50
        )
        let semantic = await reader.semanticResources()
        let results = try await reader.withConnection {
            try CorpusQueryService.search(request, semantic: semantic, on: $0)
        }
        return htmlResponse(WebHTMLRenderer.renderSearchPage(query: text, results: results))
    }

    private func documentOrMarkdownPage(path: String, prefix: String) async throws -> ServerResponse {
        var rawKey = Substring(path.dropFirst(prefix.count))
        while rawKey.hasSuffix("/") { rawKey = rawKey.dropLast() }
        if rawKey.hasSuffix("/index.html") { rawKey = rawKey.dropLast("/index.html".count) }
        let wantsMarkdown = rawKey.hasSuffix(".md")
        if wantsMarkdown {
            rawKey = rawKey.dropLast(".md".count)
        }
        // Links percent-encode keys (`WebDocPath.href`): decode exactly once.
        guard let requested = String(rawKey).removingPercentEncoding else {
            return htmlResponse(WebHTMLRenderer.renderNotFoundPage(path: path), status: .badRequest)
        }
        let resolved: String? =
            WebDocPath.containsHashedSegment(requested)
            ? try await reader.withConnection { connection in
                // A hashed path maps back to the one key whose safe form it is (keys sharing the prefix).
                try connection.query(
                    "SELECT key FROM documents WHERE key >= ? AND key < ? LIMIT 64",
                    bindings: [
                        .text(WebDocPath.lookupPrefix(requested)),
                        .text(WebDocPath.lookupPrefix(requested) + "\u{10FFFF}")
                    ]
                )
                .compactMap { try? $0.text(at: 0) }
                .first { WebDocPath.safeKey($0) == requested }
            } : requested
        guard let resolved else { return notFoundPage(path) }
        guard let key = try? DocumentKey(resolved) else {
            return htmlResponse(WebHTMLRenderer.renderNotFoundPage(path: path), status: .badRequest)
        }
        if wantsMarkdown {
            guard
                let detail = try await reader.withStore({
                    try CorpusQueryService.readDocument(key: key, on: $0)
                })
            else {
                return notFoundPage(path)
            }
            return response(
                Array(detail.renderMarkdown().utf8),
                contentType: "text/markdown; charset=utf-8",
                extraHeaders: [(.cacheControl, "public, max-age=86400, stale-while-revalidate=604800")]
            )
        }
        if !key.rawValue.contains("/"),
            let loaded = try await loadRootCollectionIfPresent(slug: key.rawValue)
        {
            return htmlResponse(WebHTMLRenderer.renderCollectionPage(loaded, baseURL: site.baseURL))
        }
        guard let view = try await reader.withStore({ try WebDocumentView.load(key: key, store: $0) }) else {
            return notFoundPage(path)
        }
        return htmlResponse(WebHTMLRenderer.renderDocumentPage(view, baseURL: site.baseURL))
    }

    private func loadRootCollectionIfPresent(slug: String) async throws -> WebScopeGrouping.LoadedCollection? {
        let treeEntry = try? await dataCache.frameworkTreeEntry(slug: slug, using: reader)
        let treeSrc = treeEntry.map { "/data/frameworks/\(slug)/tree.\($0.hash).json" }
        return try await reader.withConnection { conn in
            try WebScopeGrouping.loadRoot(slug: slug, treeSrc: treeSrc, on: conn)
        }
    }
}
