public import AemiJSONCore
public import AppleDocsExtensions
import Foundation
public import OrderedCollections

/// Unified federated documentation backend shared by CLI and MCP.
///
/// Combines a primary official source (remote `apple-docs` instance with automatic fallback to a
/// local whole `corpus.db` if present and offline) with zero or more local extensions, merging
/// search results in parallel via Reciprocal Rank Fusion (``FederatedSearchRanker``).
public final class FederatedCorpusService: Sendable {
    public let configuration: FederatedCorpusConfiguration
    public let remoteClient: RemoteMCPClient?
    public let localOfficialReader: CorpusReaderHandle?
    public let extensions: [ExtensionDescriptor]
    let extensionReaders: [String: CorpusReaderHandle]

    public init(configuration: FederatedCorpusConfiguration) throws(FederatedCorpusError) {
        self.configuration = configuration

        if let remoteURL = configuration.remoteURL, !configuration.offline {
            do {
                self.remoteClient = try RemoteMCPClient(
                    baseURL: remoteURL,
                    timeoutSeconds: configuration.remoteTimeoutSeconds,
                    cacheTTLSeconds: configuration.cacheTTLSeconds
                )
            } catch {
                throw .remoteError(error)
            }
        } else {
            self.remoteClient = nil
        }

        if let dbPath = configuration.databasePath, FileManager.default.fileExists(atPath: dbPath) {
            self.localOfficialReader = CorpusReaderHandle(
                databasePath: dbPath,
                maxReaders: configuration.maxReaders,
                highMemory: configuration.highMemory
            )
        } else {
            self.localOfficialReader = nil
        }

        let active = ExtensionManager.activeExtensions(
            dataDirectory: configuration.dataDirectory,
            projectDirectory: configuration.projectDirectory,
            explicitDatabasePaths: configuration.explicitExtensions,
            autoSyncStaleProject: configuration.autoSyncProject
        )
        self.extensions = active
        var readers: [String: CorpusReaderHandle] = [:]
        for ext in active {
            readers[ext.id.rawValue] = CorpusReaderHandle(databasePath: ext.databasePath, maxReaders: 2)
        }
        self.extensionReaders = readers
    }

    public var hasOfficialBackend: Bool {
        remoteClient != nil || localOfficialReader != nil
    }

    public func close() async {
        if let localOfficialReader { await localOfficialReader.close() }
        for reader in extensionReaders.values { await reader.close() }
    }

    public func refreshProjectExtensionIfStale() {
        guard configuration.autoSyncProject else { return }
        for ext in extensions {
            ExtensionManager.refreshIfStale(ext)
        }
    }

    /// Searches official (remote with automatic local-DB fallback) and matching local extensions in parallel.
    public func searchDocs(
        arguments: OrderedDictionary<String, JSONValue>,
        scope: FederatedScope = .all
    ) async throws(FederatedCorpusError) -> JSONValue {
        refreshProjectExtensionIfStale()
        let query = Self.extractString(arguments["query"]) ?? ""
        let limit = Int(Self.extractInt(arguments["limit"]) ?? 25)
        let matchingExts = extensions.filter { scope.includesExtension(id: $0.id.rawValue) }
        let includeOfficial = scope.includesOfficial && hasOfficialBackend

        guard includeOfficial || !matchingExts.isEmpty else {
            throw .noBackendAvailable(
                "No documentation backend configured. Run 'apple-docs config set remote https://apple-docs.everest.mt', 'apple-docs setup', or 'apple-docs ext sync .'."
            )
        }
        if includeOfficial, matchingExts.isEmpty {
            let (payload, warning) = try await callOfficialTool(name: "search_docs", arguments: arguments)
            return Self.annotateSingleOrigin(payload, origin: "official", warning: warning)
        }

        let (batches, warnings) = await fanOutSearch(
            includeOfficial: includeOfficial,
            matchingExts: matchingExts,
            arguments: arguments
        )
        let merged = FederatedSearchRanker.merge(
            batches: batches,
            query: query,
            localBoost: configuration.localBoost,
            limit: limit
        )
        var response: OrderedDictionary<String, JSONValue> = [
            "query": .string(query),
            "total": .int(Int64(merged.count)),
            "results": .array(merged)
        ]
        if !warnings.isEmpty { response["warnings"] = .array(warnings.map(JSONValue.string)) }
        return .object(response)
    }

    private func fanOutSearch(
        includeOfficial: Bool,
        matchingExts: [ExtensionDescriptor],
        arguments: OrderedDictionary<String, JSONValue>
    ) async -> ([FederatedSearchRanker.SourceBatch], [String]) {
        var batches: [FederatedSearchRanker.SourceBatch] = []
        var warnings: [String] = []

        await withTaskGroup(of: (FederatedSearchRanker.SourceBatch?, String?).self) { group in
            if includeOfficial {
                group.addTask { [self] in
                    await searchOfficialBatch(arguments: arguments)
                }
            }
            for ext in matchingExts {
                guard let reader = extensionReaders[ext.id.rawValue] else { continue }
                let origin = "ext:\(ext.id.rawValue)"
                group.addTask {
                    await Self.searchExtensionBatch(reader: reader, origin: origin, arguments: arguments)
                }
            }
            for await (batch, warning) in group {
                if let batch { batches.append(batch) }
                if let warning { warnings.append(warning) }
            }
        }
        batches.sort { lhs, rhs in
            if lhs.isExtension != rhs.isExtension { return !lhs.isExtension }
            return lhs.origin < rhs.origin
        }
        return (batches, warnings)
    }
}
