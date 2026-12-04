public import AemiHTTP
import AemiMCPHTTP
import AppleDocsCommands
import AppleDocsCore
import AppleDocsStorage

/// Hardened Streamable HTTP responder for the MCP endpoint (`POST /mcp`, `OPTIONS /mcp`) running on `g-cqd/AemiHTTP`.
///
/// Enforces:
/// - Default-deny `Origin` policy (allows loopback origins or explicit allowlist; rejects cross-site browser requests with `403` to prevent DNS rebinding / CSRF — Threat Model T-06).
/// - CORS preflight handling (`OPTIONS /mcp` → `204` + `Vary: Origin`, `403` on disallowed `Origin`) and `Allow: POST, OPTIONS` on `405`.
/// - Strict request body size cap (1 MiB default — Threat Model T-04).
/// - Strict JSON-RPC 2.0 single-object dispatch (batch arrays rejected with `-32600`).
/// - Dedicated `/healthz` and `/readyz` probes checking corpus reader health.
public struct MCPHTTPResponder: HTTPResponder, Sendable {
    /// Maximum accepted HTTP request body size (1 MiB).
    public static let defaultMaxBodyBytes = AemiMCPHTTP.MCPHTTPResponder.defaultMaxBodyBytes

    private let responder: AemiMCPHTTP.MCPHTTPResponder

    public init(
        dispatcher: MCPServerDispatcher,
        allowedOrigins: Set<String> = [],
        maxBodyBytes: Int = defaultMaxBodyBytes
    ) {
        let reader = dispatcher.reader
        let health: AemiMCPHTTP.MCPHTTPResponder.ProbeHandler = {
            // @dl:disable -- MCP readiness probe JSON handler
            let body = #"{"status":"ok","service":"apple-docs-mcp","version":"\#(AppleDocsVersion.current)"}"#
            return .json(Array(body.utf8), status: .ok)
        }
        let readiness: AemiMCPHTTP.MCPHTTPResponder.ProbeHandler = {
            do {
                let count = try await reader.withConnection { conn -> Int64 in
                    guard let row = try conn.queryOne("SELECT COUNT(*) FROM roots") else { return 0 }
                    return try row.integer(at: 0)
                }
                let body =
                    #"{"ready":true,"service":"apple-docs-mcp","version":"\#(AppleDocsVersion.current)","roots":\#(count)}"#
                return .json(Array(body.utf8), status: .ok)
            } catch {
                let body = #"{"ready":false,"service":"apple-docs-mcp","error":"corpus unavailable"}"#
                return .json(Array(body.utf8), status: .serviceUnavailable)
            }
        }
        responder = AemiMCPHTTP.MCPHTTPResponder(
            // @dl:enable
            server: dispatcher.protocolHandler,
            readinessPath: "/readyz",
            allowedOrigins: allowedOrigins,
            maxBodyBytes: maxBodyBytes,
            healthHandler: health,
            readinessHandler: readiness
        )
    }

    public func respond(to request: HTTPRequest, body: RequestBody, context: RequestContext) async -> ServerResponse {
        await responder.respond(to: request, body: body, context: context)
    }

    /// Validates an inbound HTTP `Origin` header against loopback defaults plus explicit `allowlist`.
    public static func isAllowedOrigin(_ origin: String, allowlist: Set<String>) -> Bool {
        AemiMCPHTTP.MCPHTTPResponder.isAllowedOrigin(origin, allowlist: allowlist)
    }
}
