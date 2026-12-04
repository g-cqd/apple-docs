import Foundation
import HTTPDeflate

/// Pure-Swift converter from Apple's `CGPDFContext` single-page SF Symbol PDFs (emitted by
/// `vectorGlyph.drawInContext:`) into theme-neutral, pure-vector SVGs with full destination-out
/// layer-cutout fidelity (`<mask mask-type="luminance">`).
public enum SymbolPDFToSVG: Sendable {
    public struct RenderOptions: Sendable {
        public var name: String
        public var pointSize: Int
        public var color: String
        public var background: String?

        public init(
            name: String = "",
            pointSize: Int = 128,
            color: String = "#000000",
            background: String? = nil
        ) {
            self.name = name
            self.pointSize = pointSize
            self.color = color
            self.background = background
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

    struct FillRecord {
        let subpaths: [[SubpathCommand]]
        let alpha: Double
        let evenOdd: Bool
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
        let alphaByName = extractAlphaMap(from: page, objects: objects)
        guard case .ref(let contentID) = page.dict["Contents"],
            let contentObj = objects[contentID],
            let rawStream = contentObj.stream
        else { throw pdfError(2, "symbol PDF: no content stream") }
        let stream = try decodeStream(rawStream, dict: contentObj.dict)
        let fills = parseContentStream(stream, alphaByName: alphaByName)
        guard !fills.isEmpty else { throw pdfError(3, "symbol PDF: no fill operations") }
        return try assembleSVG(fills: fills, options: options)
    }

    static func pdfError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "SymbolPDFToSVG", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func extractAlphaMap(from page: PDFObject, objects: [String: PDFObject]) -> [String: Double] {
        var alphaByName: [String: Double] = [:]
        guard let resources = resolveDict(page.dict["Resources"], objects: objects),
            let extGState = resolveDict(resources["ExtGState"], objects: objects)
        else { return alphaByName }
        for (name, val) in extGState {
            if let gsDict = resolveDict(val, objects: objects), case .number(let ca) = gsDict["ca"] {
                alphaByName[name] = ca
            }
        }
        return alphaByName
    }

    private static func decodeStream(_ raw: [UInt8], dict: [String: PDFValue]) throws -> [UInt8] {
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

    private static func resolveDict(_ value: PDFValue?, objects: [String: PDFObject]) -> [String: PDFValue]? {
        switch value {
            case .dict(let d): d
            case .ref(let id): objects[id]?.dict
            default: nil
        }
    }
}

extension SymbolPDFToSVG {
    private struct RawObjectRecord {
        let id: String
        let dict: [String: PDFValue]
        let streamStartByte: Int?
        let streamFallbackEndByte: Int?
    }

    static func collectObjects(bytes: [UInt8]) -> [String: PDFObject] {
        var records: [RawObjectRecord] = []
        var numberBodies: [String: Int] = [:]
        var i = 0
        while i < bytes.count {
            if isDigit(bytes[i]), let header = matchObjHeader(bytes, at: i),
                let endObj = findASCII("endobj", in: bytes, from: header.afterHeader)
            {
                records.append(
                    parseObjectRecord(
                        id: header.id,
                        bytes: bytes,
                        range: header.afterHeader ..< endObj,
                        numbers: &numberBodies
                    )
                )
                i = endObj + 6
                continue
            }
            i += 1
        }
        var objects: [String: PDFObject] = [:]
        objects.reserveCapacity(records.count)
        for r in records {
            let streamBytes = sliceStream(for: r, bytes: bytes, numbers: numberBodies)
            objects[r.id] = PDFObject(id: r.id, dict: r.dict, stream: streamBytes)
        }
        return objects
    }

    private static func parseObjectRecord(
        id: String,
        bytes: [UInt8],
        range: Range<Int>,
        numbers: inout [String: Int]
    ) -> RawObjectRecord {
        if let streamPos = findASCII("stream", in: bytes, from: range.lowerBound, before: range.upperBound) {
            let dict = parseDictionary(String(decoding: bytes[range.lowerBound ..< streamPos], as: UTF8.self))
            var absStart = streamPos + 6
            if absStart < range.upperBound, bytes[absStart] == 0x0D { absStart += 1 }
            if absStart < range.upperBound, bytes[absStart] == 0x0A { absStart += 1 }
            var fallbackEnd =
                findASCII("endstream", in: bytes, from: absStart, before: range.upperBound) ?? range.upperBound
            while fallbackEnd > absStart, bytes[fallbackEnd - 1] == 0x0A || bytes[fallbackEnd - 1] == 0x0D {
                fallbackEnd -= 1
            }
            return RawObjectRecord(id: id, dict: dict, streamStartByte: absStart, streamFallbackEndByte: fallbackEnd)
        }
        let bodyStr = String(decoding: bytes[range], as: UTF8.self)
        if let n = Int(bodyStr.trimmingCharacters(in: .whitespacesAndNewlines)) { numbers[id] = n }
        return RawObjectRecord(id: id, dict: parseDictionary(bodyStr), streamStartByte: nil, streamFallbackEndByte: nil)
    }

    private static func sliceStream(
        for record: RawObjectRecord,
        bytes: [UInt8],
        numbers: [String: Int]
    ) -> [UInt8]? {
        guard let start = record.streamStartByte else { return nil }
        let len: Int? =
            switch record.dict["Length"] {
                case .number(let v) where v >= 0: Int(v)
                case .ref(let refID): numbers[refID]
                default: nil
            }
        let end = len.map { min(bytes.count, start + $0) } ?? (record.streamFallbackEndByte ?? start)
        return end >= start ? Array(bytes[start ..< end]) : nil
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

    private static func matchObjHeader(_ bytes: [UInt8], at start: Int) -> (id: String, afterHeader: Int)? {
        if start > 0 {
            let prev = bytes[start - 1]
            if prev != 0x0A, prev != 0x0D, prev != 0x20, prev != 0x09 { return nil }
        }
        var p = start
        while p < bytes.count, isDigit(bytes[p]) { p += 1 }
        guard p > start, p < bytes.count, bytes[p] == 0x20 else { return nil }
        let n1 = String(decoding: bytes[start ..< p], as: UTF8.self)
        p += 1
        let gStart = p
        while p < bytes.count, isDigit(bytes[p]) { p += 1 }
        guard p > gStart, p + 4 <= bytes.count,
            bytes[p] == 0x20, bytes[p + 1] == 0x6F, bytes[p + 2] == 0x62, bytes[p + 3] == 0x6A
        else { return nil }
        let after = p + 4
        if after < bytes.count {
            let next = bytes[after]
            if next != 0x0A, next != 0x0D, next != 0x20, next != 0x09, next != 0x3C { return nil }
        }
        return ("\(n1) \(String(decoding: bytes[gStart ..< p], as: UTF8.self))", after)
    }

    private static func findASCII(_ needle: String, in bytes: [UInt8], from start: Int, before limit: Int? = nil)
        -> Int?
    {
        let pat = Array(needle.utf8)
        let end = min(limit ?? bytes.count, bytes.count)
        guard !pat.isEmpty, start + pat.count <= end else { return nil }
        let lastStart = end - pat.count
        var i = start
        while i <= lastStart {
            if bytes[i] == pat[0] {
                var matched = true
                for j in 1 ..< pat.count where bytes[i + j] != pat[j] {
                    matched = false
                    break
                }
                if matched { return i }
            }
            i += 1
        }
        return nil
    }
}
