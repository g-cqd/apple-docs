import AppleDocsSetup
public import AppleDocsStorage
import Foundation

/// Native Swift SF Symbols Unicode PUA codepoint stamper (Bun `codepoint-stamp.js` + `codepoint-dump.js`
/// parity). Uses `SF Symbols.app`'s bundled `SFSymbolsShared` + `CoreGlyphsLib` frameworks via a staged
/// version-adaptive `.swiftinterface` worker to decrypt `SFSymbolsFallback.otf`'s `syls`/`symp` tables
/// and stamp monolithic PUA scalars (`preferComposite: false`) onto every public row in `sf_symbols`.
public enum DarwinSFSymbolCodepointStamper: Sendable {
    public struct StampReport: Sendable, Equatable {
        public let requested: Int
        public let stamped: Int
        public let skipped: Int
        public let appPath: String?
        public let appMajorVersion: Int?
    }

    struct AppLayout: Sendable {
        let appPath: String
        let fontPath: String
        let metadataDir: String
        let sharedFrameworkDir: String
        let sharedBinary: String
        let glyphsLibFrameworkDir: String
        let glyphsBinary: String
        let majorVersion: Int
    }

    private static let metadataDir =
        "/System/Library/PrivateFrameworks/SFSymbols.framework/Resources/metadata"

    /// Stamps Unicode PUA codepoints onto public `sf_symbols` rows that lack one (or all rows when `force == true`).
    public static func stamp(
        into store: CorpusStore,
        appPath: String? = nil,
        force: Bool = false
    ) async throws -> StampReport {
        #if os(macOS)
            guard let layout = resolveLayout(explicitAppPath: appPath) else {
                return StampReport(requested: 0, stamped: 0, skipped: 0, appPath: nil, appMajorVersion: nil)
            }
            let sql =
                force
                ? "SELECT name FROM sf_symbols WHERE scope = 'public' ORDER BY COALESCE(order_index, 999999), name"
                : "SELECT name FROM sf_symbols WHERE scope = 'public' AND codepoint IS NULL ORDER BY COALESCE(order_index, 999999), name"
            let names = try store.connection.query(sql).map { try $0.text(at: 0) }
                .filter { $0 != "symbols" && $0 != "year_to_release" }
            guard !names.isEmpty else {
                return StampReport(
                    requested: 0,
                    stamped: 0,
                    skipped: 0,
                    appPath: layout.appPath,
                    appMajorVersion: layout.majorVersion
                )
            }

            let resolved = try await runCodepointWorker(names: names, layout: layout)
            var stamped = 0
            var skipped = 0
            try store.connection.transaction {
                for name in names {
                    if let cp = resolved[name], isPrivateUseCodepoint(cp) {
                        try store.connection.execute(
                            "UPDATE sf_symbols SET codepoint = ?, updated_at = datetime('now') WHERE scope = 'public' AND name = ?",
                            bindings: [.integer(Int64(cp)), .text(name)]
                        )
                        stamped += 1
                    } else {
                        skipped += 1
                    }
                }
            }
            return StampReport(
                requested: names.count,
                stamped: stamped,
                skipped: skipped,
                appPath: layout.appPath,
                appMajorVersion: layout.majorVersion
            )
        #else
            _ = (store, appPath, force)
            throw SetupError.unsupportedOnPlatform(feature: "SF Symbols codepoint stamping")
        #endif
    }

    static func isPrivateUseCodepoint(_ cp: UInt32) -> Bool {
        (cp >= 0xE000 && cp <= 0xF8FF)
            || (cp >= 0xF0000 && cp <= 0xFFFFD)
            || (cp >= 0x100000 && cp <= 0x10FFFD)
    }

