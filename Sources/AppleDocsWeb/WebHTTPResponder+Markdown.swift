import AemiHTTP
import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import AppleDocsSearch
import AppleDocsStorage
import Foundation

/// Per-framework `llms.txt` and Markdown content-negotiation helpers for ``WebHTTPResponder``.
extension WebHTTPResponder {
    /// Per-framework `/docs/<slug>/llms.txt` (or negotiated framework Markdown overview).
    func frameworkLLMsTxtPage(slug: String, asMarkdown: Bool = false, negotiated: Bool = false) async throws
        -> ServerResponse
    {
        guard let (root, entries) = try await loadFrameworkLLMsEntries(slug: slug) else {
            return notFoundPage("/docs/\(slug)/llms.txt")
        }
        let body = WebAgentReadiness.renderFrameworkLLMsTxt(root: root, entries: entries, baseURL: site.baseURL)
        if asMarkdown {
            return markdownResponse(
                body,
                canonicalPath: WebDocPath.href(slug),
                title: root.displayName,
                negotiated: negotiated
            )
        }
        return plainTextLLMsResponse(body)
    }

    // @dl:disable -- root + page summary SQL query for framework llms.txt
    private func loadFrameworkLLMsEntries(slug: String) async throws -> (
        CorpusRootRecord, [WebAgentReadiness.FrameworkPageSummary]
    )? {
        try await reader.withConnection { conn -> (CorpusRootRecord, [WebAgentReadiness.FrameworkPageSummary])? in
            guard
                let r = try conn.queryOne(
                    "SELECT slug, display_name, kind, source_type, seed_path, page_count FROM roots WHERE slug = ? LIMIT 1",
                    bindings: [.text(slug)]
                )
            else { return nil }
            let root = CorpusRootRecord(
                slug: try r.text(at: 0),
                displayName: try r.text(at: 1),
                kind: try r.text(at: 2),
                sourceType: SourceKind(rawValue: try r.text(at: 3)) ?? .appleDocC,
                seedPath: try r.optionalText(at: 4),
                pageCount: Int(try r.integer(at: 5))
            )
            let rows = try conn.query(
                "SELECT key, title, abstract_text, role_heading FROM documents WHERE framework = ? OR key LIKE ? ORDER BY COALESCE(url_depth, 99), title LIMIT 501",
                bindings: [.text(slug), .text("\(slug)/%")]
            )
            return (
                root,
                try rows.map {
                    WebAgentReadiness.FrameworkPageSummary(
                        key: try $0.text(at: 0),
                        title: try $0.text(at: 1),
                        abstract: try $0.optionalText(at: 2),
                        roleHeading: try $0.optionalText(at: 3)
                    )
                }
            )
            // @dl:enable
        }
    }

    func svgResponse(_ svg: String, cacheControl: String = "public, max-age=86400") -> ServerResponse {
        response(
            Array(svg.utf8),
            contentType: "image/svg+xml; charset=utf-8",
            extraHeaders: [
                (.contentSecurityPolicy, Self.svgContentSecurityPolicy),
                (.cacheControl, cacheControl)
            ]
        )
    }

    func plainTextLLMsResponse(_ body: String, cacheControl: String = "public, max-age=3600") -> ServerResponse {
        response(
            Array(body.utf8),
            contentType: "text/plain; charset=utf-8",
            extraHeaders: [
                (.cacheControl, cacheControl),
                (WebAgentReadiness.xMarkdownTokensField, "\(WebAgentReadiness.estimatedTokenCount(for: body))")
            ]
        )
    }

    func markdownResponse(
        _ markdown: String,
        canonicalPath: String? = nil,
        title: String? = nil,
        cacheControl: String = "public, max-age=86400, stale-while-revalidate=604800",
        negotiated: Bool = false
    ) -> ServerResponse {
        let body: String =
            if let canonicalPath, let title {
                WebAgentReadiness.markdownFrontMatter(baseURL: site.baseURL, canonicalPath: canonicalPath, title: title)
                    + markdown
            } else {
                markdown
            }
        var extra: [(HTTPFieldName, String)] = [
            (.cacheControl, cacheControl),
            (WebAgentReadiness.xMarkdownTokensField, "\(WebAgentReadiness.estimatedTokenCount(for: body))")
        ]
        if negotiated { extra.append((.vary, "Accept")) }
        return response(Array(body.utf8), contentType: "text/markdown; charset=utf-8", extraHeaders: extra)
    }
}
