import AemiJSONCore
import AppleDocsCommands
import ArgumentParser
import Foundation
import OrderedCollections

/// `apple-docs symbols [query]` — search SF Symbols from remote or local corpus.
struct SymbolsSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "symbols",
        abstract: "Search SF Symbols by name, category, alias, or keyword (supports remote instances)."
    )

    @Argument(help: "Symbol name or keyword (empty lists all).")
    var query = ""

    @Option(name: .long, help: "Symbol scope: public or private (default: public).")
    var symbolScope = "public"

    @Option(name: .shortAndLong, help: "Maximum results (default 50).")
    var limit = 50

    @OptionGroup var common: QueryCLIOptions

    func run() async throws {
        let service = try common.makeFederatedService()
        defer { Task { await service.close() } }

        let args: OrderedDictionary<String, JSONValue> = [
            "query": .string(query),
            "scope": .string(symbolScope),
            "limit": .int(Int64(limit))
        ]
        let payload = try await service.callOfficialAssetTool(name: "search_sf_symbols", arguments: args)
        if common.json {
            try QueryCLIOptions.printJSON(payload)
            return
        }
        if case .object(let dict) = payload, case .array(let symbols)? = dict["symbols"] {
            for item in symbols {
                if case .object(let obj) = item, case .string(let name)? = obj["name"] {
                    print(name)
                }
            }
        }
    }
}
