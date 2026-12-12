import AppleDocsCommands
import AppleDocsExtensions
import ArgumentParser
import Foundation

/// `apple-docs ext` subcommand group for local project and global documentation extensions.
struct ExtSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ext",
        abstract: "Manage local Swift project & global documentation extensions.",
        subcommands: [
            ExtSyncSubcommand.self,
            ExtInitSubcommand.self,
            ExtInstallSubcommand.self,
            ExtListSubcommand.self,
            ExtEnableSubcommand.self,
            ExtDisableSubcommand.self,
            ExtRemoveSubcommand.self
        ]
    )
}

private struct ExtSyncSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync",
        abstract:
            "Incrementally index a Swift project (symbols, doc comments, Markdown, optional DocC & deps) into a local extension DB."
    )

    @Argument(help: "Project directory to index (default: current working directory).")
    var path = "."

    @Option(name: .long, help: "Override extension identifier.")
    var id: String?

    @Option(name: .shortAndLong, help: "Write portable extension database to an explicit .db file path (useful in CI).")
    var output: String?

    @Option(name: .long, help: "Optional .doccarchive bundle to merge alongside Swift & Markdown docs.")
    var doccArchive: String?

    @Flag(name: .long, help: "Also index SwiftPM dependencies (.build/checkouts & local path dependencies).")
    var includeDeps = false

    @Flag(name: .long, help: "Also index internal Swift declarations (default: public, open, package).")
    var includeInternal = false

    @Flag(name: .long, help: "Emit JSON summary.")
    var json = false

    func run() throws {
        let userCfg = AppleDocsUserConfig.load()
        let parsedID = try id.map(ExtensionID.init)
        let report = try ExtensionManager.syncProject(
            at: path,
            explicitOutputDatabase: output,
            explicitID: parsedID,
            includeDependencies: includeDeps ? true : (userCfg.includeDependencies ? true : nil),
            includeInternal: includeInternal ? true : (userCfg.includeInternal ? true : nil),
            doccArchivePath: doccArchive,
            writeConfig: false
        )
        try printSyncReport(report, asJSON: json)
    }
}

private struct ExtInitSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "init",
        abstract: "Initialize .apple-docs.json + .apple-docs/.gitignore and perform initial project sync."
    )

    @Argument(help: "Project directory to initialize (default: current working directory).")
    var path = "."

    @Option(name: .long, help: "Override extension identifier.")
    var id: String?

    @Flag(name: .long, help: "Include SwiftPM dependencies by default in .apple-docs.json.")
    var includeDeps = false

    @Flag(name: .long, help: "Include internal Swift declarations by default.")
    var includeInternal = false

    @Flag(name: .long, help: "Emit JSON summary.")
    var json = false

    func run() throws {
        let parsedID = try id.map(ExtensionID.init)
        let report = try ExtensionManager.syncProject(
            at: path,
            explicitID: parsedID,
            includeDependencies: includeDeps,
            includeInternal: includeInternal,
            writeConfig: true
        )
        try printSyncReport(report, asJSON: json)
    }
}

private struct ExtInstallSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract:
            "Install a global documentation extension from a Swift package directory, .doccarchive, or prebuilt .db file."
    )

    @Argument(help: "Path to a Swift project directory, .doccarchive bundle, or .db file.")
    var source: String

    @Option(name: .long, help: "Extension identifier override.")
    var name: String?

    @Flag(name: .long, help: "Include SwiftPM dependencies when indexing a Swift package directory.")
    var includeDeps = false

    @Flag(name: .long, help: "Include internal Swift declarations when indexing a Swift package directory.")
    var includeInternal = false

    @Flag(name: .long, help: "Emit JSON.")
    var json = false

    func run() throws {
        let desc = try ExtensionManager.installGlobal(
            sourcePath: source,
            name: name,
            dataDirectory: CorpusPaths.defaultDataDirectory(),
            includeDependencies: includeDeps,
            includeInternal: includeInternal
        )
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(desc), as: UTF8.self))
            return
        }
        print("Installed extension '\(desc.id.rawValue)' (\(desc.documentCount) docs) -> \(desc.databasePath)")
    }
}

private struct ExtListSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List globally installed and auto-discovered project documentation extensions."
    )

    @Option(name: .long, help: "Project directory to check for .apple-docs/project.db.")
    var project: String?

    @Flag(name: .long, help: "Emit JSON.")
    var json = false

    func run() throws {
        let dataDir = CorpusPaths.defaultDataDirectory()
        var all = ExtensionManager.loadRegistry(dataDirectory: dataDir).extensions
        let searchDir = project ?? FileManager.default.currentDirectoryPath
        if let local = ExtensionManager.discoverProjectExtension(from: searchDir) {
            all.insert(local.descriptor, at: 0)
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(all), as: UTF8.self))
            return
        }
        if all.isEmpty {
            print("No extensions installed. Run 'apple-docs ext sync .' or 'apple-docs ext install <path>'.")
            return
        }
        for ext in all {
            let state = ext.enabled ? "enabled" : "disabled"
            print(
                "\(ext.id.rawValue)\t[\(ext.scope.rawValue), \(state)]\t\(ext.documentCount) docs\t\(ext.databasePath)"
            )
        }
    }
}

private struct ExtEnableSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "enable",
        abstract: "Enable a globally installed extension."
    )

    @Argument(help: "Extension identifier.") var id: String

    func run() throws {
        let updated = try ExtensionManager.setEnabled(
            id: try ExtensionID(id),
            enabled: true,
            dataDirectory: CorpusPaths.defaultDataDirectory()
        )
        print("Enabled extension '\(updated.id.rawValue)'.")
    }
}

private struct ExtDisableSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "disable",
        abstract: "Disable a globally installed extension without removing its database."
    )

    @Argument(help: "Extension identifier.") var id: String

    func run() throws {
        let updated = try ExtensionManager.setEnabled(
            id: try ExtensionID(id),
            enabled: false,
            dataDirectory: CorpusPaths.defaultDataDirectory()
        )
        print("Disabled extension '\(updated.id.rawValue)'.")
    }
}

private struct ExtRemoveSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove a globally installed extension and delete its SQLite database."
    )

    @Argument(help: "Extension identifier.") var id: String

    func run() throws {
        let parsed = try ExtensionID(id)
        try ExtensionManager.removeGlobal(id: parsed, dataDirectory: CorpusPaths.defaultDataDirectory())
        print("Removed extension '\(parsed.rawValue)'.")
    }
}

private func printSyncReport(_ report: ExtensionSyncReport, asJSON: Bool) throws {
    if asJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
        return
    }
    print(
        "Synced extension '\(report.id)': \(report.totalDocuments) total docs "
            + "(\(report.filesScanned) files: \(report.filesUpdated) updated, "
            + "\(report.filesUnchanged) unchanged, \(report.filesRemoved) removed) -> \(report.databasePath)"
    )
}
