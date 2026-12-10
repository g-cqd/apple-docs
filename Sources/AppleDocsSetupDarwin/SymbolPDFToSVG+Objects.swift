import Foundation

/// Low-level PDF indirect object and stream scanner for ``SymbolPDFToSVG``.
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
        if let streamPos = findASCII("stream", in: bytes, range: range) {
            let dictText = String(decoding: bytes[range.lowerBound ..< streamPos], as: UTF8.self)
            var dataStart = streamPos + 6
            if dataStart < range.upperBound, bytes[dataStart] == 0x0D { dataStart += 1 }
            if dataStart < range.upperBound, bytes[dataStart] == 0x0A { dataStart += 1 }
            let endStream = findASCII("endstream", in: bytes, range: dataStart ..< range.upperBound)
            return RawObjectRecord(
                id: id,
                dict: parseDictionary(dictText),
                streamStartByte: dataStart,
                streamFallbackEndByte: endStream
            )
        }
        let bodyText = String(decoding: bytes[range], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = Int(bodyText) { numbers[id] = n }
        return RawObjectRecord(
            id: id,
            dict: parseDictionary(bodyText),
            streamStartByte: nil,
            streamFallbackEndByte: nil
        )
    }

    private static func sliceStream(
        for record: RawObjectRecord,
        bytes: [UInt8],
        numbers: [String: Int]
    ) -> [UInt8]? {
        guard let start = record.streamStartByte else { return nil }
        var length: Int?
        switch record.dict["Length"] {
            case .number(let n): length = Int(n)
            case .ref(let refID): length = numbers[refID]
            default: break
        }
        if let len = length, len >= 0, start + len <= bytes.count {
            return Array(bytes[start ..< (start + len)])
        }
        guard var end = record.streamFallbackEndByte, end >= start else { return nil }
        if end > start, bytes[end - 1] == 0x0A { end -= 1 }
        if end > start, bytes[end - 1] == 0x0D { end -= 1 }
        return Array(bytes[start ..< end])
    }

    private static func matchObjHeader(_ bytes: [UInt8], at start: Int) -> (id: String, afterHeader: Int)? {
        if start > 0 {
            let prev = bytes[start - 1]
            guard prev == 0x0A || prev == 0x0D || prev == 0x20 else { return nil }
        }
        var i = start
        while i < bytes.count, isDigit(bytes[i]) { i += 1 }
        guard i > start, i < bytes.count, bytes[i] == 0x20 else { return nil }
        let num = String(decoding: bytes[start ..< i], as: UTF8.self)
        i += 1
        let genStart = i
        while i < bytes.count, isDigit(bytes[i]) { i += 1 }
        guard i > genStart, i + 4 <= bytes.count,
            bytes[i] == 0x20, bytes[i + 1] == 0x6F, bytes[i + 2] == 0x62, bytes[i + 3] == 0x6A
        else { return nil }
        let after = i + 4
        if after < bytes.count {
            let next = bytes[after]
            guard next == 0x0A || next == 0x0D || next == 0x20 || next == 0x3C else { return nil }
        }
        let gen = String(decoding: bytes[genStart ..< i], as: UTF8.self)
        return ("\(num) \(gen)", after)
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

    private static func findASCII(_ needle: String, in bytes: [UInt8], from start: Int) -> Int? {
        findASCII(needle, in: bytes, range: start ..< bytes.count)
    }

    private static func findASCII(_ needle: String, in bytes: [UInt8], range: Range<Int>) -> Int? {
        let pat = Array(needle.utf8)
        guard !pat.isEmpty, range.upperBound - range.lowerBound >= pat.count else { return nil }
        let limit = range.upperBound - pat.count
        var i = range.lowerBound
        while i <= limit {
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
