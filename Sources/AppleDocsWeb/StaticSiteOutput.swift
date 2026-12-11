import Crypto
import Foundation
import HTTPDeflate
import HTTPZstd
import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// A private staging directory next to the final output that becomes the output in one rename.
///
/// Caches created subdirectories across workers and, when rebuilding over an existing export,
/// hardlinks unchanged files together with their `.zst`/`.gz` precompressed sidecars directly from
/// the prior export (avoiding redundant Zstd/Gzip compression and disk writes while preserving
/// byte-for-byte parity).
final class StaticSiteOutput: Sendable {
    private struct State: Sendable {
        var createdDirectories: Set<String> = []
        var emittedHashes: [String: String] = [:]
    }

    let final: URL
    let staging: URL
    /// Rewrites root-relative links in written HTML under the site's base path.
    let site: WebSiteConfiguration
    /// When `true`, writes `.zst` and `.gz` precompressed sidecars beside compressible files >= 512 bytes.
    let precompress: Bool

    private let previousHashes: [String: String]
    private let state = Mutex(State())

    private static let compressibleExtensions: Set<String> = [
        "html", "css", "js", "json", "xml", "svg", "txt", "md"
    ]

    init(
        outputDirectory: String,
        markerFileName: String,
        site: WebSiteConfiguration,
        precompress: Bool = false
    ) throws(StaticSiteBuilder.BuildError) {
        let final = URL(fileURLWithPath: outputDirectory, isDirectory: true).standardizedFileURL
        let fm = FileManager.default
        guard final.path != "/", final.path != fm.homeDirectoryForCurrentUser.standardizedFileURL.path else {
            throw .unsafeOutputDirectory(final.path)
        }
        var priorHashes: [String: String] = [:]
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: final.path, isDirectory: &isDirectory) {
            let contents = (try? fm.contentsOfDirectory(atPath: final.path)) ?? []
            guard isDirectory.boolValue, contents.isEmpty || contents.contains(markerFileName) else {
                throw .unsafeOutputDirectory(final.path)
            }
            if contents.contains(markerFileName) {
                priorHashes = Self.loadPriorHashes(
                    markerPath: final.appendingPathComponent(markerFileName).path,
                    expectedPrecompress: precompress
                )
            }
        }
        let parent = final.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".\(final.lastPathComponent).staging-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw .io("cannot create staging directory: \(error.localizedDescription)")
        }
        self.final = final
        self.staging = staging
        self.site = site
        self.precompress = precompress
        self.previousHashes = priorHashes
    }

    /// Writes `bytes` at `relativePath` (validated: no absolute paths, no `.`/`..` segments) inside staging.
    func write(_ bytes: some Sequence<UInt8>, to relativePath: String) throws(StaticSiteBuilder.BuildError) {
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativePath.hasPrefix("/"), !segments.isEmpty,
            segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") })
        else { throw .unsafePath(relativePath) }

        let url = staging.appendingPathComponent(relativePath)
        let buffer = Array(bytes)
        let shouldCompress =
            precompress && buffer.count >= 512
            && Self.compressibleExtensions.contains(url.pathExtension.lowercased())
        let digestHex = Self.sha256Hex(buffer)

        do {
            try ensureParentDirectory(of: url)
            if previousHashes[relativePath] == digestHex,
                tryHardlinkUnchanged(relativePath: relativePath, destination: url, withSidecars: shouldCompress)
            {
                state.withLock { $0.emittedHashes[relativePath] = digestHex }
                return
            }
            try Data(buffer).write(to: url)
            if shouldCompress {
                try writeSidecars(for: buffer, nextTo: url)
            }
            state.withLock { $0.emittedHashes[relativePath] = digestHex }
        } catch {
            throw .io("\(relativePath): \(error.localizedDescription)")
        }
    }

    /// Persists the export marker along with deterministic `relativePath\tsha256` entries for incremental rebuilds.
    func writeMarkerManifest(to markerFileName: String) throws(StaticSiteBuilder.BuildError) {
        let snapshot = state.withLock { $0.emittedHashes }
        var manifest = "apple-docs static export\tprecompress=\(precompress ? 1 : 0)\n"
        manifest.reserveCapacity(64 + snapshot.count * 80)
        for (path, hash) in snapshot.sorted(by: { $0.key < $1.key }) {
            manifest += "\(path)\t\(hash)\n"
        }
        let url = staging.appendingPathComponent(markerFileName)
        do {
            try Data(manifest.utf8).write(to: url)
        } catch {
            throw .io("\(markerFileName): \(error.localizedDescription)")
        }
    }

    private func ensureParentDirectory(of url: URL) throws {
        let dirPath = url.deletingLastPathComponent().path
        if state.withLock({ $0.createdDirectories.contains(dirPath) }) { return }
        try state.withLock { current in
            guard !current.createdDirectories.contains(dirPath) else { return }
            try FileManager.default.createDirectory(
                atPath: dirPath,
                withIntermediateDirectories: true
            )
            current.createdDirectories.insert(dirPath)
        }
    }

    private func tryHardlinkUnchanged(
        relativePath: String,
        destination: URL,
        withSidecars: Bool
    ) -> Bool {
        let source = final.appendingPathComponent(relativePath)
        guard link(source.path, destination.path) == 0 else { return false }
        guard withSidecars else { return true }
        let fm = FileManager.default
        let zstSrc = source.path + ".zst"
        let gzSrc = source.path + ".gz"
        if fm.fileExists(atPath: zstSrc) {
            if link(zstSrc, destination.path + ".zst") != 0 {
                try? fm.removeItem(at: destination)
                return false
            }
        }
        if fm.fileExists(atPath: gzSrc) {
            if link(gzSrc, destination.path + ".gz") != 0 {
                try? fm.removeItem(at: destination)
                try? fm.removeItem(atPath: destination.path + ".zst")
                return false
            }
        }
        return true
    }

    private func writeSidecars(for plain: [UInt8], nextTo url: URL) throws {
        if let zstd = try? Zstd.compress(plain, level: 6), zstd.count < plain.count {
            try Data(zstd).write(to: URL(fileURLWithPath: url.path + ".zst"))
        }
        var gzipped: [UInt8] = []
        var deflator = GzipDeflator()
        deflator.pump(plain, appendingTo: &gzipped, flush: .finish)
        if !gzipped.isEmpty, gzipped.count < plain.count {
            try Data(gzipped).write(to: URL(fileURLWithPath: url.path + ".gz"))
        }
    }

    /// Writes a rendered page with its links rooted under the site's base path.
    func writeHTML(_ html: String, to relativePath: String) throws(StaticSiteBuilder.BuildError) {
        try write(Array(site.rooted(html).utf8), to: relativePath)
    }

    /// Swaps staging into place; the previous export (if any) is removed only after the swap succeeded.
    func commit() throws(StaticSiteBuilder.BuildError) {
        let fm = FileManager.default
        let parent = final.deletingLastPathComponent()
        defer { Self.syncDirectory(parent) }
        guard fm.fileExists(atPath: final.path) else {
            do { try fm.moveItem(at: staging, to: final) } catch {
                throw .io("cannot publish the export: \(error.localizedDescription)")
            }
            return
        }
        #if canImport(Darwin)
            if renamex_np(staging.path, final.path, UInt32(RENAME_SWAP)) == 0 {
                try? fm.removeItem(at: staging)  // now holds the previous export
                return
            }
        #endif
        let previous = parent.appendingPathComponent(".\(final.lastPathComponent).old-\(UUID().uuidString)")
        do {
            try fm.moveItem(at: final, to: previous)
            do {
                try fm.moveItem(at: staging, to: final)
            } catch {
                try? fm.moveItem(at: previous, to: final)
                throw error
            }
            try? fm.removeItem(at: previous)
        } catch {
            throw .io("cannot publish the export: \(error.localizedDescription)")
        }
    }

    /// Flushes `directory`'s entries (the renames) to stable storage.
    private static func syncDirectory(_ directory: URL) {
        let fd = open(directory.path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { _ = close(fd) }
        _ = fsync(fd)
    }

    /// Removes the staging tree (after a failed build).
    func discard() {
        try? FileManager.default.removeItem(at: staging)
    }
}

extension StaticSiteOutput {
    private static func sha256Hex(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: bytes)
            .compactMap { byte in
                byte < 16 ? "0\(String(byte, radix: 16))" : String(byte, radix: 16)
            }
            .joined()
    }

    private static func loadPriorHashes(markerPath: String, expectedPrecompress: Bool) -> [String: String] {
        guard let raw = try? String(contentsOfFile: markerPath, encoding: .utf8) else { return [:] }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
        guard let header = lines.first, header.contains("precompress=\(expectedPrecompress ? 1 : 0)") else {
            return [:]
        }
        var map: [String: String] = [:]
        map.reserveCapacity(lines.count)
        for line in lines.dropFirst() {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2 { map[String(parts[0])] = String(parts[1]) }
        }
        return map
    }
}
