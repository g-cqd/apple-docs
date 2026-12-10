import AppleDocsCore
public import AppleDocsSetup
import Foundation

/// Cross-platform SF Symbols & Apple Font rendering service powering `render_sf_symbol` and
/// `render_font_text` across MCP and CLI.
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
            if let loaded = try? BoundedFileReader.readUTF8(atPath: filePath, maxBytes: 4 * 1_048_576) {
                rawSVG = loaded
                break
            }
        }
        guard let rawSVG else {
            throw .ioFailure("Pre-rendered SVG not found for symbol '\(name)' (\(validScope)).")
        }
        return styleSVG(rawSVG, size: clampedSize, color: safeColor, background: safeBg)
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

    /// Styles a pre-rendered SF Symbol SVG: strips any legacy XML prolog / inline CSP-violating
    /// `style="mask-type:luminance"`, sizes `width`/`height`, recolors both `fill` and `stroke`
    /// (`currentColor`, `#000000`, `#000`) outside `<mask>…</mask>`, and injects a viewBox-aligned
    /// background `<rect>` when requested.
    static func styleSVG(_ svg: String, size: Int, color: String, background: String) -> String {
        var styled = stripXMLProlog(svg)
            .replacing(" style=\"mask-type:luminance\"", with: "")
        styled = replaceSVGSize(in: styled, size: size)
        styled = recolorVisibleGeometry(in: styled, color: color)
        if background != "transparent" {
            let bgRect = makeBackgroundRect(in: styled, fill: background)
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

    private static func stripXMLProlog(_ svg: String) -> String {
        let trimmed = svg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<?xml"), let end = trimmed.range(of: "?>") else { return trimmed }
        return trimmed[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func makeBackgroundRect(in svg: String, fill: String) -> String {
        if let svgStart = svg.range(of: "<svg"),
            let tagEnd = svg.range(of: ">", range: svgStart.upperBound ..< svg.endIndex),
            let vbStart = svg.range(of: "viewBox=\"", range: svgStart.upperBound ..< tagEnd.lowerBound),
            let vbEnd = svg.range(of: "\"", range: vbStart.upperBound ..< tagEnd.lowerBound)
        {
            let parts = svg[vbStart.upperBound ..< vbEnd.lowerBound]
                .split { $0 == " " || $0 == "," || $0 == "\t" }
            if parts.count == 4 {
                return
                    "<rect x=\"\(parts[0])\" y=\"\(parts[1])\" width=\"\(parts[2])\" height=\"\(parts[3])\" fill=\"\(fill)\"/>"
            }
        }
        return "<rect width=\"100%\" height=\"100%\" fill=\"\(fill)\"/>"
    }

    /// Recolors visible geometry outside `<mask>…</mask>` (both `currentColor` and legacy `#000000`/`#000`
    /// on both `fill` and `stroke`), preserving `#fff`/`#000` luminance mask cutouts untouched.
    private static func recolorVisibleGeometry(in svg: String, color: String) -> String {
        var out = ""
        out.reserveCapacity(svg.utf8.count)
        var cursor = svg.startIndex
        while let maskStart = svg.range(of: "<mask", range: cursor ..< svg.endIndex),
            let maskEnd = svg.range(of: "</mask>", range: maskStart.upperBound ..< svg.endIndex)
        {
            out += recolorChunk(svg[cursor ..< maskStart.lowerBound], color: color)
            out += svg[maskStart.lowerBound ..< maskEnd.upperBound]
            cursor = maskEnd.upperBound
        }
        out += recolorChunk(svg[cursor...], color: color)
        return out
    }

    private static func recolorChunk(_ chunk: Substring, color: String) -> String {
        var s = String(chunk)
        s = s.replacing("fill=\"currentColor\"", with: "fill=\"\(color)\"")
        s = s.replacing("stroke=\"currentColor\"", with: "stroke=\"\(color)\"")
        s = s.replacing("fill=\"#000000\"", with: "fill=\"\(color)\"")
        s = s.replacing("fill=\"#000\"", with: "fill=\"\(color)\"")
        s = s.replacing("stroke=\"#000000\"", with: "stroke=\"\(color)\"")
        s = s.replacing("stroke=\"#000\"", with: "stroke=\"\(color)\"")
        return s
    }
}
