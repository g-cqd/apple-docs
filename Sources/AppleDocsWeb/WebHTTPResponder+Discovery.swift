import AemiHTTP
import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import AppleDocsSearch
import AppleDocsStorage
import Foundation

/// Discovery & Agent-Readiness (`isitagentready.com`) HTTP routes for ``WebHTTPResponder``.
extension WebHTTPResponder {
    func handleDiscovery(target: WebRequestTarget) async -> ServerResponse? {
        switch target.path {
            case "/healthz":
                return .json(
                    Array(#"{"status":"ok","service":"apple-docs-web","version":"\#(AppleDocsVersion.current)"}"#.utf8),
                    status: .ok
                )
            case "/readyz":
                return await readinessResponse()
            case "/robots.txt":
                return response(
                    Array(WebAgentReadiness.robotsTxt(baseURL: site.baseURL).utf8),
                    contentType: "text/plain; charset=utf-8",
                    extraHeaders: [(.cacheControl, "public, max-age=3600")]
                )
            case "/opensearch.xml":
                return openSearchResponse()
            case "/llms.txt":
                return await rootLLMsTxtResponse()
            case "/.well-known/security.txt":
                return .text("Contact: https://github.com/g-cqd/apple-docs/security/advisories\n", status: .ok)
            case "/.well-known/api-catalog":
                return wellKnownJSON(
                    WebAgentReadiness.apiCatalogJSON(baseURL: site.baseURL),
                    type: "application/linkset+json"
                )
            case "/.well-known/mcp/server-card.json":
                return wellKnownJSON(WebAgentReadiness.mcpServerCardJSON(baseURL: site.baseURL))
            case "/.well-known/ai-catalog.json":
                return wellKnownJSON(WebAgentReadiness.ardCatalogJSON(baseURL: site.baseURL))
            case "/.well-known/agent-card.json":
                return wellKnownJSON(WebAgentReadiness.a2aAgentCardJSON(baseURL: site.baseURL))
            case "/.well-known/agent-skills/index.json":
                return wellKnownJSON(WebAgentReadiness.agentSkillsIndexJSON(baseURL: site.baseURL))
            case "/.well-known/search":
                return await handleSearchForAgents(query: target.query)
            default:
                if target.path.hasPrefix("/.well-known/agent-skills/") {
                    return handleAgentSkillMarkdown(path: target.path)
                }
                return nil
        }
    }

    private func wellKnownJSON(_ json: String, type: String = "application/json; charset=utf-8") -> ServerResponse {
        response(
            Array(json.utf8),
            contentType: type,
            extraHeaders: [(.cacheControl, "public, max-age=3600"), (.accessControlAllowOrigin, "*")]
        )
    }

    private func handleAgentSkillMarkdown(path: String) -> ServerResponse? {
        for skill in WebAgentReadiness.skills(baseURL: site.baseURL) where skill.path == path {
            let md = skill.markdown
            return response(
                Array(md.utf8),
                contentType: "text/markdown; charset=utf-8",
                extraHeaders: [
                    (.cacheControl, "public, max-age=3600"),
                    (.accessControlAllowOrigin, "*"),
                    (WebAgentReadiness.xMarkdownTokensField, "\(WebAgentReadiness.estimatedTokenCount(for: md))")
                ]
            )
        }
        return nil
    }

    private func handleSearchForAgents(query: [String: String]) async -> ServerResponse {
        let q = (query["q"] ?? query["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            let usage = """
                # Search for Agents

                Query Apple Developer Docs in one request:
                `GET \(WebAgentReadiness.normalizedBase(site.baseURL))/.well-known/search?q=<query>&limit=10`

                Optional filters: `framework`, `kind`, `language` (`swift`|`objc`), `limit` (1–25).
                """
            return searchForAgentsMarkdownResponse(usage, cacheControl: "public, max-age=300")
        }
        do {
            let limit = min(25, max(1, query["limit"].flatMap(Int.init) ?? 10))
            let req = CorpusSearchRequest(
                query: q,
                framework: query["framework"],
                kind: query["kind"],
                language: query["language"],
                limit: limit
            )
            let semantic = await reader.semanticResources()
            let results = try await reader.withConnection {
                try CorpusQueryService.search(req, semantic: semantic, on: $0)
            }
            let md = WebAgentReadiness.formatSearchForAgentsMarkdown(query: q, results: results, baseURL: site.baseURL)
            return searchForAgentsMarkdownResponse(md, cacheControl: "public, max-age=60")
        } catch {
            return response(
                Array("Search index temporarily unavailable.\n".utf8),
                contentType: "text/plain; charset=utf-8",
                status: .serviceUnavailable,
                extraHeaders: [(.retryAfter, "10"), (.cacheControl, "no-store")]
            )
        }
    }

    private func searchForAgentsMarkdownResponse(_ md: String, cacheControl: String) -> ServerResponse {
        response(
            Array(md.utf8),
            contentType: "text/markdown; charset=utf-8",
            extraHeaders: [
                (WebAgentReadiness.acceptQueryField, "text/plain, application/json"),
                (WebAgentReadiness.xMarkdownTokensField, "\(WebAgentReadiness.estimatedTokenCount(for: md))"),
                (.accessControlAllowOrigin, "*"),
                (.cacheControl, cacheControl)
            ]
        )
    }

    private func readinessResponse() async -> ServerResponse {
        do {
            let count = try await reader.withConnection { conn -> Int64 in
                guard let row = try conn.queryOne("SELECT COUNT(*) FROM roots") else { return 0 }
                return try row.integer(at: 0)
            }
            let body =
                #"{"ready":true,"service":"apple-docs-web","version":"\#(AppleDocsVersion.current)","roots":\#(count)}"#
            return .json(Array(body.utf8), status: .ok)
        } catch {
            return .json(Array(#"{"ready":false,"service":"apple-docs-web"}"#.utf8), status: .serviceUnavailable)
        }
    }

    private func openSearchResponse() -> ServerResponse {
        let base = WebAgentReadiness.normalizedBase(site.baseURL)
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <ShortName>Apple Docs</ShortName><LongName>Apple Developer Docs</LongName>
              <Description>Search Apple Developer Docs</Description><InputEncoding>UTF-8</InputEncoding>
              <Url type="text/html" template="\(base)/search?q={searchTerms}"/>
            </OpenSearchDescription>
            """
        return response(
            Array(xml.utf8),
            contentType: "application/opensearchdescription+xml; charset=utf-8",
            extraHeaders: [(.cacheControl, "public, max-age=3600")]
        )
    }

    private func rootLLMsTxtResponse() async -> ServerResponse {
        do {
            let roots = try await reader.withStore { try CorpusQueryService.listFrameworks(on: $0) }
            let md = WebAgentReadiness.renderRootLLMsTxt(frameworks: roots, baseURL: site.baseURL)
            return response(
                Array(md.utf8),
                contentType: "text/plain; charset=utf-8",
                extraHeaders: [
                    (.cacheControl, "public, max-age=3600"),
                    (WebAgentReadiness.xMarkdownTokensField, "\(WebAgentReadiness.estimatedTokenCount(for: md))")
                ]
            )
        } catch {
            let base = WebAgentReadiness.normalizedBase(site.baseURL)
            return response(
                Array("# Apple Developer Docs\n\n- Homepage: \(base)/\n- Sitemap: \(base)/sitemap.xml\n".utf8),
                contentType: "text/plain; charset=utf-8",
                extraHeaders: [(.cacheControl, "public, max-age=300")]
            )
        }
    }
}
