import Foundation
import HTTPDeflate
import HTTPZstd

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// A private staging directory next to the final output that becomes the output in one rename.
///
/// Files are written into `.<name>.staging-<uuid>` (nothing reads the staging tree), then ``commit()``
/// publishes it: on Darwin by exchanging the two directories in one `renamex_np(RENAME_SWAP)` call, so
/// readers of `outputDirectory` see either the complete old site or the complete new one; elsewhere by
/// renaming the previous export aside and staging into place (a brief window where the path is absent).
/// The old tree is deleted only after the new one is in place. A non-empty `outputDirectory` without the
/// export marker is never replaced.
struct StaticSiteOutput: Sendable {
    let final: URL
    let staging: URL
    /// Rewrites root-relative links in written HTML under the site's base path.
    let site: WebSiteConfiguration
    /// When `true`, writes `.zst` and `.gz` precompressed sidecars beside compressible files >= 512 bytes.
    let precompress: Bool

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
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: final.path, isDirectory: &isDirectory) {
            let contents = (try? fm.contentsOfDirectory(atPath: final.path)) ?? []
            guard isDirectory.boolValue, contents.isEmpty || contents.contains(markerFileName) else {
                throw .unsafeOutputDirectory(final.path)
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
    }

    /// Writes `bytes` at `relativePath` (validated: no absolute paths, no `.`/`..` segments) inside staging.
    func write(_ bytes: some Sequence<UInt8>, to relativePath: String) throws(StaticSiteBuilder.BuildError) {
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativePath.hasPrefix("/"), !segments.isEmpty,
            segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") })
        else { throw .unsafePath(relativePath) }
        let url = staging.appendingPathComponent(relativePath)
        let buffer = Array(bytes)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(buffer).write(to: url)
            if precompress, buffer.count >= 512,
                Self.compressibleExtensions.contains(url.pathExtension.lowercased())
            {
                try writeSidecars(for: buffer, nextTo: url)
            }
        } catch {
            throw .io("\(relativePath): \(error.localizedDescription)")
        }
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
