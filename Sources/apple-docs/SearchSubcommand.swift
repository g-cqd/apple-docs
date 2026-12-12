import AemiJSONCore
import AppleDocsCommands
import ArgumentParser
import Foundation
import OrderedCollections

/// `apple-docs search <query>` — federated hybrid search across official docs (remote or local DB) + extensions.
struct SearchSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Search official Apple docs (remote or local) merged in parallel with local extensions."
    )

    @Argument(help: "Search query text.") var query: String
    @Option(name: .shortAndLong, help: "Filter to a framework slug (e.g. swiftui).") var framework: String?
    @Option(name: .shortAndLong, help: "Filter to a source type (e.g. apple-docc, hig, wwdc).") var source: String?
    @Option(name: .shortAndLong, help: "Filter to a document kind.") var kind: String?
    @Option(name: .long, help: "Filter by language (swift or objc).") var language: String?
    @Option(name: .long, help: "Filter by platform (ios, macos, watchos, tvos, visionos).") var platform: String?
    @Option(name: .long, help: "Filter by WWDC year.") var year: Int?
    @Option(name: .long, help: "Filter by WWDC track.") var track: String?
    @Option(name: .long, help: "Deprecated filter: include, exclude, or only.") var deprecated: String?
    @Option(name: .shortAndLong, help: "Maximum number of results (defaults to config default-limit, 25).") var limit:
        Int?
    @OptionGroup var common: QueryCLIOptions

    func run() async throws {
        let service = try common.makeFederatedService()
        defer { Task { await service.close() } }
        let payload = try await service.searchDocs(arguments: buildArguments(), scope: common.resolvedScope)
        if common.json {
            try QueryCLIOptions.printJSON(payload)
            return
        }
        QueryCLIOptions.emitWarnings(from: payload)
        printFormattedResults(payload, showOrigin: !service.extensions.isEmpty)
    }

    private func buildArguments() -> OrderedDictionary<String, JSONValue> {
        let resolvedLimit = limit ?? AppleDocsUserConfig.load().defaultLimit
        var args: OrderedDictionary<String, JSONValue> = ["query": .string(query), "limit": .int(Int64(resolvedLimit))]
        let optionalStrings: [(String, String?)] = [
            ("framework", framework), ("source", source), ("kind", kind),
            ("language", language), ("platform", platform), ("track", track), ("deprecated", deprecated)
        ]
        for (key, value) in optionalStrings {
            if let value { args[key] = .string(value) }
        }
        if let year { args["year"] = .int(Int64(year)) }
        return args
    }

    private func printFormattedResults(_ payload: JSONValue, showOrigin: Bool) {
        guard case .object(let dict) = payload, case .array(let results)? = dict["results"], !results.isEmpty else {
            print("No results for \"\(query)\".")
            return
        }
        for (idx, item) in results.enumerated() {
            guard case .object(let obj) = item else { continue }
            let title = str(obj["title"]) ?? "(untitled)"
            let path = str(obj["path"]) ?? ""
            let badge = showOrigin ? "[\(str(obj["origin"]) ?? "official")] " : ""
            print("\(idx + 1). \(badge)\(title) — \(path)")
            if let abstract = str(obj["abstract"]), !abstract.isEmpty {
                print("   \(abstract)")
            }
        }
    }

    private func str(_ v: JSONValue?) -> String? {
        guard case .string(let s)? = v else { return nil }
        return s
    }
}
