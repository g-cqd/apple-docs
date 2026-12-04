import AppleDocsCore
import AppleDocsSetup
import AppleDocsStorage
import Crypto
import Foundation

/// SQLite indexing, DMG download, and file-discovery helpers for ``DarwinAppleFontsSync``.
extension DarwinAppleFontsSync {
    static func defaultDownload(url: String, destination: String) async throws -> Bool {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: destination),
            let size = attrs[.size] as? NSNumber, size.int64Value > 0
        {
            return false
        }
        let tmp = "\(destination).\(ProcessInfo.processInfo.processIdentifier).tmp"
        defer { try? fm.removeItem(atPath: tmp) }
        _ = try await ScrubbedSubprocess.runChecked(
            executable: "/usr/bin/curl",
            arguments: ["-fsSL", "--retry", "3", "--max-time", "300", "-o", tmp, url],
            toolLabel: "curl"
        )
        if fm.fileExists(atPath: destination) { try fm.removeItem(atPath: destination) }
        try fm.moveItem(atPath: tmp, toPath: destination)
        return true
    }

    static func indexExtractedFonts(
        in extractedRoot: String,
        on connection: SQLiteConnection
    ) throws -> (files: Int, variable: Int) {
        let discovered = walkFiles(in: extractedRoot, extensions: fontExtensions).sorted()
        var filesCount = 0
        var variableCount = 0
        try connection.transaction {
            for path in discovered {
                let url = URL(fileURLWithPath: path)
                let fileName = url.lastPathComponent
                let parentSlug = url.deletingLastPathComponent().lastPathComponent.lowercased()
                let family =
                    families.first { $0.id == parentSlug }
                    ?? families.first { $0.matches(fileName: fileName) }
                guard let family else { continue }
                let meta = SFNTFontMetadata.inspect(fileAtPath: path)
                guard meta.isValidSFNT else { continue }
                try upsertFontFile(url: url, family: family, meta: meta, on: connection)
                filesCount += 1
                if meta.isVariable { variableCount += 1 }
            }
        }
        return (filesCount, variableCount)
    }

    private static func upsertFontFile(
        url: URL,
        family: FamilySpec,
        meta: SFNTFontMetadata,
        on connection: SQLiteConnection
    ) throws {
        let fileName = url.lastPathComponent
        let parsed = SFNTFontMetadata.parseAppleFilename(fileName)
        let data = try BoundedFileReader.readData(at: url, maxBytes: 64 * 1_048_576)
        let hashHex = sha256Hex(Data("\(family.id):\(fileName)".utf8))
        let id = String(hashHex.unicodeScalars.prefix(24))
        let styleName: String? = parsed.italic ? "\(parsed.weight ?? "Regular") Italic" : parsed.weight
        let axesJSON = meta.axes.isEmpty ? nil : encodeAxesJSON(meta.axes)
        try connection.execute(
            """
            INSERT INTO apple_font_files (
                id, family_id, file_name, file_path, style_name, weight, variant, italic,
                format, source, is_variable, axes_json, sha256, size
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'remote', ?, ?, ?, ?)
            ON CONFLICT(family_id, file_name) DO UPDATE SET
                id = excluded.id,
                file_path = excluded.file_path,
                style_name = excluded.style_name,
                weight = excluded.weight,
                variant = excluded.variant,
                italic = excluded.italic,
                format = excluded.format,
                source = 'remote',
                is_variable = excluded.is_variable,
                axes_json = excluded.axes_json,
                sha256 = excluded.sha256,
                size = excluded.size,
                updated_at = datetime('now')
            """,
            bindings: [
                .text(id), .text(family.id), .text(fileName), .text(url.path),
                .optionalText(styleName), .optionalText(parsed.weight), .optionalText(parsed.variant),
                .integer(parsed.italic ? 1 : 0), .text(url.pathExtension.lowercased()),
                .integer(meta.isVariable ? 1 : 0), .optionalText(axesJSON),
                .text(sha256Hex(data)), .integer(Int64(data.count))
            ]
        )
    }

    static func upsertFamily(
        _ family: FamilySpec,
        sha256: String?,
        size: Int64?,
        status: String,
        on connection: SQLiteConnection
    ) throws {
        try connection.execute(
            """
            INSERT INTO apple_font_families (id, display_name, source_url, source_sha256, source_size, category, status)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                display_name = excluded.display_name,
                source_url = excluded.source_url,
                source_sha256 = COALESCE(excluded.source_sha256, apple_font_families.source_sha256),
                source_size = COALESCE(excluded.source_size, apple_font_families.source_size),
                category = excluded.category,
                status = excluded.status,
                updated_at = datetime('now')
            """,
            bindings: [
                .text(family.id), .text(family.displayName), .text(family.sourceURL),
                .optionalText(sha256), size.map(SQLiteValue.integer) ?? .null,
                .text(family.category), .text(status)
            ]
        )
    }

    static func walkFiles(in root: String, extensions: Set<String>) -> [String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: root) else { return [] }
        var out: [String] = []
        while let relative = enumerator.nextObject() as? String {
            if relative.contains("__MACOSX") { continue }
            let ext = URL(fileURLWithPath: relative).pathExtension.lowercased()
            guard extensions.contains(ext) else { continue }
            let full = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(relative).path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue { out.append(full) }
        }
        return out
    }

    private static func encodeAxesJSON(_ axes: [SFNTFontMetadata.Axis]) -> String {
        let parts = axes.map {
            "{\"tag\":\"\($0.tag)\",\"min\":\($0.minValue),\"default\":\($0.defaultValue),\"max\":\($0.maxValue)}"
        }
        return "[\(parts.joined(separator: ","))]"
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { byte in
                let s = String(byte, radix: 16)
                return s.count == 1 ? "0" + s : s
            }
            .joined()
    }
}
