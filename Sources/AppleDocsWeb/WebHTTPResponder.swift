public import AemiHTTP
public import AppleDocsCommands
import AppleDocsCore
import AppleDocsStorage

/// Cross-platform HTTP responder powering `apple-docs web serve` on `g-cqd/AemiHTTP`.
///
/// Serves:
/// - Discovery & health: `/healthz`, `/readyz`, `/robots.txt`, `/opensearch.xml`, `/llms.txt`,
///   `/.well-known/api-catalog`, `/.well-known/mcp/server-card.json`, `/.well-known/security.txt`
/// - Read-only JSON & asset API: `/api/search`, `/api/filters`, `/api/doc`, `/api/frameworks`,
///   `/api/symbols`, `/api/symbols/search`, `/api/symbols/index.json`,
///   `/api/symbols/<scope>/<name>.{json,svg,png}`, `/api/fonts`, `/api/fonts/faces.css`,
///   `/api/fonts/text.svg`, `/api/fonts/file/<id>`, `/api/fonts/family/<id>.zip`, `/api/fonts/subset`
/// - Search & framework tree data: `/data/search/search-manifest.json`, `/data/search/title-index[.<hash>].json`,
///   `/data/search/aliases[.<hash>].json`, `/data/frameworks/<slug>/tree.<hash>.json`
/// - Escaped SSR HTML & Markdown pages: `/`, `/search`, `/docs/<key>/`, `/docs/<key>.md`,
///   `/doc/<key>` (compat), `/symbols`, `/fonts`, styled 404
/// - Resources: `/assets/*`, `/symbols/<scope>/<name>.svg`, `/sitemap.xml`, `/sitemaps/<slug>.xml`
/// - Strict security & discovery response headers (`X-Content-Type-Options`, `Referrer-Policy`,
///   `Permissions-Policy`, `Content-Signal`, RFC 8288 `Link`, CSP).
public struct WebHTTPResponder: HTTPResponder, Sendable {
    /// RFC 8288 `Link` discovery header aligned with Bun & Caddy.
    public static let discoveryLinks =
        #"</sitemap.xml>; rel="sitemap", </.well-known/api-catalog>; rel="api-catalog", </docs/>; rel="service-doc", </opensearch.xml>; rel="search""#

    /// `Content-Signal` policy header aligned with Bun & Caddy.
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
        self.init(
            reader: CorpusReaderHandle(
                databasePath: databasePath,
                resourcesDirectory: resourcesDirectory,
                maxReaders: maxReaders
            ),
            site: site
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
        let response: ServerResponse =
            if let discovery = await handleDiscovery(path: target.path) {
                discovery
            } else if target.path.hasPrefix("/api/") {
                await handleAPI(path: target.path, query: target.query)
            } else if let resource = await handleResource(path: target.path) {
                resource
            } else {
                await handlePage(target)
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

    private func handleDiscovery(path: String) async -> ServerResponse? {
        switch path {
            case "/healthz":
                return .json(
                    Array(#"{"status":"ok","service":"apple-docs-web","version":"\#(AppleDocsVersion.current)"}"#.utf8),
                    status: .ok
                )
            case "/readyz":
                return await readinessResponse()
            case "/robots.txt":
                return .text("User-agent: *\nAllow: /\nSitemap: \(site.baseURL)/sitemap.xml\n", status: .ok)
            case "/opensearch.xml":
                return openSearchResponse()
            case "/llms.txt":
                return llmsTxtResponse()
            case "/.well-known/security.txt":
                return .text("Contact: https://github.com/g-cqd/apple-docs/security/advisories\n", status: .ok)
            case "/.well-known/api-catalog":
                let catalog =
                    #"{"linkset":[{"anchor":"/api","service-desc":[{"href":"/api/frameworks","type":"application/json"}]}]}"#
                return response(
                    Array(catalog.utf8),
                    contentType: "application/linkset+json",
                    extraHeaders: [(.cacheControl, "public, max-age=3600")]
                )
            case "/.well-known/mcp/server-card.json":
                let card =
                    #"{"name":"apple-docs","version":"\#(AppleDocsVersion.current)","transport":"streamable-http","endpoint":"/mcp"}"#
                return .json(Array(card.utf8), status: .ok)
            default:
                return nil
        }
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
        let base = site.baseURL.hasSuffix("/") ? String(site.baseURL.dropLast()) : site.baseURL
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <ShortName>Apple Docs</ShortName>
              <LongName>Apple Developer Docs</LongName>
              <Description>Search Apple Developer Docs</Description>
              <InputEncoding>UTF-8</InputEncoding>
              <Url type="text/html" template="\(base)/search?q={searchTerms}"/>
            </OpenSearchDescription>
            """
        return response(
            Array(xml.utf8),
            contentType: "application/opensearchdescription+xml; charset=utf-8",
            extraHeaders: [(.cacheControl, "public, max-age=3600")]
        )
    }

    private func llmsTxtResponse() -> ServerResponse {
        let base = site.baseURL.hasSuffix("/") ? String(site.baseURL.dropLast()) : site.baseURL
        let llms = """
            # Apple Developer Docs (mirror)

            > A locally-indexed, search- and AI-friendly mirror of Apple's developer
            > documentation, Human Interface Guidelines, WWDC transcripts, Swift Evolution
            > proposals, and more.

            ## Entry points

            - Homepage: \(base)/
            - Search: \(base)/search?q=<query>
            - Markdown docs: \(base)/docs/<key>.md
            - Sitemap: \(base)/sitemap.xml
            - API catalog: \(base)/.well-known/api-catalog
            - MCP server card: \(base)/.well-known/mcp/server-card.json
            """
        return response(
            Array(llms.utf8),
            contentType: "text/plain; charset=utf-8",
            extraHeaders: [(.cacheControl, "public, max-age=3600")]
        )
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

    func htmlResponse(_ html: String, status: HTTPStatus = .ok) -> ServerResponse {
        response(Array(site.rooted(html).utf8), contentType: "text/html; charset=utf-8", status: status)
    }

    func notFoundPage(_ path: String) -> ServerResponse {
        htmlResponse(WebHTMLRenderer.renderNotFoundPage(path: path), status: .notFound)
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
