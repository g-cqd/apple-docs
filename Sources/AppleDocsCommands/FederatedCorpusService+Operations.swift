public import AemiJSONCore
import AppleDocsExtensions
import AppleDocsSearch
public import OrderedCollections

extension FederatedCorpusService {
    /// Reads a document by `path` (supports `ext:<id>/<path>`) or `symbol` name.
    public func readDoc(
        arguments: OrderedDictionary<String, JSONValue>,
        scope: FederatedScope = .all
    ) async throws(FederatedCorpusError) -> JSONValue {
        refreshProjectExtensionIfStale()
        if let explicit = try await readExplicitExtensionPath(arguments: arguments) { return explicit }

        let matchingExts = extensions.filter { scope.includesExtension(id: $0.id.rawValue) }
        if !scope.includesOfficial {
            return (try await readFromExtensions(matchingExts, arguments: arguments, warning: nil))
                ?? .object(["found": .bool(false)])
        }

        if hasOfficialBackend {
            do {
                let (payload, warning) = try await callOfficialTool(name: "read_doc", arguments: arguments)
                if Self.isFound(payload) {
                    return Self.annotateSingleOrigin(payload, origin: "official", warning: warning)
                }
            } catch {
                if let hit = try await readFromExtensions(
                    matchingExts,
                    arguments: arguments,
                    warning: "Official backend unavailable: \(error.description)"
                ) {
                    return hit
                }
                throw error
            }
        }
        return (try await readFromExtensions(matchingExts, arguments: arguments, warning: nil))
            ?? .object(["found": .bool(false)])
    }

    public func listFrameworks(
        kind: String?,
        scope: FederatedScope = .all
    ) async throws(FederatedCorpusError) -> JSONValue {
        refreshProjectExtensionIfStale()
        var roots: [JSONValue] = []
        var warnings: [String] = []
        var args: OrderedDictionary<String, JSONValue> = [:]
        if let kind { args["kind"] = .string(kind) }

        if scope.includesOfficial, hasOfficialBackend {
            do {
                let (payload, warning) = try await callOfficialTool(name: "list_frameworks", arguments: args)
                if let warning { warnings.append(warning) }
                roots.append(
                    contentsOf: Self.extractArray(payload, key: "roots").map { Self.withOrigin($0, origin: "official") }
                )
            } catch {
                warnings.append("Official backend unavailable: \(error.description)")
            }
        }
        for ext in extensions where scope.includesExtension(id: ext.id.rawValue) {
            guard let reader = extensionReaders[ext.id.rawValue] else { continue }
            if let payload = try? await reader.withConnection({ try ToolPayloads.frameworks(kind: kind, on: $0) }) {
                let origin = "ext:\(ext.id.rawValue)"
                roots.append(
                    contentsOf: Self.extractArray(payload, key: "roots").map { Self.withOrigin($0, origin: origin) }
                )
            }
        }
        var out: OrderedDictionary<String, JSONValue> = ["roots": .array(roots), "total": .int(Int64(roots.count))]
        if !warnings.isEmpty { out["warnings"] = .array(warnings.map(JSONValue.string)) }
        return .object(out)
    }

    public func browse(
        arguments: OrderedDictionary<String, JSONValue>,
        scope: FederatedScope = .all
    ) async throws(FederatedCorpusError) -> JSONValue {
        refreshProjectExtensionIfStale()
        let req = ToolPayloads.BrowseRequest(
            framework: Self.extractString(arguments["framework"]) ?? "",
            path: Self.extractString(arguments["path"]),
            year: Self.extractInt(arguments["year"]).map(Int.init),
            limit: Self.extractInt(arguments["limit"]).map(Int.init)
        )
        for ext in extensions where scope.includesExtension(id: ext.id.rawValue) {
            guard let reader = extensionReaders[ext.id.rawValue] else { continue }
            if let payload = try? await reader.withConnection({ try ToolPayloads.browse(req, on: $0) }),
                Self.hasBrowseEntries(payload)
            {
                return Self.annotateSingleOrigin(payload, origin: "ext:\(ext.id.rawValue)", warning: nil)
            }
        }
        guard scope.includesOfficial, hasOfficialBackend else {
            return .object(["framework": .string(req.framework ?? ""), "pages": .array([]), "total": .int(0)])
        }
        let (payload, warning) = try await callOfficialTool(name: "browse", arguments: arguments)
        return Self.annotateSingleOrigin(payload, origin: "official", warning: warning)
    }

