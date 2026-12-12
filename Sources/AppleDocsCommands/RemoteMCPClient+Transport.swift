import AemiJSONCore
import Foundation
import HTTPClient
import HTTPCore
import OrderedCollections

extension RemoteMCPClient {
    func invokeRESTFallback(
        tool: String,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(RemoteClientError) -> JSONValue? {
        switch tool {
            case "search_docs":
                let items = queryItems(
                    arguments,
                    mapping: [
                        ("query", "q"), ("framework", "framework"), ("source", "source"),
                        ("kind", "kind"), ("language", "language"), ("limit", "limit")
                    ]
                )
                return try await getJSON(path: "/api/search", queryItems: items)
            case "read_doc":
                let items = queryItems(
                    arguments,
                    mapping: [("path", "path"), ("symbol", "symbol"), ("framework", "framework")]
                )
                return try await getJSON(path: "/api/doc", queryItems: items)
            case "list_frameworks":
                let items = queryItems(arguments, mapping: [("kind", "kind")])
                let raw = try await getJSON(path: "/api/frameworks", queryItems: items)
                if case .array(let arr) = raw {
                    return .object(["roots": .array(arr), "total": .int(Int64(arr.count))])
                }
                return raw
            case "search_sf_symbols":
                let items = queryItems(arguments, mapping: [("query", "q"), ("scope", "scope"), ("limit", "limit")])
                return try await getJSON(path: "/api/symbols/search", queryItems: items)
            case "list_apple_fonts":
                return try await getJSON(path: "/api/fonts", queryItems: [])
            default:
                return nil
        }
    }

    func postJSON(url: String, payload: JSONValue) async throws(RemoteClientError) -> JSONValue {
        guard let (req, bodyBytes) = Self.makeRequest(method: .post, urlString: url, body: payload) else {
            throw .invalidBaseURL(url)
        }
        return try await executeJSON(request: req, body: bodyBytes, urlLabel: url)
    }

    func getJSON(path: String, queryItems: [URLQueryItem]) async throws(RemoteClientError) -> JSONValue {
        guard var components = URLComponents(string: baseURL + path) else {
            throw .invalidBaseURL(baseURL + path)
        }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let fullURL = components.string,
            let (req, _) = Self.makeRequest(method: .get, urlString: fullURL, body: nil)
        else { throw .invalidBaseURL(baseURL + path) }
        return try await executeJSON(request: req, body: nil, urlLabel: fullURL)
    }

    private func executeJSON(
        request: HTTPRequest,
        body: [UInt8]?,
        urlLabel: String
    ) async throws(RemoteClientError) -> JSONValue {
        let response: HTTPClientResponse
        do {
            if let body {
                response = try await client.execute(request, body: body)
            } else {
                response = try await client.execute(request)
            }
        } catch {
            throw .transportFailed("\(error)")
        }
        guard (200 ..< 300).contains(response.status.code) else {
            // Decode UTF-8 before slicing so multi-byte characters are never split mid-sequence.
            let preview = String(String(decoding: response.body, as: UTF8.self).prefix(200))
            throw .httpStatus(Int(response.status.code), preview)
        }
        do {
            return JSONValue(try AemiJSON.parse(response.body).root)
        } catch {
            throw .protocolError("invalid JSON response from \(urlLabel): \(error)")
        }
    }

    private func queryItems(
        _ arguments: OrderedDictionary<String, JSONValue>,
        mapping: [(String, String)]
    ) -> [URLQueryItem] {
        mapping.compactMap { argKey, queryKey in
            guard let val = arguments[argKey] else { return nil }
            if let s = val.stringValue { return URLQueryItem(name: queryKey, value: s) }
            if let n = val.intValue { return URLQueryItem(name: queryKey, value: String(n)) }
            return nil
        }
    }

    private static func makeRequest(
        method: HTTPMethod,
        urlString: String,
        body: JSONValue?
    ) -> (HTTPRequest, [UInt8])? {
        guard let parsed = URL(string: urlString), let scheme = parsed.scheme?.lowercased(), let host = parsed.host
        else {
            return nil
        }
        guard scheme == "https" || scheme == "http" else { return nil }
        let authority = parsed.port.map { "\(host):\($0)" } ?? host
        var target = parsed.path.isEmpty ? "/" : parsed.path
        if let query = parsed.query, !query.isEmpty { target += "?\(query)" }
        var fields = HTTPFields()
        _ = fields.append("application/json", for: .accept)
        var bodyBytes: [UInt8] = []
        if let body {
            _ = fields.append("application/json", for: .contentType)
            bodyBytes = (try? body.encodedBytes()) ?? []
        }
        return (
            HTTPRequest(method: method, scheme: scheme, authority: authority, path: target, headerFields: fields),
            bodyBytes
        )
    }

    static func firstTextContent(in result: JSONValue) -> String? {
        guard case .array(let items) = result["content"] else { return nil }
        for item in items where item["type"]?.stringValue == "text" {
            if let text = item["text"]?.stringValue { return text }
        }
        return nil
    }
}
