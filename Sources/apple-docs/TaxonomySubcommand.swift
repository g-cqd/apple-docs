import AemiJSONCore
import AppleDocsCommands
import ArgumentParser
import Foundation

/// `apple-docs taxonomy` — distinct taxonomy values across official (remote/local) or extensions.
struct TaxonomySubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "taxonomy",
        abstract: "List distinct taxonomy values and counts (kind, role, docKind, roleHeading, sourceType)."
    )

    @Option(name: .shortAndLong, help: "Inspect a single field.")
    var field: String?

    @Flag(name: .long, help: "Show full distribution instead of top 20.")
    var all = false

    @OptionGroup var common: QueryCLIOptions

    func run() async throws {
        let service = try common.makeFederatedService()
        defer { Task { await service.close() } }
        let payload = try await service.listTaxonomy(field: field, all: all, scope: common.resolvedScope)
        try QueryCLIOptions.printJSON(payload)
    }
}
