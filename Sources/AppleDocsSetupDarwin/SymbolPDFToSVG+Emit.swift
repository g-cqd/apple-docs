import Foundation

/// Luminance-mask SVG emitter for ``SymbolPDFToSVG`` (destination-out cutout fidelity).
extension SymbolPDFToSVG {
    private struct Bounds {
        var minX = Double.infinity
        var maxX = -Double.infinity
        var minY = Double.infinity
        var maxY = -Double.infinity
    }

    static func assembleSVG(fills: [FillRecord], options: RenderOptions) throws -> String {
        let bounds = computeBounds(fills)
        guard bounds.minX.isFinite else { throw pdfError(6, "symbol PDF: empty geometry") }
        let span = max(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY)
        let pad = (span > 0 ? span : 1.0) * 0.06
        let vbWStr = formatNum((bounds.maxX - bounds.minX) + pad * 2)
        let vbHStr = formatNum((bounds.maxY - bounds.minY) + pad * 2)

        let idBase = deterministicID(options.name)
        var defs = ""
        var nodes: [String] = []
        for (idx, fill) in fills.enumerated() {
            let d = subpathsToD(fill.subpaths, minX: bounds.minX, maxY: bounds.maxY, pad: pad)
            let rule = fill.evenOdd ? " fill-rule=\"evenodd\"" : ""
            if fill.alpha > 0 {
                nodes.append("<path d=\"\(d)\" fill=\"\(escapeXML(options.color))\"\(rule)/>")
            } else if !nodes.isEmpty {
                let maskID = "\(idBase)_\(idx)"
                defs +=
                    "<mask id=\"\(maskID)\" maskUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"\(vbWStr)\" height=\"\(vbHStr)\" mask-type=\"luminance\" style=\"mask-type:luminance\">"
                    + "<rect x=\"0\" y=\"0\" width=\"\(vbWStr)\" height=\"\(vbHStr)\" fill=\"#fff\"/>"
                    + "<path d=\"\(d)\" fill=\"#000\"\(rule)/></mask>"
                nodes = ["<g mask=\"url(#\(maskID))\">\(nodes.joined())</g>"]
            }
        }
        let bgRect =
            options.background.map {
                "<rect x=\"0\" y=\"0\" width=\"\(vbWStr)\" height=\"\(vbHStr)\" fill=\"\(escapeXML($0))\"/>"
            } ?? ""
        let defsBlock = defs.isEmpty ? "" : "<defs>\(defs)</defs>"
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <svg xmlns="http://www.w3.org/2000/svg" width="\(options.pointSize)" height="\(options.pointSize)" viewBox="0 0 \(vbWStr) \(vbHStr)" role="img" aria-label="\(escapeXML(options.name))">\(defsBlock)\(bgRect)\(nodes.joined())</svg>
            """
    }

    private static func computeBounds(_ fills: [FillRecord]) -> Bounds {
        var b = Bounds()
        for fill in fills {
            for sub in fill.subpaths {
                for cmd in sub where !cmd.args.isEmpty {
                    var idx = 0
                    while idx + 1 < cmd.args.count {
                        let x = cmd.args[idx]
                        let y = cmd.args[idx + 1]
                        if x < b.minX { b.minX = x }
                        if x > b.maxX { b.maxX = x }
                        if y < b.minY { b.minY = y }
                        if y > b.maxY { b.maxY = y }
                        idx += 2
                    }
                }
            }
        }
        return b
    }

    private static func subpathsToD(_ subpaths: [[SubpathCommand]], minX: Double, maxY: Double, pad: Double) -> String {
        var parts: [String] = []
        for sub in subpaths {
            for cmd in sub {
                if cmd.op == .close {
                    parts.append("Z")
                    continue
                }
                var coords: [String] = []
                coords.reserveCapacity(cmd.args.count)
                var idx = 0
                while idx + 1 < cmd.args.count {
                    coords.append(formatNum((cmd.args[idx] - minX) + pad))
                    coords.append(formatNum((maxY - cmd.args[idx + 1]) + pad))
                    idx += 2
                }
                parts.append(cmd.op.rawValue + coords.joined(separator: " "))
            }
        }
        return parts.joined(separator: " ")
    }

    private static func formatNum(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        var s = String(format: "%.3f", value)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" || s.isEmpty ? "0" : s
    }

    private static func deterministicID(_ name: String) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return "m" + String(hash & 0xFFFF_FFFF, radix: 36)
    }
    // @dl:disable -- self-contained XML escaper in AppleDocsSetupDarwin

    private static func escapeXML(_ value: String) -> String {
        value
            .replacing("&", with: "&amp;")
            .replacing("<", with: "&lt;")
            .replacing(">", with: "&gt;")
            .replacing("\"", with: "&quot;")
            .replacing("'", with: "&apos;")
    }
    // @dl:enable
}
