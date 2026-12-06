public import AemiHTTP

/// Shared cross-platform `g-cqd/AemiHTTP` server bootstrapper using `TransportBackbone.recommended`
/// (`posixKqueue` on Darwin, `posixEpoll` on Linux) behind one serving chain, outermost first:
/// request ID → per-client rate limit (peer or trusted edge header) → optional bulkhead load shedding →
/// RED metrics → optional `/metrics` → optional RFC 9111 cache → security/discovery headers → `Date` →
/// conditional requests (`ETag`/`304`) → content coding (br/zstd/gzip).
public enum PlatformHTTPServer: Sendable {
    /// Default `Permissions-Policy` header aligned across MCP and Web servers (Bun parity).
    public static let defaultPermissionsPolicy =
        "camera=(), geolocation=(), microphone=(), payment=(), usb=()"

    /// Serving-chain settings.
    public struct Options: Sendable {
        public var rateLimitPerMinute: Int
        /// Trust `CF-Connecting-IP` from loopback reverse proxies for per-client rate limiting.
        public var trustCloudflareIP: Bool
        public var contentSecurityPolicy: String?
        public var permissionsPolicy: String?
        /// Additional pre-validated static response headers (e.g. `Content-Signal`, `Link`).
        public var extraHeaders: [HTTPField]
        /// Serve the Prometheus exposition at `/metrics`.
        public var exposeMetrics: Bool
        /// Responses smaller than this many bytes are sent uncompressed.
        public var compressionMinimumSize: Int
        /// Optional in-memory RFC 9111 response cache cap in bytes (0 disables caching).
        public var responseCacheBytes: Int
        /// Optional in-flight bulkhead concurrency cap (0 disables load shedding).
        public var maxInflight: Int
        /// Bounded waiting queue depth for the bulkhead when `maxInflight > 0`.
        public var maxQueue: Int
        /// Enable TCP Vegas AIMD adaptive concurrency control inside `LoadSheddingMiddleware`.
        public var adaptiveConcurrency: Bool
        /// Handler execution placement policy (`.adaptive(threshold:)` keeps fast hits inline and offloads slow SQLite queries).
        public var handlerExecution: HandlerExecutionPolicy
        /// Optional TLS identity (enables HTTPS over HTTP/1.1 + HTTP/2 ALPN, and HTTP/3 over QUIC when `enableHTTP3` is true).
        public var tls: TransportTLS?
        /// Serve HTTP/3 (RFC 9114) over QUIC alongside TLS HTTP/1.1 + HTTP/2 when `tls != nil`.
        public var enableHTTP3: Bool

        // @dl:accept -- public server configuration initializer (field-list parameter shape)
        public init(
            // @dl:disable -- server configuration initializer field list
            rateLimitPerMinute: Int = 300,
            trustCloudflareIP: Bool = false,
            contentSecurityPolicy: String? = "default-src 'self'; object-src 'none'; frame-ancestors 'none'",
            permissionsPolicy: String? = PlatformHTTPServer.defaultPermissionsPolicy,
            extraHeaders: [HTTPField] = [],
            exposeMetrics: Bool = false,
            compressionMinimumSize: Int = 1_024,
            responseCacheBytes: Int = 0,
            maxInflight: Int = 0,
            maxQueue: Int = 0,
            adaptiveConcurrency: Bool = true,
            handlerExecution: HandlerExecutionPolicy = .adaptive(threshold: .milliseconds(1)),
            tls: TransportTLS? = nil,
            enableHTTP3: Bool = true
        ) {
            self.rateLimitPerMinute = rateLimitPerMinute
            self.trustCloudflareIP = trustCloudflareIP
            self.contentSecurityPolicy = contentSecurityPolicy
            self.permissionsPolicy = permissionsPolicy
            self.extraHeaders = extraHeaders
            self.exposeMetrics = exposeMetrics
            self.compressionMinimumSize = compressionMinimumSize
            self.responseCacheBytes = responseCacheBytes
            self.maxInflight = maxInflight
            self.maxQueue = maxQueue
            self.adaptiveConcurrency = adaptiveConcurrency
            self.handlerExecution = handlerExecution
            self.tls = tls
            self.enableHTTP3 = enableHTTP3
        }
        // @dl:enable
    }

    /// Route prefixes used as bounded metrics labels for both the web and MCP servers.
    // @dl:disable -- declarative route list
    public static let metricRoutes = [
        "/", "/doc", "/docs", "/search", "/symbols", "/fonts", "/assets", "/worker", "/data",
        "/sitemap.xml", "/sitemaps", "/opensearch.xml", "/llms.txt", "/robots.txt",
        "/api/search", "/api/filters", "/api/doc", "/api/frameworks", "/api/symbols", "/api/fonts",
        "/mcp", "/healthz", "/readyz", "/metrics", "/.well-known"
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
            crossOriginResourcePolicy: "same-origin",
            permissionsPolicy: options.permissionsPolicy,
            extraHeaders: options.extraHeaders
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
            return wrapBulkheadAndEdge(metered, options: options)
        }
        return wrapBulkheadAndEdge(inner.layered(with: MetricsMiddleware(metrics)), options: options)
    }

    private static func wrapBulkheadAndEdge<R: HTTPResponder>(
        _ inner: R,
        options: Options
    ) -> any HTTPResponder {
        if options.maxInflight > 0 {
            let vegas: VegasConcurrencyController? =
                options.adaptiveConcurrency
                ? VegasConcurrencyController(
                    initialLimit: min(64, options.maxInflight),
                    minLimit: min(8, options.maxInflight),
                    maxLimit: options.maxInflight
                )
                : nil
            let bulkhead = LoadSheddingMiddleware(
                maxInflight: options.maxInflight,
                maxQueue: options.maxQueue,
                targetSojourn: .seconds(5),
                interval: .seconds(10),
                retryAfterSeconds: 1,
                adaptiveConcurrency: vegas
            )
            return wrapEdge(inner.layered(with: bulkhead), options: options)
        }
        return wrapEdge(inner, options: options)
    }

    private static func wrapEdge<R: HTTPResponder>(_ inner: R, options: Options) -> any HTTPResponder {
        if options.rateLimitPerMinute > 0 {
            let identity: RateLimitIdentity =
                if options.trustCloudflareIP {
                    .trustedHeader(.cfConnectingIP, trusting: .loopback)
                } else {
                    .peerAddress()
                }
            let limiter = RateLimitMiddleware(
                limit: options.rateLimitPerMinute,
                per: .seconds(60),
                identity: identity,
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
        #if canImport(Network)
            let backbone: TransportBackbone = options.tls != nil ? .networkFramework : .recommended
        #else
            let backbone: TransportBackbone = .recommended
        #endif
        let transportConfig = TransportConfiguration(
            host: host,
            port: port,
            backbone: backbone,
            tls: options.tls,
            performanceProfile: .maximumThroughput
        )
        let transport = try TransportFactory.make(transportConfig)
        #if canImport(Network)
            let quicTransport: (any QUICServerTransport)? =
                (options.tls != nil && options.enableHTTP3)
                ? QUICTransportFactory.make(transportConfig, limits: .maximumThroughput)
                : nil
        #else
            let quicTransport: (any QUICServerTransport)? = nil
        #endif
        let server = HTTPServer(
            transport: transport,
            responder: chain,
            quicTransport: quicTransport,
            limits: .maximumThroughput,
            handlerExecution: options.handlerExecution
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
