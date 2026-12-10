import AemiHTTP
import AppleDocsCommands
import AppleDocsCore
import AppleDocsStorage

extension WebHTTPResponder {
    func routePrefixedPage(path: String, prefersMarkdown: Bool) async throws -> ServerResponse {
        if path.hasPrefix("/orphans/") {
            return try await serveOrphansFrameworkPage(path: path)
        }
        if path.hasPrefix("/docs/") {
            return try await documentOrMarkdownPage(path: path, prefix: "/docs/", prefersMarkdown: prefersMarkdown)
        }
        if path.hasPrefix("/doc/") {
            return try await documentOrMarkdownPage(path: path, prefix: "/doc/", prefersMarkdown: prefersMarkdown)
        }
        return notFoundPage(path)
    }

    func serveOrphansIndexPage() async throws -> ServerResponse {
        let summary = try await dataCache.orphanSummary(using: reader)
        return htmlResponse(WebHTMLRenderer.renderOrphansIndexPage(summary, provenance: site.provenance))
    }

    func serveOrphansFrameworkPage(path: String) async throws -> ServerResponse {
        var slug = String(path.dropFirst("/orphans/".count))
        while slug.hasSuffix("/") { slug.removeLast() }
        guard !slug.isEmpty, !slug.contains("/"),
            let valid = try? DocumentKey(slug)
        else {
            return notFoundPage(path, status: .badRequest)
        }
        let detail = try await reader.withStore { store in
            try WebOrphanCatalog.loadFramework(slug: valid.rawValue, on: store.connection)
        }
        guard let detail else { return notFoundPage(path) }
        return htmlResponse(WebHTMLRenderer.renderOrphansFrameworkPage(detail, provenance: site.provenance))
    }
}
