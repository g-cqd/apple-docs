import AppleDocsCommands
import AppleDocsSetupDarwin
import Foundation
import Testing

@Suite("SymbolPDFToSVG & AssetRenderService (SF Symbols Report Regressions)")
struct SymbolPDFToSVGTests {
    private func makeMinimalPDF(
        stream: String,
        extraObjects: String = "",
        extGState: String = "",
        xObjects: String = ""
    ) -> [UInt8] {
        let streamBytes = Array(stream.utf8)
        let res =
            "<< \(extGState.isEmpty ? "" : "/ExtGState << \(extGState) >>") \(xObjects.isEmpty ? "" : "/XObject << \(xObjects) >>") >>"
        let pdf = """
            %PDF-1.4
            1 0 obj << /Type /Page /Resources \(res) /Contents 2 0 R >> endobj
            2 0 obj << /Length \(streamBytes.count) >>
            stream
            \(stream)
            endstream
            endobj
            \(extraObjects)
            %%EOF
            """
        return Array(pdf.utf8)
    }

    @Test("handles CTM (cm), q/Q stack, strokes (S/w/J), clips (W/n), Form XObjects (Do), and + numbers")
    func handlesFullPDFGraphicsState() throws {
        let xObj = """
            3 0 obj << /Type /XObject /Subtype /Form /Matrix [1 0 0 1 5 5] /Length 15 >>
            stream
            0 0 10 10 re f
            endstream
            endobj
            """
        let stream = """
            q
            2 0 0 2 +10 10 cm
            0 0 20 20 re W n
            3 w 1 J 0 0 m 20 0 l S
            /Fm1 Do
            Q
            """
        let svg = try SymbolPDFToSVG.convert(
            makeMinimalPDF(stream: stream, extraObjects: xObj, xObjects: "/Fm1 3 0 R"),
            options: SymbolPDFToSVG.RenderOptions(name: "test.ctm", weight: "bold", scale: "large")
        )
        #expect(!svg.contains("<?xml"))
        #expect(svg.contains("fill=\"currentColor\""))
        #expect(svg.contains("stroke=\"currentColor\""))
        #expect(svg.contains("stroke-width=\"6\""))
        #expect(svg.contains("stroke-linecap=\"round\""))
        #expect(svg.contains("<clipPath id="))
        #expect(svg.contains("<rect "))
    }

    @Test("omits inline style= for strict CSP, preserves fill-opacity, and scopes mask IDs by weight/scale")
    func cspSafeMasksOpacityAndScopedIDs() throws {
        let extra = """
            3 0 obj << /ca 0.35 >> endobj
            4 0 obj << /ca 0 >> endobj
            """
        // Oversized invisible cutout rect (-100..200) must NOT inflate the viewBox of the 10x10 fill!
        let stream = """
            /GS1 gs
            0 0 10 10 re f
            /GS2 gs
            -100 -100 300 300 re f
            """
        let svgReg = try SymbolPDFToSVG.convert(
            makeMinimalPDF(stream: stream, extraObjects: extra, extGState: "/GS1 3 0 R /GS2 4 0 R"),
            options: SymbolPDFToSVG.RenderOptions(name: "bell.slash", weight: "regular", scale: "medium")
        )
        let svgBold = try SymbolPDFToSVG.convert(
            makeMinimalPDF(stream: stream, extraObjects: extra, extGState: "/GS1 3 0 R /GS2 4 0 R"),
            options: SymbolPDFToSVG.RenderOptions(name: "bell.slash", weight: "bold", scale: "large")
        )
        #expect(!svgReg.contains("style="))
        #expect(svgReg.contains("mask-type=\"luminance\""))
        #expect(svgReg.contains("fill-opacity=\".35\""))
        #expect(svgReg.contains("viewBox=\"0 0 11 11\""))
        #expect(svgReg != svgBold)
    }

    @Test("computes exact cubic Bezier extrema and recovers native <circle> primitives")
    func exactBezierBoundsAndCircleRecovery() throws {
        let r = 50.0
        let k = 0.5522847498 * r
        let stream = """
            \(r) 0 m
            \(r) \(k) \(k) \(r) 0 \(r) c
            -\(k) \(r) -\(r) \(k) -\(r) 0 c
            -\(r) -\(k) -\(k) -\(r) 0 -\(r) c
            \(k) -\(r) \(r) -\(k) \(r) 0 c
            h f
            """
        let svg = try SymbolPDFToSVG.convert(
            makeMinimalPDF(stream: stream),
            options: SymbolPDFToSVG.RenderOptions(name: "circle.fill")
        )
        #expect(svg.contains("<circle "))
        #expect(svg.contains("r=\"50\""))
        #expect(svg.contains("viewBox=\"0 0 112 112\""))
    }

    @Test("AssetRenderService strips legacy XML/style, recolors fill & stroke outside masks, and aligns background")
    func assetRenderServiceHandlesNewAndLegacySVGs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sym-test-\(UUID().uuidString)")
        let pub = dir.appendingPathComponent("symbols/public", isDirectory: true)
        try FileManager.default.createDirectory(at: pub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacy = """
            <?xml version="1.0" encoding="UTF-8"?>
            <svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="-4 -4 108 108" role="img"><defs><mask id="m1" mask-type="luminance" style="mask-type:luminance"><rect fill="#fff"/><path d="M0 0" fill="#000"/></mask></defs><g mask="url(#m1)"><path d="M1 1" fill="#000000" stroke="#000"/></g></svg>
            """
        try legacy.write(to: pub.appendingPathComponent("legacy.svg"), atomically: true, encoding: .utf8)

        let rendered = try AssetRenderService.renderSFSymbolSVG(
            name: "legacy",
            size: 48,
            color: "#ff5500",
            background: "#112233",
            resourcesDirectory: dir.path
        )
        #expect(!rendered.contains("<?xml"))
        #expect(!rendered.contains("style=\"mask-type:luminance\""))
        #expect(rendered.contains("width=\"48\" height=\"48\""))
        #expect(rendered.contains("fill=\"#ff5500\" stroke=\"#ff5500\""))
        #expect(rendered.contains("fill=\"#000\"/></mask>"))
        #expect(rendered.contains("<rect x=\"-4\" y=\"-4\" width=\"108\" height=\"108\" fill=\"#112233\"/>"))
    }
}
