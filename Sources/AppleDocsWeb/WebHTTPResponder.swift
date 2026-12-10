public import AemiHTTP
public import AppleDocsCommands
import AppleDocsCore
import AppleDocsStorage

/// Cross-platform HTTP responder powering `apple-docs web serve` on `g-cqd/AemiHTTP`.
///
/// Serves:
/// - Agent-Ready Discovery & health (`isitagentready.com` Level 4): `/healthz`, `/readyz`, `/robots.txt`,
///   `/opensearch.xml`, `/llms.txt`, `/docs/<slug>/llms.txt`, `/.well-known/api-catalog`,
///   `/.well-known/mcp/server-card.json`, `/.well-known/agent-card.json`, `/.well-known/ai-catalog.json`,
///   `/.well-known/agent-skills/index.json`, `/.well-known/agent-skills/<name>/SKILL.md`,
///   `/.well-known/search` (Search for Agents), `/.well-known/security.txt`
/// - Content negotiation: `Accept: text/markdown` returns clean Markdown with YAML agent front-matter,
///   `x-markdown-tokens`, and `Vary: Accept` on `/`, `/docs/<key>/`, `/symbols`, `/fonts`
/// - Read-only JSON & asset API: `/api/search`, `/api/filters`, `/api/doc`, `/api/frameworks`,
///   `/api/symbols/*`, `/api/fonts/*`
/// - Escaped SSR HTML & Markdown pages: `/`, `/search`, `/docs/<key>/`, `/docs/<key>.md`,
///   `/docs/<key>/index.md`, `/doc/<key>` (compat), `/symbols`, `/fonts`, styled 404
/// - Strict security & RFC 8288 discovery headers (`Content-Signal`, `Link`, CSP, `Permissions-Policy`).
public struct WebHTTPResponder: HTTPResponder, Sendable {
    /// RFC 8288 `Link` discovery header aligned with `isitagentready.com` & RFC 9727.
    public static let discoveryLinks =
        #"</sitemap.xml>; rel="sitemap", </.well-known/api-catalog>; rel="api-catalog", </.well-known/ai-catalog.json>; rel="describedby", </docs/>; rel="service-doc", </opensearch.xml>; rel="search""#

    /// `Content-Signal` policy header aligned with `contentsignals.org` & Cloudflare.
    public static let contentSignalHeader = "search=yes, ai-input=yes, ai-train=yes"

    let reader: CorpusReaderHandle
    let site: WebSiteConfiguration
    let dataCache: WebDataCache

    public init(reader: CorpusReaderHandle, site: WebSiteConfiguration = WebSiteConfiguration()) {
        self.reader = reader
        self.site = site
        self.dataCache = WebDataCache()
    }

    public init(
        databasePath: String,
        resourcesDirectory: String? = nil,
        site: WebSiteConfiguration = WebSiteConfiguration(),
        maxReaders: Int = 4
    ) {
        let resolvedSite: WebSiteConfiguration
        if site.provenance.snapshotTag == nil || site.provenance.commitHash == nil {
            resolvedSite = WebSiteConfiguration(
                baseURL: site.baseURL,
                provenance: WebFooterProvenance.resolve(
                    databasePath: databasePath,
                    overrides: site.provenance
                )
            )
        } else {
            resolvedSite = site
        }
        self.init(
            reader: CorpusReaderHandle(
                databasePath: databasePath,
                resourcesDirectory: resourcesDirectory,
                maxReaders: maxReaders
            ),
            site: resolvedSite
        )
    }

    public func close() async {
        await reader.close()
    }

    public func respond(
        to request: HTTPRequest,
        body: RequestBody,
        context: RequestContext
    ) async -> ServerResponse {
        guard request.method == .get || request.method == .head else {
            return hardened(.status(.methodNotAllowed), cacheControl: "no-store")
        }
        let requested = WebRequestTarget(request.path)
        guard let sitePath = site.sitePath(forRequestPath: requested.path) else {
            return hardened(notFoundPage(requested.path), cacheControl: "no-store")
        }
        let target = WebRequestTarget(path: sitePath, query: requested.query)
        let prefersMarkdown = WebAgentReadiness.acceptsMarkdown(request.headerFields[.accept])
        let response: ServerResponse =
            if let discovery = await handleDiscovery(target: target) {
                discovery
            } else if target.path.hasPrefix("/api/") {
                await handleAPI(path: target.path, query: target.query)
            } else if let resource = await handleResource(path: target.path) {
                resource
            } else {
                await handlePage(target, prefersMarkdown: prefersMarkdown)
            }
        return hardened(response, cacheControl: Self.cachePolicy(path: target.path, status: response.head.status))
    }

    /// `Cache-Control` for a response the responder did not mark itself: long-lived assets, short-lived
    /// pages/API, nothing for errors and health probes.
    static func cachePolicy(path: String, status: HTTPStatus) -> String {
        guard status == .ok, path != "/healthz", path != "/readyz" else { return "no-store" }
        if path.hasPrefix("/assets/") || (path.hasPrefix("/symbols/") && path.hasSuffix(".svg")) {
            return "public, max-age=86400"
        }
        if path.hasPrefix("/docs/") {
            return "public, max-age=300, stale-while-revalidate=3600"
        }
        return path.hasPrefix("/api/") ? "public, max-age=60" : "public, max-age=300"
    }

    /// A response with `body` and `contentType`; extra headers (e.g. a stricter CSP) are kept by ``hardened(_:)``.
    func response(
        _ body: [UInt8],
        contentType: String,
        status: HTTPStatus = .ok,
        extraHeaders: [(HTTPFieldName, String)] = []
    ) -> ServerResponse {
        var headers = HTTPFields()
        _ = headers.setValue(contentType, for: .contentType)
        for (name, value) in extraHeaders { _ = headers.setValue(value, for: name) }
        return ServerResponse(HTTPResponse(status: status, headerFields: headers), body: body)
    }

    func htmlResponse(_ html: String, status: HTTPStatus = .ok, varyAccept: Bool = false) -> ServerResponse {
        let extra: [(HTTPFieldName, String)] = varyAccept ? [(.vary, "Accept")] : []
        return response(
            Array(site.rooted(html).utf8),
            contentType: "text/html; charset=utf-8",
            status: status,
            extraHeaders: extra
        )
    }

    func notFoundPage(_ path: String, status: HTTPStatus = .notFound) -> ServerResponse {
        htmlResponse(WebHTMLRenderer.renderNotFoundPage(path: path, provenance: site.provenance), status: status)
    }

    private func hardened(_ response: ServerResponse, cacheControl: String) -> ServerResponse {
        var headers = response.head.headerFields
        if headers[.cacheControl] == nil { _ = headers.setValue(cacheControl, for: .cacheControl) }
        _ = headers.setValue("nosniff", for: .xContentTypeOptions)
        _ = headers.setValue("no-referrer", for: .referrerPolicy)
        if headers[.permissionsPolicy] == nil {
            _ = headers.setValue(PlatformHTTPServer.defaultPermissionsPolicy, for: .permissionsPolicy)
        }
        if headers[.contentSignal] == nil {
            _ = headers.setValue(Self.contentSignalHeader, for: .contentSignal)
        }
        if headers[.link] == nil {
            _ = headers.setValue(Self.discoveryLinks, for: .link)
        }
        if headers[.contentSecurityPolicy] == nil {
            _ = headers.setValue(
                "default-src 'self'; script-src 'self'; style-src 'self'; style-src-attr 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; connect-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'",
                for: .contentSecurityPolicy
            )
        }
        return ServerResponse(HTTPResponse(status: response.head.status, headerFields: headers), body: response.body)
    }
}
