import AemiHTTP
import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import AppleDocsSearch
import AppleDocsStorage
import Foundation

/// Server-rendered HTML and raw/negotiated Markdown pages (`/docs/<key>/`, `/docs/<key>.md`,
/// `/docs/<key>/index.md`, `/docs/<slug>/llms.txt`, and `Accept: text/markdown` content negotiation).
extension WebHTTPResponder {
    func handlePage(_ target: WebRequestTarget, prefersMarkdown: Bool = false) async -> ServerResponse {
        let path = target.path
        do {
            switch path {
                case "/", "/index.html", "/index.md", "/docs", "/docs/":
                    let roots = try await reader.withStore { try CorpusQueryService.listFrameworks(on: $0) }
                    if prefersMarkdown || path == "/index.md" {
                        let md = WebAgentReadiness.renderRootLLMsTxt(frameworks: roots, baseURL: site.baseURL)
                        return markdownResponse(
                            md,
                            canonicalPath: "/",
                            title: WebHTMLRenderer.siteName,
                            cacheControl: "public, max-age=300, stale-while-revalidate=3600",
                            negotiated: path != "/index.md"
                        )
                    }
                    return htmlResponse(
                        WebHTMLRenderer.renderIndexPage(frameworks: roots, provenance: site.provenance),
                        varyAccept: true
                    )
                case "/search":
                    return try await searchPage(query: target.query, prefersMarkdown: prefersMarkdown)
                case "/symbols":
                    return try await symbolsPage(query: target.query, prefersMarkdown: prefersMarkdown)
                case "/fonts":
                    return try await fontsPage(prefersMarkdown: prefersMarkdown)
                default:
                    if path.hasPrefix("/docs/") {
                        return try await documentOrMarkdownPage(
                            path: path,
                            prefix: "/docs/",
                            prefersMarkdown: prefersMarkdown
                        )
                    }
                    if path.hasPrefix("/doc/") {
                        return try await documentOrMarkdownPage(
                            path: path,
                            prefix: "/doc/",
                            prefersMarkdown: prefersMarkdown
                        )
                    }
                    return notFoundPage(path)
            }
        } catch {
            return notFoundPage(path, status: .internalServerError)
        }
    }

    private func symbolsPage(query: [String: String], prefersMarkdown: Bool) async throws -> ServerResponse {
        let text = query["q"] ?? ""
        let scope = query["scope"] == "private" ? "private" : (query["scope"] ?? "")
        let (symbols, pubCount, privCount) = try await reader.withConnection { connection in
            let syms = try AssetQueryService.searchSFSymbols(
                query: text,
                scope: scope.isEmpty ? "public" : scope,
                limit: 60,
                on: connection
            )
            let pub =
                (try? connection.queryOne("SELECT COUNT(*) FROM sf_symbols WHERE scope = 'public'")?.integer(at: 0))
                ?? 0
            let priv =
                (try? connection.queryOne("SELECT COUNT(*) FROM sf_symbols WHERE scope = 'private'")?.integer(at: 0))
                ?? 0
            return (syms, Int(pub), Int(priv))
        }
        // @dl:disable -- Markdown representation for /symbols and /fonts pages
        if prefersMarkdown {
            let base = WebAgentReadiness.normalizedBase(site.baseURL)
            let sample = symbols.prefix(30)
                .map {
                    "- `\($0.name)` (\($0.scope)): `\(base)/api/symbols/\($0.scope)/\($0.name).svg`"
                }
                .joined(separator: "\n")
            let md =
                "# SF Symbols\n\n\(pubCount + privCount) symbols indexed (\(pubCount) public, \(privCount) private).\n\nAPI: `GET \(base)/api/symbols/search?q=<query>`\n\n\(sample)\n"
            return markdownResponse(md, canonicalPath: "/symbols", title: "SF Symbols", negotiated: true)
        }
        return htmlResponse(
            WebHTMLRenderer.renderSymbolsPage(
                query: text,
                scope: scope,
                symbols: symbols,
                publicCount: pubCount,
                privateCount: privCount,
                provenance: site.provenance
            ),
            varyAccept: true
        )
    }

    private func fontsPage(prefersMarkdown: Bool) async throws -> ServerResponse {
        let families = try await reader.withConnection { try AssetQueryService.listAppleFonts(on: $0) }
        if prefersMarkdown {
            let base = WebAgentReadiness.normalizedBase(site.baseURL)
            let list =
                families.map {
                    "- **\($0.displayName)** (`\($0.id)`): \($0.files.count) files — `\(base)/api/fonts/family/\($0.id).zip`"
                }
                .joined(separator: "\n")
            let md =
                "# Apple Fonts\n\n\(families.count) official font families indexed.\n\nAPI: `GET \(base)/api/fonts`\n\n\(list)\n"
            return markdownResponse(md, canonicalPath: "/fonts", title: "Apple Fonts", negotiated: true)
        }
        return htmlResponse(
            WebHTMLRenderer.renderFontsPage(families: families, provenance: site.provenance),
            varyAccept: true
        )
    }

