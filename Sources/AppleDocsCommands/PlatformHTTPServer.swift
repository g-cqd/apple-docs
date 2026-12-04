public import AemiHTTP

/// Shared cross-platform `g-cqd/HTTP` server bootstrapper using `TransportBackbone.recommended`
/// (`posixKqueue` on Darwin, `posixEpoll` on Linux) behind one serving chain, outermost first:
/// request ID → per-peer rate limit (fail-closed bounded LRU) → RED metrics → optional `/metrics` →
/// security headers → `Date` → conditional requests (`ETag`/`304`) → content coding (br/gzip).
public enum PlatformHTTPServer: Sendable {
    /// Serving-chain settings.
    public struct Options: Sendable {
        public var rateLimitPerMinute: Int
        public var contentSecurityPolicy: String?
        /// Serve the Prometheus exposition at `/metrics`.
        public var exposeMetrics: Bool
        /// Responses smaller than this many bytes are sent uncompressed.
        public var compressionMinimumSize: Int
        /// Optional in-memory RFC 9111 response cache cap in bytes (0 disables caching).
        public var responseCacheBytes: Int

        public init(
            rateLimitPerMinute: Int = 300,
            contentSecurityPolicy: String? = "default-src 'self'; object-src 'none'; frame-ancestors 'none'",
            exposeMetrics: Bool = false,
            compressionMinimumSize: Int = 1_024,
            responseCacheBytes: Int = 0
        ) {
            self.rateLimitPerMinute = rateLimitPerMinute
            self.contentSecurityPolicy = contentSecurityPolicy
            self.exposeMetrics = exposeMetrics
            self.compressionMinimumSize = compressionMinimumSize
            self.responseCacheBytes = responseCacheBytes
        }
    }

    /// Route prefixes used as bounded metrics labels for both the web and MCP servers.
    // @dl:disable -- declarative route list
    public static let metricRoutes = [
        "/", "/doc", "/search", "/symbols", "/fonts", "/assets", "/sitemap.xml", "/sitemaps", "/api/search",
        "/api/doc", "/api/frameworks", "/api/symbols", "/api/fonts", "/mcp", "/healthz", "/readyz", "/metrics",
        "/.well-known"
    ]
    // @dl:enable

    /// `responder` wrapped in the standard serving chain (exposed for in-process tests).
    ///
    /// Uses statically-typed `LayeredResponder` composition so the optimizer specializes across
    /// the entire serving stack without per-layer existential boxing. Passing `rateLimitPerMinute <= 0`
    /// disables per-peer rate limiting (for local benchmarks or when an edge proxy enforces it).
    public static func servingChain<R: HTTPResponder>(
        for responder: R,
        options: Options,
        metrics: HTTPMetricsRegistry
    ) -> any HTTPResponder {
        let security = SecurityHeadersMiddleware(
            contentTypeOptions: true,
            frameOptions: "DENY",
            referrerPolicy: "no-referrer",
            contentSecurityPolicy: options.contentSecurityPolicy,
            crossOriginOpenerPolicy: "same-origin",
            crossOriginResourcePolicy: "same-origin"
        )
        let inner =
            responder
            .layered(with: CompressionMiddleware(minimumSize: options.compressionMinimumSize))
            .layered(with: ConditionalRequestMiddleware())
            .layered(with: DateHeaderMiddleware())
            .layered(with: security)
        if options.responseCacheBytes > 0 {
            let cached = inner.layered(with: CacheMiddleware(maxBytes: options.responseCacheBytes))
            return wrapMetricsAndEdge(cached, options: options, metrics: metrics)
        }
        return wrapMetricsAndEdge(inner, options: options, metrics: metrics)
    }

    private static func wrapMetricsAndEdge<R: HTTPResponder>(
        _ inner: R,
        options: Options,
        metrics: HTTPMetricsRegistry
    ) -> any HTTPResponder {
        if options.exposeMetrics {
            let metered =
                inner
                .layered(with: MetricsEndpointMiddleware(registry: metrics))
                .layered(with: MetricsMiddleware(metrics))
            return wrapEdge(metered, options: options)
        }
        return wrapEdge(inner.layered(with: MetricsMiddleware(metrics)), options: options)
    }

    private static func wrapEdge<R: HTTPResponder>(_ inner: R, options: Options) -> any HTTPResponder {
        if options.rateLimitPerMinute > 0 {
            let limiter = RateLimitMiddleware(
                limit: options.rateLimitPerMinute,
                per: .seconds(60),
                maxTrackedClients: 16_384
            )
            return
                inner
                .layered(with: limiter)
                .layered(with: RequestIDMiddleware())
        }
        return inner.layered(with: RequestIDMiddleware())
    }

    /// Binds `host:port`, serves `responder` through ``servingChain(for:options:metrics:)``, and guarantees
    /// `onShutdown` runs on exit.
    public static func serve<R: HTTPResponder>(
        responder: R,
        host: String,
        port: UInt16,
        options: Options = Options(),
        onShutdown: @Sendable () async -> Void
    ) async throws {
        let chain = servingChain(
            for: responder,
            options: options,
            metrics: HTTPMetricsRegistry(routes: metricRoutes)
        )
        let transport = try TransportFactory.make(
            TransportConfiguration(
                host: host,
                port: port,
                backbone: .recommended,
                performanceProfile: .maximumThroughput
            )
        )
        let server = HTTPServer(
            transport: transport,
            responder: chain,
            limits: .maximumThroughput
        )
        do {
            try await server.run()
            await onShutdown()
        } catch {
            await onShutdown()
            throw error
        }
    }

    /// Whether `host` is a loopback bind address (metrics default to exposed only there).
    public static func isLoopback(_ host: String) -> Bool {
        host == "127.0.0.1" || host == "::1" || host == "localhost" || host.hasPrefix("127.")
    }
}
