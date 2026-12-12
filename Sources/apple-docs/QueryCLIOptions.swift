import AemiJSONCore
import AppleDocsCommands
import AppleDocsExtensions
import AppleDocsOutput
import AppleDocsStorage
import ArgumentParser
import Foundation
import OrderedCollections

/// Shared query options across read/search/browse/status CLI subcommands.
///
/// Supports zero-local-archive remote queries (`--remote` / `APPLE_DOCS_REMOTE` / `config.json`),
/// automatic fallback to the local whole database when present and remote is offline, and parallel
/// merging with global + project-local extensions (`--project`, `--ext`, `--scope`).
struct QueryCLIOptions: ParsableArguments {
    @Option(name: .long, help: "Override local corpus database path.")
    var db: String?

    @Option(name: .long, help: "Remote apple-docs instance URL (e.g. https://apple-docs.everest.mt).")
    var remote: String?

    @Flag(name: .long, help: "Disable remote queries and use local database + local extensions only.")
    var offline = false

    @Option(name: .long, help: "Swift project directory for auto-discovered .apple-docs/project.db.")
    var project: String?

    @Option(name: .long, help: "Additional extension SQLite database path (repeatable).")
    var ext: [String] = []

    @Option(name: .long, help: "Query scope: all, official, local, or ext:<id> (default: all).")
    var scope: String?

    @Option(name: .long, help: "Relative RRF boost for local extension hits (default: 1.15).")
    var localBoost: Double?

    @Flag(name: .long, help: "Disable automatic incremental sync of stale project extensions.")
    var noAutoSync = false

    @Flag(name: .long, help: "Emit machine-readable JSON instead of formatted text.")
    var json = false

    var resolvedScope: FederatedScope {
        FederatedScope.parse(scope ?? AppleDocsUserConfig.load().defaultScope)
    }

    func makeFederatedService() throws -> FederatedCorpusService {
        let config = FederatedCorpusConfiguration.resolve(
            databasePath: db,
            remoteURL: remote,
            offline: offline,
            localBoost: localBoost,
            projectDirectory: project,
            explicitExtensions: ext,
            autoSyncProject: noAutoSync ? false : nil
        )
        return try FederatedCorpusService(configuration: config)
    }

    func openReadOnlyStore() throws -> CorpusStore {
        let path = db ?? CorpusPaths.defaultDatabasePath()
        return try CorpusStore(path: path, options: .readOnly)
    }

    /// Emits a `JSONValue` as formatted JSON to stdout.
    static func printJSON(_ value: JSONValue) throws {
        let bytes = try value.encodedBytes()
        print(String(decoding: bytes, as: UTF8.self))
    }

    /// Prints any degradation/fallback warnings to stderr so stdout stays clean for piping.
    static func emitWarnings(from payload: JSONValue) {
        guard case .object(let dict) = payload, case .array(let warnings)? = dict["warnings"] else { return }
        for item in warnings {
            if case .string(let text) = item {
                FileHandle.standardError.write(Data("warning: \(text)\n".utf8))
            }
        }
    }

    func runQuery<Result: Encodable>(
        _ body: (CorpusStore) throws -> Result,
        formatText: (Result) -> String
    ) throws {
        let store = try openReadOnlyStore()
        defer { store.close() }
        let result = try body(store)
        if json {
            print(try PublicProjection.encodeJSON(result))
        } else {
            print(formatText(result))
        }
    }
}
