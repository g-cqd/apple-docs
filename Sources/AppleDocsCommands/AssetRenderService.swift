public import AppleDocsSetup
import AppleDocsSetupDarwin
public import AppleDocsStorage
import Foundation

/// Cross-platform SF Symbols & Apple Font rendering service powering `render_sf_symbol` and
/// `render_font_text` across MCP and CLI.
///
/// - `renderSFSymbolSVG`: reads pre-rendered symbol SVGs from `<resources>/symbols/<scope>/<name>.svg`
///   with strict path-containment validation (`ArchiveSafetyValidator`), recoloring `fill` and
///   sizing `width`/`height` cleanly on both macOS and Linux.
/// - `renderFontTextSVG`: resolves `fontId` in `apple_font_files`, verifies path containment, and
///   renders via CoreText (`DarwinFontRenderer`) on macOS or `hb-view` (`ScrubbedSubprocess`) on Linux.
public enum AssetRenderService: Sendable {
    /// Canonical SF Symbol weights supported by CoreGlyphs pre-rendered snapshots (Bun parity).
    public static let symbolWeights: Set<String> = [
        "ultralight", "thin", "light", "regular", "medium", "semibold", "bold", "heavy", "black"
    ]

    /// Canonical SF Symbol scales supported by CoreGlyphs pre-rendered snapshots (Bun parity).
    public static let symbolScales: Set<String> = ["small", "medium", "large"]

    /// Normalizes a requested SF Symbol weight to a known weight (defaulting to `"regular"`).
    public static func normalizeWeight(_ raw: String?) -> String {
        let lower = raw?.lowercased() ?? ""
        return symbolWeights.contains(lower) ? lower : "regular"
    }

    /// Normalizes a requested SF Symbol scale to a known scale (defaulting to `"medium"`).
    public static func normalizeScale(_ raw: String?) -> String {
        let lower = raw?.lowercased() ?? ""
        return symbolScales.contains(lower) ? lower : "medium"
    }

    /// Renders an SF Symbol SVG from `<resourcesDir>/symbols/<scope>/[<weight>-<scale>/]<name>.svg`
    /// with validated color, background, weight, scale, and square pixel size.
    public static func renderSFSymbolSVG(
        name: String,
        scope: String = "public",
        size: Int = 128,
        weight: String = "regular",
        scale: String = "medium",
        color: String = "currentColor",
        background: String = "transparent",
        resourcesDirectory: String
    ) throws(SetupError) -> String {
        let validScope = (scope == "private") ? "private" : "public"
        guard isValidSymbolName(name) else {
            throw .unsafeArchiveMember(path: name, reason: "invalid SF Symbol identifier")
        }
        let clampedSize = max(8, min(size, 1_024))
        let safeWeight = normalizeWeight(weight)
        let safeScale = normalizeScale(scale)
        let safeColor = sanitizeColor(color) ?? "currentColor"
        let safeBg = sanitizeColor(background) ?? "transparent"

        let symbolsRoot = URL(fileURLWithPath: resourcesDirectory, isDirectory: true)
            .appendingPathComponent("symbols", isDirectory: true)
            .path
        let candidateRelatives: [String] =
            if safeWeight == "regular" && safeScale == "medium" {
                ["\(validScope)/\(name).svg", "\(validScope)/regular-medium/\(name).svg"]
            } else {
                ["\(validScope)/\(safeWeight)-\(safeScale)/\(name).svg", "\(validScope)/\(name).svg"]
            }
        var rawSVG: String?
        for relative in candidateRelatives {
            let filePath = try ArchiveSafetyValidator.resolveContainedPath(
                relative: relative,
                insideRoot: symbolsRoot
            )
            if let loaded = try? String(contentsOfFile: filePath, encoding: .utf8) {
                rawSVG = loaded
                break
            }
        }
        guard let rawSVG else {
            throw .ioFailure("Pre-rendered SVG not found for symbol '\(name)' (\(validScope)).")
        }
        return styleSVG(rawSVG, size: clampedSize, color: safeColor, background: safeBg)
    }

