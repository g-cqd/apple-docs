import Foundation

/// Strict-CSP, collision-free, compact SVG 2 emitter for ``SymbolPDFToSVG``.
extension SymbolPDFToSVG {
    static func assembleSVG(
        draws: [DrawRecord],
        clips: [ClipRecord],
        options: RenderOptions
    ) throws -> String {
        let bounds = computeExactBounds(draws)
        guard bounds.minX.isFinite else { throw pdfError(6, "symbol PDF: empty geometry") }
        let framing = computeFraming(bounds: bounds)
        let (vbWStr, vbHStr) = (compactNum(framing.width), compactNum(framing.height))
        let idBase = deterministicID(
            name: options.name,
            weight: options.weight,
            scale: options.scale,
            geometrySeed: "\(vbWStr)x\(vbHStr):\(draws.count):\(clips.count)"
        )
        let inheritCurrentColor = options.color == "currentColor"
        let escapedColor = escapeXML(options.color)

        let clipCtx = ClipEmitContext(clips: clips, idBase: idBase, bounds: bounds, framing: framing)
        var defs = ""
        var emittedClips: Set<Int> = []
        var nodes: [String] = []
        for (idx, draw) in draws.enumerated() {
            let shape = emitShape(subpaths: draw.subpaths, bounds: bounds, framing: framing)
            if draw.alpha <= 0 {
                guard !nodes.isEmpty else { continue }
                let maskID = "\(idBase)_m\(idx)"
                let rule = draw.evenOdd ? " fill-rule=\"evenodd\"" : ""
                defs +=
                    "<mask id=\"\(maskID)\" maskUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"\(vbWStr)\" height=\"\(vbHStr)\" mask-type=\"luminance\">"
                    + "<rect width=\"\(vbWStr)\" height=\"\(vbHStr)\" fill=\"#fff\"/>"
                    + "\(shape.element(attrs: "fill=\"#000\"\(rule)"))</mask>"
                nodes = ["<g mask=\"url(#\(maskID))\">\(nodes.joined())</g>"]
                continue
            }
            let attrs = drawAttributes(draw, escapedColor: escapedColor, inheritCurrentColor: inheritCurrentColor)
            let clipped = wrapWithClips(
                shape.element(attrs: attrs),
                clipIndices: draw.clipIndices,
                context: clipCtx,
                emittedClips: &emittedClips,
                defs: &defs
            )
            nodes.append(clipped)
        }

        let bgRect =
            options.background.map {
                "<rect width=\"\(vbWStr)\" height=\"\(vbHStr)\" fill=\"\(escapeXML($0))\"/>"
            } ?? ""
        let defsBlock = defs.isEmpty ? "" : "<defs>\(defs)</defs>"
        let rootFill = inheritCurrentColor ? " fill=\"currentColor\"" : ""
        let prolog = options.includeXMLProlog ? "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" : ""
        return
            "\(prolog)<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(options.pointSize)\" height=\"\(options.pointSize)\" viewBox=\"0 0 \(vbWStr) \(vbHStr)\"\(rootFill) role=\"img\" aria-label=\"\(escapeXML(options.name))\">\(defsBlock)\(bgRect)\(nodes.joined())</svg>"
    }

    private static func drawAttributes(
        _ draw: DrawRecord,
        escapedColor: String,
        inheritCurrentColor: Bool
    ) -> String {
        var parts: [String] = []
        if draw.isStroke {
            parts.append("fill=\"none\"")
            parts.append("stroke=\"\(escapedColor)\"")
            if let st = draw.strokeStyle {
                parts.append("stroke-width=\"\(compactNum(st.lineWidth))\"")
                if let cap = [1: "round", 2: "square"][st.lineCap] { parts.append("stroke-linecap=\"\(cap)\"") }
                if let join = [1: "round", 2: "bevel"][st.lineJoin] { parts.append("stroke-linejoin=\"\(join)\"") }
                if st.lineJoin == 0, abs(st.miterLimit - 4.0) > 0.05 {
                    parts.append("stroke-miterlimit=\"\(compactNum(st.miterLimit))\"")
                }
            }
            if draw.alpha < 0.999 { parts.append("stroke-opacity=\"\(compactNum(draw.alpha))\"") }
        } else {
            if !inheritCurrentColor { parts.append("fill=\"\(escapedColor)\"") }
            if draw.evenOdd { parts.append("fill-rule=\"evenodd\"") }
            if draw.alpha < 0.999 { parts.append("fill-opacity=\"\(compactNum(draw.alpha))\"") }
        }
        return parts.joined(separator: " ")
    }

    private struct ClipEmitContext {
        let clips: [ClipRecord]
        let idBase: String
        let bounds: Bounds
        let framing: Framing
    }

    private static func wrapWithClips(
        _ initialElement: String,
        clipIndices: [Int],
        context: ClipEmitContext,
        emittedClips: inout Set<Int>,
        defs: inout String
    ) -> String {
        var element = initialElement
        for clipIdx in clipIndices where clipIdx < context.clips.count {
            let clipID = "\(context.idBase)_c\(clipIdx)"
            if emittedClips.insert(clipIdx).inserted {
                let clip = context.clips[clipIdx]
                let clipShape = emitShape(subpaths: clip.subpaths, bounds: context.bounds, framing: context.framing)
                let clipRule = clip.evenOdd ? "clip-rule=\"evenodd\"" : ""
                defs += "<clipPath id=\"\(clipID)\">\(clipShape.element(attrs: clipRule))</clipPath>"
            }
            element = "<g clip-path=\"url(#\(clipID))\">\(element)</g>"
        }
        return element
    }

    private struct ShapeFragment {
        let tag: String
        let geomAttrs: String

        func element(attrs: String) -> String {
            attrs.isEmpty ? "<\(tag) \(geomAttrs)/>" : "<\(tag) \(geomAttrs) \(attrs)/>"
        }
    }

    private static func emitShape(subpaths: [[SubpathCommand]], bounds: Bounds, framing: Framing) -> ShapeFragment {
        if let recovered = recoverPrimitive(subpaths: subpaths, bounds: bounds, framing: framing) {
            switch recovered {
                case .circle(let cx, let cy, let r):
                    return ShapeFragment(
                        tag: "circle",
                        geomAttrs: "cx=\"\(compactNum(cx))\" cy=\"\(compactNum(cy))\" r=\"\(compactNum(r))\""
                    )
                case .rect(let x, let y, let w, let h):
                    return ShapeFragment(
                        tag: "rect",
                        geomAttrs:
                            "x=\"\(compactNum(x))\" y=\"\(compactNum(y))\" width=\"\(compactNum(w))\" height=\"\(compactNum(h))\""
                    )
            }
        }
        let d = compactSubpathsToD(subpaths, bounds: bounds, framing: framing)
        return ShapeFragment(tag: "path", geomAttrs: "d=\"\(d)\"")
    }

    private static func deterministicID(name: String, weight: String, scale: String, geometrySeed: String) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for part in [name, weight, scale, geometrySeed] {
            for byte in part.utf8 {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01B3
            }
            hash ^= 0xFF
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
