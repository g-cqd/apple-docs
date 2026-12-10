import Foundation
import HTTPDeflate

/// Pure-Swift converter from Apple's `CGPDFContext` single-page SF Symbol PDFs (emitted by
/// `vectorGlyph.drawInContext:`) into strict-CSP, compact, pure-vector SVGs with full CTM,
/// stroke, clip-path, Form XObject, hierarchical opacity, and destination-out cutout fidelity.
public enum SymbolPDFToSVG: Sendable {
    public struct RenderOptions: Sendable {
        public var name: String
        public var weight: String
        public var scale: String
        public var pointSize: Int
        public var color: String
        public var background: String?
        public var includeXMLProlog: Bool

        public init(
            name: String = "",
            weight: String = "regular",
            scale: String = "medium",
            pointSize: Int = 128,
            color: String = "currentColor",
            background: String? = nil,
            includeXMLProlog: Bool = false
        ) {
            self.name = name
            self.weight = weight
            self.scale = scale
            self.pointSize = pointSize
            self.color = color
            self.background = background
            self.includeXMLProlog = includeXMLProlog
        }
    }

    struct PDFObject {
        let id: String
        let dict: [String: PDFValue]
        var stream: [UInt8]?
    }

    indirect enum PDFValue {
        case name(String)
        case number(Double)
        case ref(String)
        case raw(String)
        case dict([String: PDFValue])
    }

    struct AffineMatrix: Equatable {
        var a: Double
        var b: Double
        var c: Double
        var d: Double
        var e: Double
        var f: Double

        static let identity = Self(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)

        /// PDF `cm` post-concatenation: `m_new * self` (points transform by `m_new` then `self`).
        func concatenated(_ m: Self) -> Self {
            Self(
                a: m.a * a + m.b * c,
                b: m.a * b + m.b * d,
                c: m.c * a + m.d * c,
                d: m.c * b + m.d * d,
                e: m.e * a + m.f * c + e,
                f: m.e * b + m.f * d + f
            )
        }

        func apply(x: Double, y: Double) -> (Double, Double) {
            (a * x + c * y + e, b * x + d * y + f)
        }

        var scaleFactor: Double {
            let sx = (a * a + b * b).squareRoot()
            let sy = (c * c + d * d).squareRoot()
            return (sx + sy) * 0.5
        }
    }

    struct StrokeStyle: Equatable {
        var lineWidth: Double = 1.0
        var lineCap: Int = 0
        var lineJoin: Int = 0
        var miterLimit: Double = 10.0
    }

    struct SubpathCommand {
        enum Op: String {
            case move = "M"
            case line = "L"
            case cubic = "C"
            case close = "Z"
        }
        let op: Op
        let args: [Double]
    }

    struct ClipRecord {
        let subpaths: [[SubpathCommand]]
        let evenOdd: Bool
    }

    struct DrawRecord {
        let subpaths: [[SubpathCommand]]
        let alpha: Double
        let evenOdd: Bool
        let isStroke: Bool
        let strokeStyle: StrokeStyle?
        let clipIndices: [Int]
    }

    struct ParsedResources {
        let fillAlphaByName: [String: Double]
        let strokeAlphaByName: [String: Double]
        let xObjectIDByName: [String: String]
    }

    struct ParsedStream {
        let draws: [DrawRecord]
        let clips: [ClipRecord]
    }

    /// Converts raw PDF bytes emitted by `CGContext` into a standalone `<svg>` document.
    public static func convert(_ pdfBytes: [UInt8], options: RenderOptions = RenderOptions()) throws -> String {
        let objects = collectObjects(bytes: pdfBytes)
        guard
            let page = objects.values.first(where: {
                if case .name("/Page") = $0.dict["Type"] { return true }
                return false
            })
        else {
            throw pdfError(1, "symbol PDF: no /Type /Page object found")
        }
        let resources = extractResources(from: page.dict, objects: objects)
        guard case .ref(let contentID) = page.dict["Contents"],
            let contentObj = objects[contentID],
            let rawStream = contentObj.stream
        else { throw pdfError(2, "symbol PDF: no content stream") }
        let stream = try decodeStream(rawStream, dict: contentObj.dict)
        let parsed = parseContentStream(stream, resources: resources, objects: objects)
        guard !parsed.draws.isEmpty else { throw pdfError(3, "symbol PDF: no paint operations") }
        return try assembleSVG(draws: parsed.draws, clips: parsed.clips, options: options)
    }

    static func pdfError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "SymbolPDFToSVG", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func extractResources(from dict: [String: PDFValue], objects: [String: PDFObject]) -> ParsedResources {
        var fillAlpha: [String: Double] = [:]
        var strokeAlpha: [String: Double] = [:]
        var xObjects: [String: String] = [:]
        guard let res = resolveDict(dict["Resources"], objects: objects) else {
            return ParsedResources(fillAlphaByName: [:], strokeAlphaByName: [:], xObjectIDByName: [:])
        }
        if let extGState = resolveDict(res["ExtGState"], objects: objects) {
            for (name, val) in extGState {
                if let gsDict = resolveDict(val, objects: objects) {
                    if case .number(let ca) = gsDict["ca"] { fillAlpha[name] = ca }
                    if case .number(let strokeCA) = gsDict["CA"] { strokeAlpha[name] = strokeCA }
                }
            }
        }
        if let xObjDict = resolveDict(res["XObject"], objects: objects) {
            for (name, val) in xObjDict {
                if case .ref(let refID) = val { xObjects[name] = refID }
            }
        }
        return ParsedResources(fillAlphaByName: fillAlpha, strokeAlphaByName: strokeAlpha, xObjectIDByName: xObjects)
    }

    static func decodeStream(_ raw: [UInt8], dict: [String: PDFValue]) throws -> [UInt8] {
        guard let filter = dict["Filter"] else { return raw }
        guard case .name("/FlateDecode") = filter else {
            throw pdfError(5, "symbol PDF: unsupported stream filter")
        }
        var cap = max(65_536, raw.count * 8)
        while cap <= 16_777_216 {
            if let inflated = DeflateCodec.decompress(raw, format: .zlib, capacity: cap) { return inflated }
            cap *= 4
        }
        throw pdfError(4, "symbol PDF: FlateDecode decompression failed")
    }

    static func resolveDict(_ value: PDFValue?, objects: [String: PDFObject]) -> [String: PDFValue]? {
        switch value {
            case .dict(let d): d
            case .ref(let id): objects[id]?.dict
            default: nil
        }
    }
}