    /// Reads the raw bytes and MIME type of an indexed Apple font file (`apple_font_files.id`).
    public static func readFontFile(
        fontID: String,
        on connection: SQLiteConnection
    ) throws(SetupError) -> (bytes: [UInt8], mimeType: String) {
        let row: SQLiteRow?
        do {
            row = try connection.queryOne(
                "SELECT file_path, format FROM apple_font_files WHERE id = ? LIMIT 1",
                bindings: [.text(fontID)]
            )
        } catch {
            throw .ioFailure("Failed looking up Apple font '\(fontID)': \(error)")
        }
        guard let row, let filePath = try? row.optionalText(at: 0) else {
            throw .ioFailure("Font file not found: \(fontID)")
        }
        let format = ((try? row.optionalText(at: 1)) ?? "").lowercased()
        let mimeType =
            switch format {
                case "ttf": "font/ttf"
                case "otf": "font/otf"
                case "woff2": "font/woff2"
                case "woff": "font/woff"
                default: "application/octet-stream"
            }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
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
        on connection: SQLiteConnection
    ) async throws -> String {
        guard
            let row = try connection.queryOne(
                "SELECT file_path FROM apple_font_files WHERE id = ? LIMIT 1",
                bindings: [.text(fontID)]
            ),
            let filePath = try row.optionalText(at: 0)
        else {
            throw SetupError.ioFailure("Unknown Apple font id '\(fontID)'.")
        }
        #if os(macOS)
            return try DarwinFontRenderer.renderSVG(fontFilePath: filePath, text: text, pointSize: size)
        #else
            let clamped = Int(max(8, min(size, 512)).rounded())
            let safeText = String(text.prefix(256))
            let outcome = try await ScrubbedSubprocess.run(
                executable: "hb-view",
                arguments: ["--output-format=svg", "--font-size=\(clamped)", filePath, safeText]
            )
            guard outcome.exitCode == 0 else {
                throw SetupError.commandFailed(tool: "hb-view", exitCode: outcome.exitCode, stderr: outcome.stderr)
            }
            return outcome.stdout
        #endif
    }

    /// Validates an SF Symbol name (alphanumeric, `.`, `_`, `-` only; no path separators).
    public static func isValidSymbolName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, !name.hasPrefix("."), !name.contains("..") else {
            return false
        }
        return name.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || b == 0x2E || b == 0x5F || b == 0x2D
        }
    }

    /// Allows `"currentColor"`, `"transparent"`, or `#RGB` / `#RRGGBB` / `#RRGGBBAA` hex colors only.
    public static func sanitizeColor(_ raw: String) -> String? {
        if raw == "currentColor" || raw == "transparent" { return raw }
        guard raw.hasPrefix("#") else { return nil }
        let hex = raw.dropFirst()
        guard hex.count == 3 || hex.count == 6 || hex.count == 8 else { return nil }
        guard
            hex.utf8.allSatisfy({
                ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66)
            })
        else {
            return nil
        }
        return raw
    }

    private static func styleSVG(_ svg: String, size: Int, color: String, background: String) -> String {
        var styled = replaceSVGSize(in: svg, size: size)
        styled = replaceVisibleBlackFill(in: styled, color: color)
        if background != "transparent" {
            let bgRect = "<rect width=\"100%\" height=\"100%\" fill=\"\(background)\"/>"
            if let defsClose = styled.range(of: "</defs>") {
                styled.insert(contentsOf: bgRect, at: defsClose.upperBound)
            } else if let openEnd = styled.range(
                of: ">",
                range: styled.range(of: "<svg").map { $0.upperBound ..< styled.endIndex }
            ) {
                styled.insert(contentsOf: bgRect, at: openEnd.upperBound)
            }
        }
        return styled
    }

    private static func replaceSVGSize(in svg: String, size: Int) -> String {
        guard let svgStart = svg.range(of: "<svg"),
            let tagEnd = svg.range(of: ">", range: svgStart.upperBound ..< svg.endIndex)
        else { return svg }
        var tag = String(svg[svgStart.lowerBound ..< tagEnd.upperBound])
        tag = replaceAttr(in: tag, name: "width", value: "\(size)")
        tag = replaceAttr(in: tag, name: "height", value: "\(size)")
        return svg[..<svgStart.lowerBound] + tag + svg[tagEnd.upperBound...]
    }

    private static func replaceAttr(in tag: String, name: String, value: String) -> String {
        let prefix = " \(name)=\""
        guard let start = tag.range(of: prefix),
            let end = tag.range(of: "\"", range: start.upperBound ..< tag.endIndex)
        else { return tag }
        return tag[..<start.upperBound] + value + tag[end.lowerBound...]
    }

    /// Replaces `fill="#000000"` outside `<mask>…</mask>` so luminance cut-out geometry (`fill="#000"` / `#000000`)
    /// is never recolored when tinting the visible glyph.
    private static func replaceVisibleBlackFill(in svg: String, color: String) -> String {
        var out = ""
        out.reserveCapacity(svg.utf8.count)
        var cursor = svg.startIndex
        while let maskStart = svg.range(of: "<mask", range: cursor ..< svg.endIndex),
            let maskEnd = svg.range(of: "</mask>", range: maskStart.upperBound ..< svg.endIndex)
        {
            out += svg[cursor ..< maskStart.lowerBound].replacing("fill=\"#000000\"", with: "fill=\"\(color)\"")
            out += svg[maskStart.lowerBound ..< maskEnd.upperBound]
            cursor = maskEnd.upperBound
        }
        out += svg[cursor...].replacing("fill=\"#000000\"", with: "fill=\"\(color)\"")
        return out
    }
}
