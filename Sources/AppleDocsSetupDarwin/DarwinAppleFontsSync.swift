import AppleDocsSetup
public import AppleDocsStorage
import Foundation

/// Native Swift Apple Fonts catalog synchronizer: downloads the 8 official Apple typography DMGs
/// (`SF Pro`, `SF Compact`, `SF Mono`, `New York`, `SF Arabic`, `SF Armenian`, `SF Georgian`, `SF Hebrew`),
/// mounts each DMG read-only via `hdiutil -plist`, expands `.pkg` payloads via `pkgutil --expand-full`
/// (zero installer scripts run), inspects every extracted font with ``SFNTFontMetadata``, and indexes
/// portable rows into `apple_font_families` and `apple_font_files` (matching Bun's `syncAppleFonts`).
public enum DarwinAppleFontsSync: Sendable {
    /// Static descriptor for one official Apple font family.
    public struct FamilySpec: Sendable, Hashable {
        public let id: String
        public let displayName: String
        public let category: String
        public let sourceURL: String
        public let filenamePrefixes: [String]

        public init(
            id: String,
            displayName: String,
            category: String,
            sourceURL: String,
            filenamePrefixes: [String]
        ) {
            self.id = id
            self.displayName = displayName
            self.category = category
            self.sourceURL = sourceURL
            self.filenamePrefixes = filenamePrefixes
        }

        /// Returns `true` when `fileName` belongs to this Apple font family.
        public func matches(fileName: String) -> Bool {
            let lower = fileName.lowercased()
            return filenamePrefixes.contains { lower.hasPrefix($0) }
        }
    }

    /// Summary of a completed Apple Fonts synchronization pass.
    public struct SyncReport: Sendable, Equatable {
        public let families: Int
        public let downloaded: Int
        public let extracted: Int
        public let indexedFiles: Int
        public let variableFiles: Int
        public let failures: [String]

        public init(
            families: Int,
            downloaded: Int,
            extracted: Int,
            indexedFiles: Int,
            variableFiles: Int,
            failures: [String]
        ) {
            self.families = families
            self.downloaded = downloaded
            self.extracted = extracted
            self.indexedFiles = indexedFiles
            self.variableFiles = variableFiles
            self.failures = failures
        }
    }

    /// Official Apple font families (identical catalog to Bun's `APPLE_FONT_FAMILIES`).
    // @dl:disable -- declarative Apple font family catalog
    public static let families: [FamilySpec] = [
        FamilySpec(
            id: "sf-pro",
            displayName: "SF Pro",
            category: "sans-serif",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/SF-Pro.dmg",
            filenamePrefixes: ["sf-pro-", "sf-pro.", "sfns"]
        ),
        FamilySpec(
            id: "sf-compact",
            displayName: "SF Compact",
            category: "sans-serif",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/SF-Compact.dmg",
            filenamePrefixes: ["sf-compact-", "sf-compact.", "sfcompact"]
        ),
        FamilySpec(
            id: "sf-mono",
            displayName: "SF Mono",
            category: "monospace",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/SF-Mono.dmg",
            filenamePrefixes: ["sf-mono-", "sf-mono.", "sfnsmono"]
        ),
        FamilySpec(
            id: "new-york",
            displayName: "New York",
            category: "serif",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/NY.dmg",
            filenamePrefixes: ["newyork"]
        ),
        FamilySpec(
            id: "sf-arabic",
            displayName: "SF Arabic",
            category: "sans-serif",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/SF-Arabic.dmg",
            filenamePrefixes: ["sf-arabic-", "sf-arabic.", "sfarabic"]
        ),
        FamilySpec(
            id: "sf-armenian",
            displayName: "SF Armenian",
            category: "sans-serif",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/SF-Armenian.dmg",
            filenamePrefixes: ["sf-armenian-", "sf-armenian.", "sfarmenian"]
        ),
        FamilySpec(
            id: "sf-georgian",
            displayName: "SF Georgian",
            category: "sans-serif",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/SF-Georgian.dmg",
            filenamePrefixes: ["sf-georgian-", "sf-georgian.", "sfgeorgian"]
        ),
        FamilySpec(
            id: "sf-hebrew",
            displayName: "SF Hebrew",
            category: "sans-serif",
            sourceURL: "https://devimages-cdn.apple.com/design/resources/download/SF-Hebrew.dmg",
            filenamePrefixes: ["sf-hebrew-", "sf-hebrew.", "sfhebrew"]
        )
    ]
    // @dl:enable

    static let fontExtensions: Set<String> = ["ttf", "otf", "ttc", "dfont"]

