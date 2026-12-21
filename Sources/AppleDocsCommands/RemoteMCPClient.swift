public import AemiJSONCore
import AemiKernel
import AppleDocsCore
import Foundation
import HTTPClient
import HTTPCore
public import OrderedCollections
import Synchronization

/// Stateless Streamable HTTP MCP client (`POST /mcp`) with automatic `/api/*` REST fallback and
/// bounded monotonic-TTL in-memory response caching, powered by `g-cqd/AemiHTTP`.
public final class RemoteMCPClient: Sendable {
    public let baseURL: String
    public let mcpEndpointURL: String
    let client: HTTPClient
    private let cache: Lock<[String: CacheEntry]>
    private let cacheTTL: Duration
    private let maxCacheEntries: Int
    private let requestCounter: Atomic<Int64>

    private struct CacheEntry: Sendable {
        let value: JSONValue
        let expiresAt: ContinuousClock.Instant
    }

    public init(
        baseURL: String,
        timeoutSeconds: Double = 3.0,
        cacheTTLSeconds: Double = 60.0,
        maxCacheEntries: Int = 256
    ) throws(RemoteClientError) {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") else {
            throw .invalidBaseURL(baseURL)
        }
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        if normalized.hasSuffix("/mcp") {
            self.mcpEndpointURL = normalized
            self.baseURL = String(normalized.dropLast(4))
        } else {
            self.baseURL = normalized
            self.mcpEndpointURL = normalized + "/mcp"
        }

        var config = HTTPClientConfiguration()
        config.userAgent = "apple-docs-cli/\(AppleDocsVersion.current)"
        config.preferredProtocols = [.http2, .http1_1]
        config.requestTimeout = .milliseconds(Int64(max(250, timeoutSeconds * 1_000)))
        config.maxRedirects = 3
        self.client = HTTPClient(configuration: config)
        self.cache = Lock([:])
        self.cacheTTL = .milliseconds(Int64(max(0, cacheTTLSeconds * 1_000)))
        self.maxCacheEntries = max(16, maxCacheEntries)
        self.requestCounter = Atomic(0)
    }

    /// Invokes any MCP tool on the remote instance via `POST /mcp`, falling back to `/api/*` if needed.
    public func callTool(
        name: String,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(RemoteClientError) -> JSONValue {
        let cacheKey = Self.makeCacheKey(tool: name, arguments: arguments)
        if let cached = lookupCache(key: cacheKey) { return cached }

        do {
            let value = try await invokeMCPTool(name: name, arguments: arguments)
            storeCache(key: cacheKey, value: value)
            return value
        } catch let error {
            if case .httpStatus(let code, _) = error, code == 404 || code == 405,
                let fallback = try await invokeRESTFallback(tool: name, arguments: arguments)
            {
                storeCache(key: cacheKey, value: fallback)
                return fallback
            }
            throw error
        }
    }

    /// Reads an MCP resource URI (`apple-docs://...`) via `resources/read`.
    public func readResource(uri: String) async throws(RemoteClientError) -> JSONValue {
        let id = nextRequestID()
        let rpc: OrderedDictionary<String, JSONValue> = [
            "jsonrpc": .string("2.0"),
            "id": .int(id),
            "method": .string("resources/read"),
            "params": .object(["uri": .string(uri)])
        ]
        let response = try await postJSON(url: mcpEndpointURL, payload: .object(rpc))
        if let err = response["error"], err != .null {
            throw .protocolError(err["message"]?.stringValue ?? "remote resources/read error")
        }
        guard let result = response["result"] else {
            throw .protocolError("missing result in remote resources/read response")
        }
        return result
    }

    func nextRequestID() -> Int64 {
        requestCounter.add(1, ordering: .relaxed).newValue
    }

    private func invokeMCPTool(
        name: String,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(RemoteClientError) -> JSONValue {
        let rpc: OrderedDictionary<String, JSONValue> = [
            "jsonrpc": .string("2.0"),
            "id": .int(nextRequestID()),
            "method": .string("tools/call"),
            "params": .object(["name": .string(name), "arguments": .object(arguments)])
        ]
        let response = try await postJSON(url: mcpEndpointURL, payload: .object(rpc))
        if let err = response["error"], err != .null {
            throw .protocolError(err["message"]?.stringValue ?? "remote MCP error")
        }
        guard let result = response["result"] else {
            throw .protocolError("missing result in remote MCP response")
        }
        if case .bool(true) = result["isError"] {
            throw .protocolError(Self.firstTextContent(in: result) ?? "remote tool returned error")
        }
        if let structured = result["structuredContent"], structured != .null { return structured }
        if let text = Self.firstTextContent(in: result),
            let parsed = try? AemiJSON.parse(Array(text.utf8)).root
        {
            return JSONValue(parsed)
        }
        return result
    }

    private static func makeCacheKey(tool: String, arguments: OrderedDictionary<String, JSONValue>) -> String {
        let encoded =
            (try? JSONValue.object(arguments).encodedBytes()).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "\(tool)|\(encoded)"
    }

    private func lookupCache(key: String) -> JSONValue? {
        let now = ContinuousClock.now
        return cache.withLock { store in
            guard let entry = store[key] else { return nil }
            if entry.expiresAt <= now {
                store.removeValue(forKey: key)
                return nil
            }
            return entry.value
        }
    }

    private func storeCache(key: String, value: JSONValue) {
        let expires = ContinuousClock.now + cacheTTL
        cache.withLock { store in
            if store.count >= maxCacheEntries { store.removeAll(keepingCapacity: true) }
            store[key] = CacheEntry(value: value, expiresAt: expires)
        }
    }
}
