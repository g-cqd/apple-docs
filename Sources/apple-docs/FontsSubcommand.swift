import AemiJSONCore
import AppleDocsCommands
import ArgumentParser
import Foundation
import OrderedCollections

/// `apple-docs fonts` — list indexed Apple fonts from remote or local corpus.
struct FontsSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fonts",
        abstract: "List indexed Apple font families and file IDs (supports remote instances)."
    )

    @OptionGroup var common: QueryCLIOptions

    func run() async throws {
        let service = try common.makeFederatedService()
        defer { Task { await service.close() } }

        let payload = try await service.callOfficialAssetTool(name: "list_apple_fonts", arguments: [:])
        if common.json {
            try QueryCLIOptions.printJSON(payload)
            return
        }
        if case .object(let dict) = payload, case .array(let fonts)? = dict["fonts"] {
            for item in fonts {
                if case .object(let obj) = item, case .string(let id)? = obj["id"] {
                    let family: String
                    if case .string(let f)? = obj["family"] { family = f } else { family = "" }
                    print("\(id)\t\(family)")
                }
            }
        }
    }
}