    /// Downloads (when `downloadDMGs == true`) and extracts Apple font DMGs on macOS, then indexes
    /// every portable font file under `<resourcesDirectory>/fonts/extracted/` into `store`.
    public static func sync(
        into store: CorpusStore,
        resourcesDirectory: String,
        downloadDMGs: Bool = true,
        download: (@Sendable (_ url: String, _ destination: String) async throws -> Bool)? = nil
    ) async throws -> SyncReport {
        let fm = FileManager.default
        let fontsRoot = URL(fileURLWithPath: resourcesDirectory, isDirectory: true)
            .appendingPathComponent("fonts", isDirectory: true)
        let originalsDir = fontsRoot.appendingPathComponent("original", isDirectory: true)
        let extractedDir = fontsRoot.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: originalsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: extractedDir, withIntermediateDirectories: true)

        for family in families {
            try upsertFamily(family, sha256: nil, size: nil, status: "available", on: store.connection)
        }

        var downloadedCount = 0
        var extractedCount = 0
        var failures: [String] = []
        if downloadDMGs {
            let downloader = download ?? defaultDownload
            for family in families {
                do {
                    let dmgPath = originalsDir.appendingPathComponent("\(family.id).dmg").path
                    if try await downloader(family.sourceURL, dmgPath) { downloadedCount += 1 }
                    let dmgHash = try SnapshotVerifier.sha256Hex(fileAtPath: dmgPath)
                    let dmgAttrs = try FileManager.default.attributesOfItem(atPath: dmgPath)
                    let dmgSize = (dmgAttrs[.size] as? NSNumber)?.int64Value ?? 0
                    let familyDir = extractedDir.appendingPathComponent(family.id, isDirectory: true).path
                    let files = try await extractDMGFonts(dmgPath: dmgPath, into: familyDir)
                    extractedCount += files.count
                    try upsertFamily(
                        family,
                        sha256: dmgHash,
                        size: dmgSize,
                        status: "downloaded",
                        on: store.connection
                    )
                } catch {
                    failures.append("\(family.displayName): \(error)")
                }
            }
        }

        let indexed = try indexExtractedFonts(in: extractedDir.path, on: store.connection)
        return SyncReport(
            families: families.count,
            downloaded: downloadedCount,
            extracted: extractedCount,
            indexedFiles: indexed.files,
            variableFiles: indexed.variable,
            failures: failures
        )
    }

    /// Mounts `dmgPath` read-only via `hdiutil -plist`, expands any `.pkg` inside it via `pkgutil`,
    /// and copies all discovered `.ttf`/`.otf`/`.ttc`/`.dfont` files deterministically into `destinationDir`.
    public static func extractDMGFonts(dmgPath: String, into destinationDir: String) async throws -> [String] {
        try FileManager.default.createDirectory(atPath: destinationDir, withIntermediateDirectories: true)
        return try await SetupScratchDirectory.withDirectory(prefix: "apple-docs-font-pkg") {
            scratch throws(SetupError) in
            do {
                return try await DarwinDiskImageAdapter.withMountedDMGVolumes(dmgPath: dmgPath) { mounts in
                    for (mountIdx, mp) in mounts.enumerated() {
                        for (pkgIdx, pkg) in walkFiles(in: mp, extensions: ["pkg"]).enumerated() {
                            let out = scratch.appendingPathComponent("pkg-\(mountIdx)-\(pkgIdx)").path
                            try? await DarwinDiskImageAdapter.expandPackage(pkgPath: pkg, into: out)
                        }
                    }
                    let discovered = (mounts + [scratch.path])
                        .flatMap { walkFiles(in: $0, extensions: fontExtensions) }
                        .sorted {
                            URL(fileURLWithPath: $0).lastPathComponent < URL(fileURLWithPath: $1).lastPathComponent
                        }
                    let fileManager = FileManager.default
                    var copied: [String] = []
                    var seenNames: Set<String> = []
                    for src in discovered {
                        let name = URL(fileURLWithPath: src).lastPathComponent
                        guard seenNames.insert(name).inserted else { continue }
                        let dst = URL(fileURLWithPath: destinationDir, isDirectory: true).appendingPathComponent(name)
                        if fileManager.fileExists(atPath: dst.path) { try? fileManager.removeItem(at: dst) }
                        try fileManager.copyItem(atPath: src, toPath: dst.path)
                        copied.append(dst.path)
                    }
                    return copied
                }
            } catch let error as SetupError {
                throw error
            } catch {
                throw .ioFailure("DMG font extraction failed for \(dmgPath): \(error)")
            }
        }
    }
}
