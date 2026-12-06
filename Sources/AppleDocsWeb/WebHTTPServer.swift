public import AppleDocsCommands

/// Runs ``WebHTTPResponder`` on ``PlatformHTTPServer`` with clean graceful shutdown.
public enum WebHTTPServer: Sendable {
    /// Starts the local web server with a pre-configured ``CorpusReaderHandle`` until cancelled.
    public static func serve(
        reader: CorpusReaderHandle,
        site: WebSiteConfiguration? = nil,
        host: String = "127.0.0.1",
        port: UInt16 = 3_134,
        options: PlatformHTTPServer.Options = PlatformHTTPServer.Options()
    ) async throws {
        let responder = WebHTTPResponder(
            reader: reader,
            site: site ?? WebSiteConfiguration(baseURL: "http://\(host.contains(":") ? "[\(host)]" : host):\(port)")
        )
        responder.reader.prewarmSemantic()
        var effectiveOptions = options
        if effectiveOptions.responseCacheBytes == 0 {
            effectiveOptions.responseCacheBytes = 64 * 1_024 * 1_024
        }
        if effectiveOptions.maxInflight == 0 {
            effectiveOptions.maxInflight = 256
            effectiveOptions.maxQueue = 512
        }
        try await PlatformHTTPServer.serve(
            responder: responder,
            host: host,
            port: port,
            options: effectiveOptions
        ) {
            await responder.close()
        }
    }

    /// Starts the local web server on `host:port` until cancelled.
    public static func serve(
        databasePath: String,
        resourcesDirectory: String? = nil,
        site: WebSiteConfiguration? = nil,
        host: String = "127.0.0.1",
        port: UInt16 = 3_134,
        options: PlatformHTTPServer.Options = PlatformHTTPServer.Options()
    ) async throws {
        let reader = CorpusReaderHandle(
            databasePath: databasePath,
            resourcesDirectory: resourcesDirectory,
            maxReaders: 8
        )
        try await serve(reader: reader, site: site, host: host, port: port, options: options)
    }
}