    public func listTaxonomy(
        field: String?,
        all: Bool,
        scope: FederatedScope = .all
    ) async throws(FederatedCorpusError) -> JSONValue {
        var args: OrderedDictionary<String, JSONValue> = [:]
        if let field { args["field"] = .string(field) }
        if all { args["all"] = .bool(true) }
        if scope.includesOfficial, hasOfficialBackend {
            return try await callOfficialTool(name: "list_taxonomy", arguments: args).payload
        }
        for ext in extensions where scope.includesExtension(id: ext.id.rawValue) {
            guard let reader = extensionReaders[ext.id.rawValue] else { continue }
            if let payload = try? await reader.withConnection({
                try ToolPayloads.taxonomy(field: field, all: all, on: $0)
            }) {
                return payload
            }
        }
        return .object([:])
    }

    public func callOfficialAssetTool(
        name: String,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(FederatedCorpusError) -> JSONValue {
        try await callOfficialTool(name: name, arguments: arguments).payload
    }

    private func readExplicitExtensionPath(
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(FederatedCorpusError) -> JSONValue? {
        guard let rawPath = Self.extractString(arguments["path"]), rawPath.lowercased().hasPrefix("ext:") else {
            return nil
        }
        let tail = String(rawPath.dropFirst(4))
        guard let slash = tail.firstIndex(of: "/") else { return nil }
        let extID = String(tail[..<slash]).lowercased()
        let innerPath = String(tail[tail.index(after: slash)...])
        guard let reader = extensionReaders[extID] else { return nil }
        var rewritten = arguments
        rewritten["path"] = .string(innerPath)
        let payload = try await readLocal(reader: reader, arguments: rewritten)
        return Self.annotateSingleOrigin(payload, origin: "ext:\(extID)", warning: nil)
    }

    private func readFromExtensions(
        _ exts: [ExtensionDescriptor],
        arguments: OrderedDictionary<String, JSONValue>,
        warning: String?
    ) async throws(FederatedCorpusError) -> JSONValue? {
        for ext in exts {
            guard let reader = extensionReaders[ext.id.rawValue] else { continue }
            let payload = try await readLocal(reader: reader, arguments: arguments)
            if Self.isFound(payload) {
                return Self.annotateSingleOrigin(payload, origin: "ext:\(ext.id.rawValue)", warning: warning)
            }
        }
        return nil
    }

    func callOfficialTool(
        name: String,
        arguments: OrderedDictionary<String, JSONValue>
    ) async throws(FederatedCorpusError) -> (payload: JSONValue, fallbackWarning: String?) {
        if configuration.preferLocalDatabase, let localOfficialReader {
            return (try await executeLocalOfficial(reader: localOfficialReader, name: name, arguments: arguments), nil)
        }
        if let remoteClient {
            do {
                return (try await remoteClient.callTool(name: name, arguments: arguments), nil)
            } catch let remoteErr {
                if let localOfficialReader {
                    let localValue = try await executeLocalOfficial(
                        reader: localOfficialReader,
                        name: name,
                        arguments: arguments
                    )
                    return (
                        localValue,
                        "Remote instance unreachable (\(remoteErr.description)); fell back to local database."
                    )
                }
                throw .remoteError(remoteErr)
            }
        }
        if let localOfficialReader {
            return (try await executeLocalOfficial(reader: localOfficialReader, name: name, arguments: arguments), nil)
        }
        throw .noBackendAvailable("No official database or remote instance configured.")
    }

    func searchOfficialBatch(
        arguments: OrderedDictionary<String, JSONValue>
    ) async -> (FederatedSearchRanker.SourceBatch?, String?) {
        do {
            let (payload, note) = try await callOfficialTool(name: "search_docs", arguments: arguments)
            return (
                FederatedSearchRanker.SourceBatch(
                    origin: "official",
                    isExtension: false,
                    results: Self.extractArray(payload, key: "results")
                ),
                note
            )
        } catch {
            return (nil, "Official backend unavailable: \(error)")
        }
    }

    static func searchExtensionBatch(
        reader: CorpusReaderHandle,
        origin: String,
        arguments: OrderedDictionary<String, JSONValue>
    ) async -> (FederatedSearchRanker.SourceBatch?, String?) {
        do {
            let payload = try await searchLocal(reader: reader, arguments: arguments)
            return (
                FederatedSearchRanker.SourceBatch(
                    origin: origin,
                    isExtension: true,
                    results: extractArray(payload, key: "results")
                ),
                nil
            )
        } catch {
            return (nil, "Extension '\(origin)' search failed: \(error)")
        }
    }
}
