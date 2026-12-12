import AemiJSONCore
import AppleDocsCommands
import AppleDocsExtensions
import AppleDocsStorage
import ArgumentParser
import Foundation
import OrderedCollections

/// `apple-docs status` — report version, remote instance, local whole DB availability, and extensions.
struct StatusSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show runtime version, remote instance, local corpus status, and installed/project extensions."
    )

    @OptionGroup var common: QueryCLIOptions

    func run() async throws {
        let runtime = RuntimeStatus()
        let service = try common.makeFederatedService()
        defer { Task { await service.close() } }

        var localDocs = 0
        var localRoots = 0
        var localPresent = false
        if let dbPath = service.configuration.databasePath, FileManager.default.fileExists(atPath: dbPath),
            let store = try? CorpusStore(path: dbPath, options: .readOnly)
        {
            defer { store.close() }
            localPresent = true
            localDocs = Int((try? store.connection.queryOne("SELECT COUNT(*) FROM documents")?.integer(at: 0)) ?? 0)
            localRoots = Int((try? store.connection.queryOne("SELECT COUNT(*) FROM roots")?.integer(at: 0)) ?? 0)
        }

        if common.json {
            let dict: OrderedDictionary<String, JSONValue> = [
                "version": .string(runtime.version),
                "remote": service.configuration.remoteURL.map(JSONValue.string) ?? .null,
                "offline": .bool(service.configuration.offline),
                "localDatabasePresent": .bool(localPresent),
                "localDatabasePath": service.configuration.databasePath.map(JSONValue.string) ?? .null,
                "localDocuments": .int(Int64(localDocs)),
                "localRoots": .int(Int64(localRoots)),
                "extensions": .array(
                    service.extensions.map { ext in
                        .object([
                            "id": .string(ext.id.rawValue),
                            "scope": .string(ext.scope.rawValue),
                            "documents": .int(Int64(ext.documentCount)),
                            "path": .string(ext.databasePath)
                        ])
                    }
                )
            ]
            try QueryCLIOptions.printJSON(.object(dict))
            return
        }

        print("apple-docs \(runtime.version)")
        print("remote:     \(service.configuration.remoteURL ?? "(none)")")
        print("offline:    \(service.configuration.offline)")
        if localPresent, let dbPath = service.configuration.databasePath {
            let role = service.remoteClient != nil ? "fallback if remote offline" : "primary"
            print("local db:   \(dbPath) (\(localDocs) docs, \(localRoots) roots; \(role))")
        } else {
            print("local db:   (not installed)")
        }
        print("extensions: \(service.extensions.count) active")
        for ext in service.extensions {
            print("  - \(ext.id.rawValue) [\(ext.scope.rawValue)] \(ext.documentCount) docs (\(ext.databasePath))")
        }
    }
}
