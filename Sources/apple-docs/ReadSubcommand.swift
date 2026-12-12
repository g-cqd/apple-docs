import AemiJSONCore
import AppleDocsCommands
import ArgumentParser
import Foundation
import OrderedCollections

/// `apple-docs read <path-or-symbol>` — read a page from official (remote or local DB) or extensions.
struct ReadSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "read",
        abstract: "Read a documentation page as Markdown (supports remote instances and ext:<id>/<path>)."
    )

    @Argument(help: "Canonical path (e.g. swiftui/view, ext:myapp/mytype) or symbol name.")
    var target: String

    @Option(name: .shortAndLong, help: "Disambiguate symbol lookup by framework slug.")
    var framework: String?

    @Option(name: .long, help: "Return only a single section matching this heading.")
    var section: String?

    @OptionGroup var common: QueryCLIOptions

    func run() async throws {
        let service = try common.makeFederatedService()
        defer { Task { await service.close() } }

        var args: OrderedDictionary<String, JSONValue> = [:]
        if target.contains("/") || target.lowercased().hasPrefix("ext:") {
            args["path"] = .string(target)
        } else {
            args["symbol"] = .string(target)
        }
        if let framework { args["framework"] = .string(framework) }
        if let section { args["section"] = .string(section) }

        let payload = try await service.readDoc(arguments: args, scope: common.resolvedScope)
        if common.json {
            try QueryCLIOptions.printJSON(payload)
            return
        }
        QueryCLIOptions.emitWarnings(from: payload)
        guard case .object(let dict) = payload else {
            throw ExitCode.failure
        }
        if case .bool(false)? = dict["found"] {
            FileHandle.standardError.write(Data("Not found: \(target)\n".utf8))
            throw ExitCode.failure
        }
        if case .string(let content)? = dict["content"], !content.isEmpty {
            print(content)
        } else if case .string(let title)? = dict["title"] {
            print("# \(title)")
        } else {
            try QueryCLIOptions.printJSON(payload)
        }
    }
}
