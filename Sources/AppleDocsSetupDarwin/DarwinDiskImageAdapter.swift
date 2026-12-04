public import AppleDocsSetup
import Foundation

/// Safe wrapper around macOS-only `hdiutil` and `pkgutil` for Apple Font DMG/PKG extraction.
///
/// Always passes argv arrays via ``ScrubbedSubprocess`` (zero shell interpolation), attaches DMGs
/// read-only with `-plist` (no forced `-mountpoint`, so multi-volume / SLA-wrapped Apple DMGs
/// enumerate every mounted volume cleanly), and detaches every mounted volume on exit.
/// Compiles cleanly on Linux and fails with ``SetupError/unsupportedOnPlatform(feature:)``.
public enum DarwinDiskImageAdapter: Sendable {
    /// Lists payload files inside a macOS `.pkg` archive without executing installer scripts.
    public static func listPackagePayload(pkgPath: String) async throws(SetupError) -> [String] {
        #if os(macOS)
            let stdout = try await ScrubbedSubprocess.runChecked(
                executable: "/usr/sbin/pkgutil",
                arguments: ["--payload-files", pkgPath],
                toolLabel: "pkgutil"
            )
            return stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        #else
            _ = pkgPath
            throw .unsupportedOnPlatform(feature: "macOS .pkg inspection via pkgutil")
        #endif
    }

    /// Mounts a `.dmg` read-only (`-readonly -nobrowse -noautoopen -plist`), passes every mounted
    /// volume path to `body`, and guarantees all mounted volumes are detached on exit.
    public static func withMountedDMGVolumes<T: Sendable>(
        dmgPath: String,
        _ body: @Sendable ([String]) async throws -> T
    ) async throws -> T {
        #if os(macOS)
            let plistXML = try await ScrubbedSubprocess.runChecked(
                executable: "/usr/bin/hdiutil",
                arguments: ["attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", dmgPath],
                toolLabel: "hdiutil"
            )
            let mountPoints = parseMountPoints(fromPlistXML: plistXML)
            guard !mountPoints.isEmpty else {
                throw SetupError.ioFailure("hdiutil attached \(dmgPath) but no mount points were parsed")
            }
            do {
                let result = try await body(mountPoints)
                await detachAll(mountPoints, force: false)
                return result
            } catch {
                await detachAll(mountPoints, force: true)
                throw error
            }
        #else
            _ = (dmgPath, body)
            throw SetupError.unsupportedOnPlatform(feature: "macOS .dmg mounting via hdiutil")
        #endif
    }

    /// Backwards-compatible single-mountpoint convenience wrapper delegating to ``withMountedDMGVolumes``.
    public static func withMountedDMG<T: Sendable>(
        dmgPath: String,
        _ body: @Sendable (String) async throws -> T
    ) async throws -> T {
        try await withMountedDMGVolumes(dmgPath: dmgPath) { mounts in
            try await body(mounts[0])
        }
    }

    /// Expands a `.pkg` into `destinationDirectory` via `pkgutil --expand-full` without running installer scripts.
    public static func expandPackage(pkgPath: String, into destinationDirectory: String) async throws(SetupError) {
        #if os(macOS)
            _ = try await ScrubbedSubprocess.runChecked(
                executable: "/usr/sbin/pkgutil",
                arguments: ["--expand-full", pkgPath, destinationDirectory],
                toolLabel: "pkgutil"
            )
        #else
            _ = (pkgPath, destinationDirectory)
            throw .unsupportedOnPlatform(feature: "macOS .pkg expansion via pkgutil")
        #endif
    }

    /// Parses all `mount-point` values from `hdiutil attach -plist` output (handles leading SLA text before `<?xml`).
    public static func parseMountPoints(fromPlistXML xml: String) -> [String] {
        guard let xmlRange = xml.range(of: "<?xml") ?? xml.range(of: "<plist") else { return [] }
        let slice = Data(xml[xmlRange.lowerBound...].utf8)
        guard let raw = try? PropertyListSerialization.propertyList(from: slice, options: [], format: nil),
            let dict = raw as? [String: Any],
            let entities = dict["system-entities"] as? [[String: Any]]
        else { return [] }
        var seen: Set<String> = []
        var out: [String] = []
        for entity in entities {
            if let mp = entity["mount-point"] as? String, !mp.isEmpty, seen.insert(mp).inserted {
                out.append(mp)
            }
        }
        return out
    }

    #if os(macOS)
        private static func detachAll(_ mountPoints: [String], force: Bool) async {
            for mp in mountPoints {
                var args = ["detach", "-quiet"]
                if force { args.append("-force") }
                args.append(mp)
                _ = try? await ScrubbedSubprocess.run(executable: "/usr/bin/hdiutil", arguments: args)
            }
        }
    #endif
}
