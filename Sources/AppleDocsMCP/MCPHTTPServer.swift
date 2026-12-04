public import AppleDocsCommands

/// Runs ``MCPHTTPResponder`` on ``PlatformHTTPServer`` with clean graceful shutdown.
public enum MCPHTTPServer: Sendable {
    /// Starts the HTTP listener on `host:port` until cancelled.
    public static func serve(
        dispatcher: MCPServerDispatcher,
        host: String = "127.0.0.1",
        port: UInt16 = 3_133,
        allowedOrigins: Set<String> = [],
        options: PlatformHTTPServer.Options = PlatformHTTPServer.Options()
    ) async throws {
        dispatcher.prewarm()
        var mcpOptions = options
        // JSON-RPC over HTTP serves no HTML, so CSP is omitted (Bun parity).
        mcpOptions.contentSecurityPolicy = nil
        if mcpOptions.maxInflight == 0 {
            mcpOptions.maxInflight = 16
            mcpOptions.maxQueue = 64
        }
        let responder = MCPHTTPResponder(dispatcher: dispatcher, allowedOrigins: allowedOrigins)
        try await PlatformHTTPServer.serve(responder: responder, host: host, port: port, options: mcpOptions) {
            await dispatcher.close()
        }
    }
}
