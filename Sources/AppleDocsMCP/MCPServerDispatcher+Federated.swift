import AemiJSONCore
import AemiJSONRPC
import AemiMCP
import AppleDocsCommands
import Foundation
import OrderedCollections

/// Federated dispatch path for ``MCPServerDispatcher``: mirrors a remote `apple-docs` instance
/// (with automatic local whole-DB fallback when offline) and merges local/project extensions in parallel.
extension MCPServerDispatcher {
    func invokeFederatedTool(
        federated: FederatedCorpusService,
        name: String,
        arguments: JSON
    ) async throws -> JSONValue {
        let scope = FederatedScope.parse(arguments["scope"].string)
        let args = Self.orderedArguments(arguments)

        switch name {
            case "search_docs":
                return try await invokeFederatedSearch(
                    federated: federated,
                    args: args,
                    arguments: arguments,
                    scope: scope
                )
            case "read_doc":
                let maxChars = try Self.paginationArguments(arguments)
                let raw = try await federated.readDoc(arguments: args, scope: scope)
                return try maxChars.map {
                    try MCPPagination.paginateDocument(raw, maxChars: $0, page: arguments["page"].int ?? 1)
                } ?? raw
            case "list_frameworks":
                let raw = try await federated.listFrameworks(kind: arguments["kind"].string, scope: scope)
                return try paginated(raw, field: "roots", arguments: arguments)
            case "browse":
                let raw = try await federated.browse(arguments: args, scope: scope)
                return try paginated(raw, field: "pages", arguments: arguments)
            case "list_taxonomy":
                return try await federated.listTaxonomy(
                    field: arguments["field"].string,
                    all: arguments["all"].bool == true,
                    scope: scope
                )
            case "search_sf_symbols", "list_apple_fonts":
                return try await federated.callOfficialAssetTool(name: name, arguments: args)
            case "render_sf_symbol", "render_font_text":
                return try await invokeFederatedRender(
                    federated: federated,
                    name: name,
                    args: args,
                    arguments: arguments
                )
            default:
                throw JSONRPCError(code: JSONRPCError.methodNotFound, message: "Unknown tool: \(name)")
        }
    }

    private func invokeFederatedSearch(
        federated: FederatedCorpusService,
        args: OrderedDictionary<String, JSONValue>,
        arguments: JSON,
        scope: FederatedScope
    ) async throws -> JSONValue {
        let maxChars = try Self.paginationArguments(arguments)
        let raw = try await federated.searchDocs(arguments: args, scope: scope)
        if arguments["read"].bool == true, let topPath = Self.topResultPath(in: raw) {
            var readArgs: OrderedDictionary<String, JSONValue> = ["path": .string(topPath)]
            if let matchVal = args["match"] { readArgs["match"] = matchVal }
            if let maxChars { readArgs["maxChars"] = .int(Int64(maxChars)) }
            if let page = arguments["page"].int { readArgs["page"] = .int(Int64(page)) }
            return try await federated.readDoc(arguments: readArgs, scope: scope)
        }
        if let maxChars {
            return try MCPPagination.paginateArrayField(
                raw,
                field: "results",
                maxChars: maxChars,
                page: arguments["page"].int ?? 1
            )
        }
        return raw
    }

    private func invokeFederatedRender(
        federated: FederatedCorpusService,
        name: String,
        args: OrderedDictionary<String, JSONValue>,
        arguments: JSON
    ) async throws -> JSONValue {
        if federated.remoteClient != nil {
            do {
                return try await federated.callOfficialAssetTool(name: name, arguments: args)
            } catch {
                guard federated.localOfficialReader != nil else { throw error }
            }
        }
        if name == "render_sf_symbol" {
            return try Self.parsed(try await invokeRenderSFSymbol(arguments))
        }
        return try await invokeRenderFontText(arguments)
    }

    func federatedResources(federated: FederatedCorpusService) async throws(JSONRPCError) -> [MCPResource] {
        do {
            let payload = try await federated.listFrameworks(kind: nil, scope: .all)
            guard case .object(let dict) = payload, case .array(let roots)? = dict["roots"] else { return [] }
            return roots.compactMap { item -> MCPResource? in
                guard case .object(let obj) = item, case .string(let slug)? = obj["slug"] else { return nil }
                let name = Self.stringField(obj, "name") ?? slug
                return MCPResource(uri: "apple-docs://framework/\(slug)", name: name, mimeType: "application/json")
            }
        } catch {
            throw JSONRPCError(code: JSONRPCError.internalError, message: "Failed listing federated resources.")
        }
    }

    func federatedReadResource(
        federated: FederatedCorpusService,
        uri: String
    ) async throws(JSONRPCError) -> [MCPResourceContents] {
        if uri.hasPrefix("apple-docs://doc/") {
            return try await readFederatedDocResource(federated: federated, uri: uri)
        }
        if let remote = federated.remoteClient {
            if let remoteContents = try await readRemoteResource(
                remote: remote,
                uri: uri,
                allowFallback: federated.localOfficialReader != nil
            ) {
                return remoteContents
            }
        }
        return try await readLocalResource(uri)
    }

    private func readFederatedDocResource(
        federated: FederatedCorpusService,
        uri: String
    ) async throws(JSONRPCError) -> [MCPResourceContents] {
        let rawKey = String(uri.dropFirst("apple-docs://doc/".count))
        do throws(any Error) {
            let doc = try await federated.readDoc(arguments: ["path": .string(rawKey)], scope: .all)
            if case .object(let obj) = doc, case .string(let content)? = obj["content"] {
                return [.text(uri: uri, mimeType: "text/markdown", content)]
            }
            throw JSONRPCError(code: JSONRPCError.invalidParams, message: "Document not found: \(rawKey)")
        } catch let rpc as JSONRPCError {
            throw rpc
        } catch {
            throw JSONRPCError(code: JSONRPCError.internalError, message: "\(error)")
        }
    }

    private func readRemoteResource(
        remote: RemoteMCPClient,
        uri: String,
        allowFallback: Bool
    ) async throws(JSONRPCError) -> [MCPResourceContents]? {
        do {
            let res = try await remote.readResource(uri: uri)
            guard case .object(let obj) = res, case .array(let contents)? = obj["contents"] else { return nil }
            return contents.compactMap { Self.decodeResourceContent($0, fallbackURI: uri) }
        } catch {
            if allowFallback { return nil }
            throw JSONRPCError(code: JSONRPCError.internalError, message: "\(error)")
        }
    }

    private static func decodeResourceContent(_ item: JSONValue, fallbackURI: String) -> MCPResourceContents? {
        guard case .object(let obj) = item else { return nil }
        let uri = stringField(obj, "uri") ?? fallbackURI
        let mime = stringField(obj, "mimeType")
        if let text = stringField(obj, "text") { return .text(uri: uri, mimeType: mime, text) }
        if let blob = stringField(obj, "blob") { return .blob(uri: uri, mimeType: mime, base64: blob) }
        return nil
    }

    private static func topResultPath(in payload: JSONValue) -> String? {
        guard case .object(let dict) = payload, case .array(let results)? = dict["results"],
            let first = results.first, case .object(let obj) = first
        else { return nil }
        return stringField(obj, "path")
    }

    private static func stringField(_ dict: OrderedDictionary<String, JSONValue>, _ key: String) -> String? {
        guard case .string(let s)? = dict[key] else { return nil }
        return s
    }

    private static func orderedArguments(_ arguments: JSON) -> OrderedDictionary<String, JSONValue> {
        guard case .object(let dict) = JSONValue(arguments) else { return [:] }
        return dict
    }
}