    private func searchPage(query: [String: String], prefersMarkdown: Bool) async throws -> ServerResponse {
        let text = (query["q"] ?? "").trimmingCharacters(in: .whitespaces)
        // @dl:enable
        guard !text.isEmpty else {
            if prefersMarkdown {
                let md =
                    "# Search Documentation\n\nUse `GET \(WebAgentReadiness.normalizedBase(site.baseURL))/.well-known/search?q=<query>` for Markdown search results.\n"
                return markdownResponse(md, canonicalPath: "/search", title: "Search", negotiated: true)
            }
            return htmlResponse(
                WebHTMLRenderer.renderSearchPage(query: "", results: [], provenance: site.provenance),
                varyAccept: true
            )
        }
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
        if prefersMarkdown {
            let md = WebAgentReadiness.formatSearchForAgentsMarkdown(
                query: text,
                results: results,
                baseURL: site.baseURL
            )
            return markdownResponse(
                md,
                canonicalPath: "/search",
                title: "Search: \(text)",
                cacheControl: "public, max-age=60",
                negotiated: true
            )
        }
        return htmlResponse(
            WebHTMLRenderer.renderSearchPage(query: text, results: results, provenance: site.provenance),
            varyAccept: true
        )
    }

    private func documentOrMarkdownPage(
        path: String,
        prefix: String,
        prefersMarkdown: Bool
    ) async throws -> ServerResponse {
        var rawKey = Substring(path.dropFirst(prefix.count))
        while rawKey.hasSuffix("/") { rawKey = rawKey.dropLast() }
        if rawKey.hasSuffix("/llms.txt") {
            return try await frameworkLLMsTxtPage(slug: String(rawKey.dropLast("/llms.txt".count)))
        }
        if rawKey.hasSuffix("/index.html") { rawKey = rawKey.dropLast("/index.html".count) }
        let explicitIndexMD = rawKey.hasSuffix("/index.md")
        if explicitIndexMD { rawKey = rawKey.dropLast("/index.md".count) }
        let explicitDotMD = !explicitIndexMD && rawKey.hasSuffix(".md")
        if explicitDotMD { rawKey = rawKey.dropLast(".md".count) }
        guard let resolved = try await resolveRequestedKey(rawKey: rawKey) else { return notFoundPage(path) }
        guard let key = try? DocumentKey(resolved) else {
            return notFoundPage(path, status: .badRequest)
        }
        if explicitIndexMD || explicitDotMD || prefersMarkdown {
            return try await renderDocumentOrRootMarkdown(
                key: key,
                path: path,
                negotiated: !explicitDotMD && !explicitIndexMD
            )
        }
        if !key.rawValue.contains("/"), let loaded = try await loadRootCollectionIfPresent(slug: key.rawValue) {
            return htmlResponse(
                WebHTMLRenderer.renderCollectionPage(loaded, baseURL: site.baseURL, provenance: site.provenance),
                varyAccept: true
            )
        }
        guard let view = try await reader.withStore({ try WebDocumentView.load(key: key, store: $0) }) else {
            return notFoundPage(path)
        }
        return htmlResponse(
            WebHTMLRenderer.renderDocumentPage(view, baseURL: site.baseURL, provenance: site.provenance),
            varyAccept: true
        )
    }

    private func resolveRequestedKey(rawKey: Substring) async throws -> String? {
        guard let requested = String(rawKey).removingPercentEncoding else { return nil }
        guard WebDocPath.containsHashedSegment(requested) else { return requested }
        return try await reader.withConnection { connection in
            try connection.query(
                "SELECT key FROM documents WHERE key >= ? AND key < ? LIMIT 64",
                bindings: [
                    .text(WebDocPath.lookupPrefix(requested)),
                    .text(WebDocPath.lookupPrefix(requested) + "\u{10FFFF}")
                ]
            )
            .compactMap { try? $0.text(at: 0) }
            .first { WebDocPath.safeKey($0) == requested }
        }
    }

    private func renderDocumentOrRootMarkdown(
        key: DocumentKey,
        path: String,
        negotiated: Bool
    ) async throws -> ServerResponse {
        if let detail = try await reader.withStore({ try CorpusQueryService.readDocument(key: key, on: $0) }) {
            return markdownResponse(
                detail.renderMarkdown(),
                canonicalPath: WebDocPath.href(key.rawValue),
                title: detail.document.title,
                negotiated: negotiated
            )
        }
        if !key.rawValue.contains("/") {
            return try await frameworkLLMsTxtPage(slug: key.rawValue, asMarkdown: true, negotiated: negotiated)
        }
        return notFoundPage(path)
    }

    private func loadRootCollectionIfPresent(slug: String) async throws -> WebScopeGrouping.LoadedCollection? {
        let treeEntry = try? await dataCache.frameworkTreeEntry(slug: slug, using: reader)
        let treeSrc = treeEntry.map { "/data/frameworks/\(slug)/tree.\($0.hash).json" }
        return try await reader.withConnection { conn in
            try WebScopeGrouping.loadRoot(slug: slug, treeSrc: treeSrc, on: conn)
        }
    }
}
