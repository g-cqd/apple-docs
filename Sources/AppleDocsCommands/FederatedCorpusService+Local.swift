import AemiJSONCore
import AppleDocsSearch
import OrderedCollections

extension FederatedCorpusService {
    func executeLocalOfficial(
        reader: CorpusReaderHandle,
        name: String,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(FederatedCorpusError) -> JSONValue {
        do throws(any Error) {
            switch name {
                case "search_docs":
                    return try await Self.searchLocal(reader: reader, arguments: arguments)
                case "read_doc":
                    return try await readLocal(reader: reader, arguments: arguments)
                case "list_frameworks":
                    let kind = Self.extractString(arguments["kind"])
                    return try await reader.withConnection { try ToolPayloads.frameworks(kind: kind, on: $0) }
                case "browse":
                    let req = ToolPayloads.BrowseRequest(
                        framework: Self.extractString(arguments["framework"]) ?? "",
                        path: Self.extractString(arguments["path"]),
                        year: Self.extractInt(arguments["year"]).map(Int.init),
                        limit: Self.extractInt(arguments["limit"]).map(Int.init)
                    )
                    return try await reader.withConnection { try ToolPayloads.browse(req, on: $0) }
                case "list_taxonomy":
                    let field = Self.extractString(arguments["field"])
                    let all = Self.extractBool(arguments["all"]) == true
                    return try await reader.withConnection { try ToolPayloads.taxonomy(field: field, all: all, on: $0) }
                case "search_sf_symbols":
                    let q = Self.extractString(arguments["query"])
                    let scope = Self.extractString(arguments["scope"])
                    let limit = Self.extractInt(arguments["limit"]).map(Int.init)
                    return try await reader.withConnection {
                        try ToolPayloads.sfSymbols(query: q, scope: scope, limit: limit, on: $0)
                    }
                case "list_apple_fonts":
                    return try await reader.withConnection { try ToolPayloads.appleFonts(on: $0) }
                default:
                    throw FederatedCorpusError.localError("Unsupported local tool: \(name)")
            }
        } catch let fedError as FederatedCorpusError {
            throw fedError
        } catch {
            throw .localError("\(error)")
        }
    }

    static func searchLocal(
        reader: CorpusReaderHandle,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws -> JSONValue {
        var minimums: [String: String] = [:]
        if case .object(let mv)? = arguments["minVersion"] {
            for key in ["ios", "macos", "watchos", "tvos", "visionos"] {
                if case .string(let v)? = mv[key] { minimums[key] = v }
            }
        }
        let options = SearchOptions(
            query: extractString(arguments["query"]) ?? "",
            framework: extractString(arguments["framework"]),
            source: extractString(arguments["source"]),
            kind: extractString(arguments["kind"]),
            language: extractString(arguments["language"]),
            platform: extractString(arguments["platform"]),
            minimumVersions: minimums,
            limit: Int(extractInt(arguments["limit"]) ?? 25),
            year: extractInt(arguments["year"]).map(Int.init),
            track: extractString(arguments["track"]),
            deprecated: extractString(arguments["deprecated"])
        )
        let semantic = await reader.semanticResources()
        let outcome = try await reader.withConnection { try CorpusSearch.search(options, semantic: semantic, on: $0) }
        return outcome.jsonValue
    }

    func readLocal(
        reader: CorpusReaderHandle,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(FederatedCorpusError) -> JSONValue {
        let request = DocumentLookup.Request(
            path: Self.extractString(arguments["path"]),
            symbol: Self.extractString(arguments["symbol"]),
            framework: Self.extractString(arguments["framework"]),
            section: Self.extractString(arguments["section"]),
            includeSections: true
        )
        do {
            return try await reader.withStore { try DocumentLookup.lookup(request, on: $0) }
        } catch {
            throw .localError("\(error)")
        }
    }

    static func extractArray(_ payload: JSONValue, key: String) -> [JSONValue] {
        guard case .object(let dict) = payload, case .array(let arr)? = dict[key] else { return [] }
        return arr
    }

    static func isFound(_ payload: JSONValue) -> Bool {
        guard case .object(let dict) = payload else { return false }
        if case .bool(let found)? = dict["found"] { return found }
        return dict["content"] != nil || dict["title"] != nil || dict["path"] != nil
    }

    static func hasBrowseEntries(_ payload: JSONValue) -> Bool {
        guard case .object(let dict) = payload else { return false }
        return ["pages", "children", "items", "years", "sessions"]
            .contains { key in
                if case .array(let arr)? = dict[key] { return !arr.isEmpty }
                return false
            }
    }

    static func withOrigin(_ item: JSONValue, origin: String) -> JSONValue {
        guard case .object(var dict) = item else { return item }
        dict["origin"] = .string(origin)
        return .object(dict)
    }

    static func annotateSingleOrigin(_ payload: JSONValue, origin: String, warning: String?) -> JSONValue {
        guard case .object(var dict) = payload else { return payload }
        dict["origin"] = .string(origin)
        if case .array(let results)? = dict["results"] {
            dict["results"] = .array(results.map { withOrigin($0, origin: origin) })
        }
        if let warning { dict["warnings"] = .array([.string(warning)]) }
        return .object(dict)
    }

    static func extractString(_ v: JSONValue?) -> String? {
        guard case .string(let s)? = v else { return nil }
        return s
    }

    static func extractInt(_ v: JSONValue?) -> Int64? {
        guard case .int(let n)? = v else { return nil }
        return n
    }

    static func extractBool(_ v: JSONValue?) -> Bool? {
        guard case .bool(let b)? = v else { return nil }
        return b
    }
}
