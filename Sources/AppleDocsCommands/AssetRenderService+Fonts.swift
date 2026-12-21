import AppleDocsCore
public import AppleDocsSetup
import AppleDocsSetupDarwin
public import AppleDocsStorage
import Foundation

/// Relocatable font path resolution for ``AssetRenderService``.
///
/// Snapshot databases indexed on a CI runner or another host may store `apple_font_files.file_path`
/// either as a relative path (`fonts/extracted/<family>/<file>`) or as a build-host absolute path
/// (`/srv/apple-docs/resources/fonts/extracted/<family>/<file>`). Resolving relative to the active
/// `resourcesDirectory` (with path-containment validation via ``ArchiveSafetyValidator``) makes every
/// snapshot relocatable across macOS and Linux hosts without post-install SQL rewrites.
extension AssetRenderService {
    /// Reads the raw bytes and MIME type of an indexed Apple font file (`apple_font_files.id`).
    public static func readFontFile(
        fontID: String,
        resourcesDirectory: String? = nil,
        on connection: SQLiteConnection
    ) throws(SetupError) -> (bytes: [UInt8], mimeType: String) {
        let row: SQLiteRow?
        do {
            row = try connection.queryOne(
                "SELECT file_path, format, family_id, file_name FROM apple_font_files WHERE id = ? LIMIT 1",
                bindings: [.text(fontID)]
            )
        } catch {
            throw .ioFailure("Failed looking up Apple font '\(fontID)': \(error)")
        }
        guard let row, let storedPath = try? row.optionalText(at: 0) else {
            throw .ioFailure("Font file not found: \(fontID)")
        }
        let format = ((try? row.optionalText(at: 1)) ?? "").lowercased()
        guard
            let filePath = resolveFontFilePath(
                storedPath: storedPath,
                familyID: try? row.optionalText(at: 2),
                fileName: try? row.optionalText(at: 3),
                resourcesDirectory: resourcesDirectory
            )
        else {
            throw .pathEscapesRoot(path: storedPath)
        }
        let mimeType =
            switch format {
                case "ttf": "font/ttf"
                case "otf": "font/otf"
                case "woff2": "font/woff2"
                case "woff": "font/woff"
                default: "application/octet-stream"
            }
        do {
            let data = try BoundedFileReader.readData(atPath: filePath, maxBytes: 64 * 1_048_576)
            return (Array(data), mimeType)
        } catch {
            throw .ioFailure("Font file missing on disk: \(filePath)")
        }
    }

    /// Renders `text` with the Apple font identified by `fontID` in `apple_font_files`.
    public static func renderFontTextSVG(
        fontID: String,
        text: String,
        size: Double = 48,
        resourcesDirectory: String? = nil,
        on connection: SQLiteConnection
    ) async throws -> String {
        guard
            let row = try connection.queryOne(
                "SELECT file_path, family_id, file_name FROM apple_font_files WHERE id = ? LIMIT 1",
                bindings: [.text(fontID)]
            ),
            let storedPath = try row.optionalText(at: 0)
        else {
            throw SetupError.ioFailure("Unknown Apple font id '\(fontID)'.")
        }
        guard
            let filePath = resolveFontFilePath(
                storedPath: storedPath,
                familyID: try? row.optionalText(at: 1),
                fileName: try? row.optionalText(at: 2),
                resourcesDirectory: resourcesDirectory
            )
        else {
            throw SetupError.pathEscapesRoot(path: storedPath)
        }
        #if os(macOS)
            return try DarwinFontRenderer.renderSVG(fontFilePath: filePath, text: text, pointSize: size)
        #else
            let outcome = try await ScrubbedSubprocess.run(
                executable: "hb-view",
                arguments: hbViewArguments(fontFilePath: filePath, text: text, size: size)
            )
            guard outcome.exitCode == 0 else {
                throw SetupError.commandFailed(tool: "hb-view", exitCode: outcome.exitCode, stderr: outcome.stderr)
            }
            return outcome.stdout
        #endif
    }

    /// Builds hardened argv for `hb-view`, binding untrusted `text` via `--text=...` and separating
    /// positional `fontFilePath` with `--` so user input such as `--output-file=/tmp/x` or
    /// `--text-file=/etc/passwd` can never be parsed as a GLib option (CWE-88).
    public static func hbViewArguments(fontFilePath: String, text: String, size: Double) -> [String] {
        let clamped = Int(max(8, min(size, 512)).rounded())
        let safeText = String(text.filter { $0 != "\0" }.prefix(256))
        return [
            "--output-format=svg",
            "--font-size=\(clamped)",
            "--text=\(safeText)",
            "--",
            fontFilePath
        ]
    }

    /// Resolves a stored `apple_font_files.file_path` (plus fallback `family_id`/`file_name`) to an
    /// existing font file on disk, preferring `resourcesDirectory` when relocated.
    ///
    /// When `resourcesDirectory` is supplied, fails closed (`nil`) if no contained candidate resolves
    /// inside `resourcesDirectory` (CWE-22), preventing a hostile snapshot from pointing `file_path` at
    /// arbitrary host paths.
    public static func resolveFontFilePath(
        storedPath: String,
        familyID: String? = nil,
        fileName: String? = nil,
        resourcesDirectory: String? = nil
    ) -> String? {
        let fm = FileManager.default
        if let resourcesDir = resourcesDirectory, !resourcesDir.isEmpty {
            // If `storedPath` is already an absolute path inside `resourcesDir`, verify strict
            // canonical containment (resolving symlinks) before accepting it (CWE-22).
            if storedPath.hasPrefix("/") {
                let rootPath = URL(fileURLWithPath: resourcesDir)
                    .resolvingSymlinksInPath()
                    .standardizedFileURL.path
                let candidatePath = URL(fileURLWithPath: storedPath)
                    .resolvingSymlinksInPath()
                    .standardizedFileURL.path
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                if candidatePath.hasPrefix(prefix), fm.fileExists(atPath: candidatePath) {
                    return candidatePath
                }
            }
            for relative in candidateFontRelatives(
                storedPath: storedPath,
                familyID: familyID,
                fileName: fileName
            ) {
                if let resolved = try? ArchiveSafetyValidator.resolveContainedPath(
                    relative: relative,
                    insideRoot: resourcesDir
                ), fm.fileExists(atPath: resolved) {
                    return resolved
                }
            }
            return nil
        }
        return storedPath
    }

    private static func candidateFontRelatives(
        storedPath: String,
        familyID: String?,
        fileName: String?
    ) -> [String] {
        var candidates: [String] = []
        if !storedPath.isEmpty, !storedPath.hasPrefix("/") {
            candidates.append(storedPath)
        }
        if let markerRange = storedPath.range(of: "/resources/fonts/") {
            candidates.append("fonts/" + String(storedPath[markerRange.upperBound...]))
        } else if let markerRange = storedPath.range(of: "/fonts/extracted/") {
            candidates.append("fonts/extracted/" + String(storedPath[markerRange.upperBound...]))
        }
        if let familyID, !familyID.isEmpty, let fileName, !fileName.isEmpty {
            candidates.append("fonts/extracted/\(familyID)/\(fileName)")
        }
        return candidates
    }
}
