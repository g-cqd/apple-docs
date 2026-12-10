import AppleDocsCommands
import ArgumentParser

/// Shared bind host, port, database path, and serving-chain flags for `mcp serve` and `web serve`.
struct ServeCLIOptions: ParsableArguments {
    @Option(name: .long, help: "Bind host address.") var host = "127.0.0.1"
    @Option(name: .long, help: "TCP listen port.") var port: UInt16?
    @Option(name: .long, help: "Override corpus database path.") var db: String?
    @Option(
        name: .long,
        help: "Requests per minute allowed per client address (0 disables per-peer rate limiting)."
    ) var rateLimit = 300
    @Option(
        name: .long,
        help: "In-memory HTTP response cache size in MiB (default: 64 for web, 0 for MCP; e.g. 4096 on 64 GiB hosts)."
    ) var cacheMB: Int?
    @Option(
        name: .long,
        help: "Maximum concurrent read-only SQLite connections (default: 8)."
    ) var readers: Int?
    @Flag(
        name: .long,
        help:
            "Use high-RAM SQLite settings (512 MiB cache/reader, 16 GiB mmap) and prewarm corpus pages into RAM at startup."
    ) var highMemory = false
    @Flag(
        name: .long,
        help: "Trust CF-Connecting-IP from loopback reverse proxies for per-client rate limiting."
    ) var trustCloudflareIP = false
    @Flag(
        name: .long,
        inversion: .prefixedNo,
        help: "Expose Prometheus metrics at /metrics (default: only on loopback binds)."
    )
    var metrics: Bool?
    @Option(
        name: .long,
        help: "Maximum concurrent in-flight requests before adaptive CoDel/Vegas load shedding (0 uses server default)."
    )
    var maxInflight = 0
    @Option(
        name: .long,
        help: "Bounded waiting queue depth for load shedding when --max-inflight is set."
    )
    var maxQueue = 0
    @Option(
        name: .long,
        help: "Path to a PEM certificate chain file to enable native TLS 1.3 (HTTP/2 + HTTP/3)."
    )
    var tlsCert: String?
    @Option(
        name: .long,
        help: "Path to an unencrypted PEM private key file paired with --tls-cert."
    )
    var tlsKey: String?
    @Flag(
        name: .long,
        inversion: .prefixedNo,
        help: "Serve HTTP/3 over QUIC alongside TLS HTTP/1.1 + HTTP/2 (default: enabled when TLS is configured)."
    )
    var http3 = true
    @Flag(
        name: .long,
        help: "Require post-quantum hybrid key exchange (X25519MLKEM768) for TLS 1.3 / QUIC handshakes."
    )
    var postQuantumOnly = false

    var resolvedDatabasePath: String {
        db ?? CorpusPaths.defaultDatabasePath()
    }

    var resolvedReaders: Int {
        max(1, min(readers ?? (highMemory ? 12 : 8), 64))
    }

    func makeServerOptions() throws -> PlatformHTTPServer.Options {
        var options = PlatformHTTPServer.Options(
            rateLimitPerMinute: max(0, rateLimit),
            trustCloudflareIP: trustCloudflareIP,
            exposeMetrics: metrics ?? PlatformHTTPServer.isLoopback(host),
            responseCacheBytes: max(0, (cacheMB ?? 0) * 1_048_576),
            maxInflight: max(0, maxInflight),
            maxQueue: max(0, maxQueue),
            enableHTTP3: http3
        )
        if let cert = tlsCert, let key = tlsKey {
            options.tls = try PlatformHTTPServer.loadPEMTLS(
                certificatePath: cert,
                privateKeyPath: key,
                postQuantumOnly: postQuantumOnly
            )
        } else if tlsCert != nil || tlsKey != nil {
            throw ValidationError("Both --tls-cert and --tls-key must be supplied together.")
        }
        return options
    }
}
