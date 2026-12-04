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
            SetupPrerenderSymbolsSubcommand.self,
            SetupStampCodepointsSubcommand.self,
            SetupSyncFontsSubcommand.self,
            SetupOptimizeSectionsSubcommand.self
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
private struct SetupPrerenderSymbolsSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prerender-symbols",
        abstract: "Pre-render indexed SF Symbols (public + private, 9x3 weight x scale) into vector SVGs in-process."
    )

    @Option(name: .long, help: "Target Swift v1 corpus database path.")
    var db: String?

    @Option(name: .long, help: "Resources directory where symbols/<scope>/ SVGs are written.")
    var resources: String?

    @Option(name: .long, help: "Scope: all (default), public, or private.")
    var scope = "all"

    @Flag(name: .long, help: "Only render regular/medium SVGs instead of all 27 weight x scale variants.")
    var regularOnly = false

    @Flag(name: .long, help: "Wipe existing pre-rendered symbols directory before rendering.")
    var reset = false

    @Option(name: .long, help: "Parallel in-process worker count (default: CPU count).")
    var concurrency: Int?

    func run() async throws {
        let store = try CorpusStore(path: db ?? CorpusPaths.defaultDatabasePath(), options: .readWrite)
        defer { store.close() }
        let report = try await DarwinSFSymbolPrerenderer.prerender(
            from: store,
            resourcesDirectory: resources ?? CorpusPaths.defaultResourcesDirectory(),
            scope: scope,
            regularOnly: regularOnly,
            concurrency: concurrency ?? 8,
            resetCache: reset
        )
        print(
            "Pre-rendered SF Symbols: symbols=\(report.symbols), rendered=\(report.rendered), skipped=\(report.skipped), bitmap_only=\(report.bitmapOnly), unsupported=\(report.unsupported), partial_unsupported=\(report.partialUnsupported), failed=\(report.failed)"
        )
    }
}

// @dl:accept -- ArgumentParser subcommand declarations share the ParsableCommand shape
private struct SetupStampCodepointsSubcommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stamp-codepoints",
        abstract: "Stamp Unicode PUA codepoints onto public SF Symbols using SF Symbols.app."
    )

    @Option(name: .long, help: "Target Swift v1 corpus database path.")
    var db: String?

    @Option(name: .long, help: "Optional explicit path to SF Symbols.app.")
    var appPath: String?

    @Flag(name: .long, help: "Re-stamp all public symbols even if codepoint is already populated.")
    var force = false

    func run() async throws {
        let store = try CorpusStore(path: db ?? CorpusPaths.defaultDatabasePath(), options: .readWrite)
        defer { store.close() }
        let report = try await DarwinSFSymbolCodepointStamper.stamp(into: store, appPath: appPath, force: force)
        if let app = report.appPath {
            print(
                "Stamped SF Symbol codepoints: stamped=\(report.stamped)/\(report.requested) (skipped=\(report.skipped), app=\(app) v\(report.appMajorVersion ?? 0))"
            )
        } else {
            print("SF Symbols.app not found; skipped codepoint stamping.")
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

// @dl:accept -- ArgumentParser subcommand declarations share the ParsableCommand shape
private struct SetupOptimizeSectionsSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "optimize-sections",
        abstract: "Train a shared Zstandard dictionary and recompress document_sections (typically ~23% smaller)."
    )

    @Option(name: .long, help: "Target Swift v1 corpus database path.")
    var db: String?

    @Option(name: .long, help: "Dictionary size budget in bytes (default: 112640).")
    var dictBytes = 112_640

    @Option(name: .long, help: "Number of section samples used to train the dictionary (default: 4000).")
    var samples = 4_000

    @Flag(name: .long, help: "Run SQLite VACUUM after recompression to reclaim freed pages on disk.")
    var vacuum = false

    func run() throws {
        let store = try CorpusStore(path: db ?? CorpusPaths.defaultDatabasePath(), options: .readWrite)
        defer { store.close() }
        let report = try store.recompressSectionsWithTrainedDictionary(
            sampleLimit: samples,
            dictBytes: dictBytes
        )
        if vacuum { try store.connection.execute("VACUUM") }
        let savedPct =
            report.bytesBefore > 0
            ? Int(((1.0 - Double(report.bytesAfter) / Double(report.bytesBefore)) * 1000.0).rounded()) : 0
        print(
            "Optimized document_sections: rows=\(report.rowsProcessed), dict=\(report.dictBytes)B (id=\(report.dictID)), bytes=\(report.bytesBefore)->\(report.bytesAfter) (\(savedPct / 10).\(savedPct % 10)% smaller)"
        )
    }
}
