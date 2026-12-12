import AemiJSONCore
import AppleDocsCommands
import ArgumentParser
import Foundation
import OrderedCollections

/// `apple-docs list` — list roots across official + extensions, or browse a specific framework.
struct ListSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List indexed frameworks/collections across official + extensions, or browse one framework."
    )

    @Option(name: .shortAndLong, help: "Filter roots by kind (framework, technology, tooling, package, ...).") var kind:
        String?
    @Option(name: .shortAndLong, help: "Browse pages inside a specific framework slug.") var framework: String?
    @Option(name: .long, help: "Drill into a path inside --framework.") var path: String?
    @Option(name: .long, help: "WWDC year when browsing wwdc.") var year: Int?
    @Option(name: .shortAndLong, help: "Maximum pages when browsing (default 100).") var limit = 100
    @OptionGroup var common: QueryCLIOptions

    func run() async throws {
        let service = try common.makeFederatedService()
        defer { Task { await service.close() } }
        if let framework {
            try await runBrowse(framework: framework, service: service)
        } else {
            try await runListFrameworks(service: service)
        }
    }

    private func runBrowse(framework: String, service: FederatedCorpusService) async throws {
        var args: OrderedDictionary<String, JSONValue> = ["framework": .string(framework), "limit": .int(Int64(limit))]
        if let path { args["path"] = .string(path) }
        if let year { args["year"] = .int(Int64(year)) }
        let payload = try await service.browse(arguments: args, scope: common.resolvedScope)
        if common.json {
            try QueryCLIOptions.printJSON(payload)
            return
        }
        QueryCLIOptions.emitWarnings(from: payload)
        guard case .object(let dict) = payload, case .array(let pages)? = dict["pages"] else { return }
        for page in pages {
            if case .object(let obj) = page {
                print("\(str(obj["path"]) ?? "")\t\(str(obj["title"]) ?? "")")
            }
        }
    }

    private func runListFrameworks(service: FederatedCorpusService) async throws {
        let payload = try await service.listFrameworks(kind: kind, scope: common.resolvedScope)
        if common.json {
            try QueryCLIOptions.printJSON(payload)
            return
        }
        QueryCLIOptions.emitWarnings(from: payload)
        guard case .object(let dict) = payload, case .array(let roots)? = dict["roots"] else { return }
        let showOrigin = !service.extensions.isEmpty
        for root in roots {
            guard case .object(let obj) = root else { continue }
            let slug = str(obj["slug"]) ?? ""
            let name = str(obj["name"]) ?? slug
            let count = int(obj["pageCount"]) ?? 0
            let prefix = showOrigin ? "[\(str(obj["origin"]) ?? "official")]\t" : ""
            print("\(prefix)\(slug)\t\(name)\t(\(count) pages)")
        }
    }

    private func str(_ v: JSONValue?) -> String? {
        guard case .string(let s)? = v else { return nil }
        return s
    }

    private func int(_ v: JSONValue?) -> Int64? {
        guard case .int(let n)? = v else { return nil }
        return n
    }
}