    #if os(macOS)
        static func resolveLayout(explicitAppPath: String?) -> AppLayout? {
            let fm = FileManager.default
            var candidates: [String] = []
            if let explicitAppPath { candidates.append(explicitAppPath) }
            candidates.append(contentsOf: DarwinAssetLocator.sfSymbolsAppCandidates)
            for app in candidates {
                let fontPath = "\(app)/Contents/Resources/Fonts/SFSymbolsFallback.otf"
                let sharedDir = "\(app)/Contents/Frameworks"
                let sharedFW = "\(sharedDir)/SFSymbolsShared.framework"
                let sharedBin =
                    ["\(sharedFW)/Versions/A/SFSymbolsShared", "\(sharedFW)/SFSymbolsShared"]
                    .first { fm.fileExists(atPath: $0) }
                let glyphsDir =
                    ["\(sharedFW)/Versions/A/Frameworks", "\(sharedFW)/Frameworks", sharedDir]
                    .first { fm.fileExists(atPath: "\($0)/CoreGlyphsLib.framework") }
                let glyphsBin = glyphsDir.flatMap { dir in
                    [
                        "\(dir)/CoreGlyphsLib.framework/Versions/A/CoreGlyphsLib",
                        "\(dir)/CoreGlyphsLib.framework/CoreGlyphsLib"
                    ]
                    .first { fm.fileExists(atPath: $0) }
                }
                guard let sharedBin, let glyphsDir, let glyphsBin,
                    fm.fileExists(atPath: fontPath), fm.fileExists(atPath: metadataDir)
                else { continue }
                return AppLayout(
                    appPath: app,
                    fontPath: fontPath,
                    metadataDir: metadataDir,
                    sharedFrameworkDir: sharedDir,
                    sharedBinary: sharedBin,
                    glyphsLibFrameworkDir: glyphsDir,
                    glyphsBinary: glyphsBin,
                    majorVersion: readMajorVersion(appPath: app) ?? 27
                )
            }
            return nil
        }

        private static func resolveSwiftBinary() -> String {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["-f", "swift"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    let path = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !path.isEmpty, FileManager.default.fileExists(atPath: path) { return path }
                }
            }
            return "/usr/bin/swift"
        }

        private static func readMajorVersion(appPath: String) -> Int? {
            let url = URL(fileURLWithPath: "\(appPath)/Contents/Info.plist")
            guard let data = try? Data(contentsOf: url),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let ver = plist["CFBundleShortVersionString"] as? String,
                let first = ver.split(separator: ".").first,
                let major = Int(first), major > 0
            else { return nil }
            return major
        }

        private static func runCodepointWorker(names: [String], layout: AppLayout) async throws -> [String: UInt32] {
            try await SetupScratchDirectory.withDirectory(prefix: "apple-docs-cp") { stage throws(SetupError) in
                do {
                    try stageInterfaces(in: stage, layout: layout)
                    let namesFile = stage.appendingPathComponent("names.txt")
                    try Data((names.joined(separator: "\n") + "\n").utf8).write(to: namesFile)
                    let outFile = stage.appendingPathComponent("out.tsv")
                    let scriptURL = stage.appendingPathComponent("worker.swift")
                    try Data(workerScript(major: layout.majorVersion).utf8).write(to: scriptURL)

                    let swiftBin = resolveSwiftBinary()
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: swiftBin)
                    process.arguments = [
                        "-I", stage.path, "-F", stage.path,
                        "-framework", "SFSymbolsShared", "-framework", "CoreGlyphsLib",
                        scriptURL.path, layout.fontPath, layout.metadataDir, namesFile.path, outFile.path
                    ]
                    var env: [String: String] = [
                        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                        "DYLD_FRAMEWORK_PATH": [layout.glyphsLibFrameworkDir, layout.sharedFrameworkDir]
                            .joined(separator: ":"),
                        "HOME": NSHomeDirectory()
                    ]
                    if let sdk = ProcessInfo.processInfo.environment["SDKROOT"] { env["SDKROOT"] = sdk }
                    if let dev = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] { env["DEVELOPER_DIR"] = dev }
                    process.environment = env
                    let stderrPipe = Pipe()
                    process.standardError = stderrPipe
                    try process.run()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        let errStr = String(
                            decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(),
                            as: UTF8.self
                        )
                        throw SetupError.ioFailure(
                            "swift codepoint worker exited \(process.terminationStatus): \(errStr)"
                        )
                    }
                    let raw = try String(contentsOf: outFile, encoding: .utf8)
                    var map: [String: UInt32] = [:]
                    map.reserveCapacity(names.count)
                    for line in raw.split(separator: "\n") {
                        let parts = line.split(separator: "\t", maxSplits: 1)
                        if parts.count == 2, let cp = UInt32(parts[1]) { map[String(parts[0])] = cp }
                    }
                    return map
                } catch let error as SetupError {
                    throw error
                } catch {
                    throw .ioFailure("SF Symbols codepoint worker failed: \(error)")
                }
            }
        }
    #endif
}
