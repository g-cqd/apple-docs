import AppleDocsCommands
import AppleDocsSetup
import AppleDocsSetupDarwin
import AppleDocsStorage
import ArgumentParser

/// `apple-docs setup` command group (host capability diagnostics, CoreGlyphs SF Symbols sync, Apple Fonts DMG sync).
struct SetupSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "setup",
        abstract: "Inspect host authoring capabilities or synchronize macOS SF Symbols and Apple Fonts.",
        subcommands: [
            SetupDoctorSubcommand.self,
            SetupSyncSymbolsSubcommand.self,
            SetupSyncFontsSubcommand.self
        ],
        defaultSubcommand: SetupDoctorSubcommand.self
    )
}

private struct SetupDoctorSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Report cross-platform and macOS-only authoring bundle availability."
    )

    func run() {
        let caps = DarwinSetupHost.capabilities
        let bundles = DarwinAssetLocator.discover()
        print("snapshot-install: \(caps.supportsSnapshotInstall)")
        print("upstream-crawl: \(caps.supportsUpstreamCrawl)")
        print("darwin-coreglyphs: \(bundles.coreGlyphsBundlePath ?? "unavailable")")
        print("darwin-coreglyphs-private: \(bundles.coreGlyphsPrivateBundlePath ?? "unavailable")")
        print("darwin-sf-symbols-app: \(bundles.sfSymbolsAppPath ?? "unavailable")")
        print("darwin-xcode-cache: \(bundles.xcodeDocumentationCachePath ?? "unavailable")")
    }
}

// @dl:accept -- ArgumentParser subcommand declarations share the ParsableCommand shape
private struct SetupSyncSymbolsSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync-symbols",
        abstract: "Synchronize SF Symbols metadata from macOS CoreGlyphs (public + private) into a Swift v1 corpus."
    )

    @Option(name: .long, help: "Target Swift v1 corpus database path.")
    var db: String?

    @Option(name: .long, help: "Scope to sync: all (default), public, or private.")
    var scope = "all"

    @Option(name: .long, help: "Optional explicit path to CoreGlyphs.bundle / CoreGlyphsPrivate.bundle.")
    var bundle: String?

    func run() throws {
        let store = try CorpusStore(path: db ?? CorpusPaths.defaultDatabasePath(), options: .readWrite)
        defer { store.close() }
        let normalized = scope.lowercased()
        if normalized == "all" {
            let full = try DarwinCoreGlyphsSync.syncAll(into: store, publicBundlePath: bundle)
            for report in full.reports {
                print("Synced \(report.symbolsSynced) \(report.scope) SF Symbols from \(report.bundlePath)")
            }
        } else {
            let report = try DarwinCoreGlyphsSync.sync(into: store, bundlePath: bundle, scope: normalized)
            print("Synced \(report.symbolsSynced) \(report.scope) SF Symbols from \(report.bundlePath)")
        }
    }
}

// @dl:accept -- ArgumentParser subcommand declarations share the ParsableCommand shape
private struct SetupSyncFontsSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync-fonts",
        abstract: "Download, extract (hdiutil + pkgutil), and index Apple Fonts DMGs into a Swift v1 corpus."
    )

    @Option(name: .long, help: "Target Swift v1 corpus database path.")
    var db: String?

    @Option(name: .long, help: "Resources directory where fonts/original and fonts/extracted are stored.")
    var resources: String?

    @Flag(
        name: .long,
        inversion: .prefixedNo,
        help: "Download & extract DMGs (use --no-download to index existing files)."
    )
    var download = true

    func run() async throws {
        let store = try CorpusStore(path: db ?? CorpusPaths.defaultDatabasePath(), options: .readWrite)
        defer { store.close() }
        let report = try await DarwinAppleFontsSync.sync(
            into: store,
            resourcesDirectory: resources ?? CorpusPaths.defaultResourcesDirectory(),
            downloadDMGs: download
        )
        print(
            "Synced Apple Fonts: families=\(report.families), downloaded=\(report.downloaded), extracted=\(report.extracted), indexed=\(report.indexedFiles), variable=\(report.variableFiles)"
        )
        for failure in report.failures {
            print("warning: \(failure)")
        }
    }
}
