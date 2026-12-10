import Foundation

/// PDF dictionary parser and content-stream tokenizer for ``SymbolPDFToSVG``.
extension SymbolPDFToSVG {
    enum StreamToken {
        case number(Double)
        case name(String)
        case op(String)
    }

    static func parseDictionary(_ text: String) -> [String: PDFValue] {
        guard let open = text.range(of: "<<") else { return [:] }
        let chars = Array(text.utf8)
        var i = text.utf8.distance(from: text.startIndex, to: open.upperBound)
        return parseDictBytes(chars, index: &i)
    }

    private static func parseDictBytes(_ bytes: [UInt8], index i: inout Int) -> [String: PDFValue] {
        var out: [String: PDFValue] = [:]
        let n = bytes.count
        while i < n {
            skipWS(bytes, &i)
            if i + 1 < n, bytes[i] == 0x3E, bytes[i + 1] == 0x3E {
                i += 2
                break
            }
            guard i < n, bytes[i] == 0x2F else {
                i += 1
                continue
            }
            i += 1
            let key = readToken(bytes, &i)
            skipWS(bytes, &i)
            guard i < n else { break }
            if i + 1 < n, bytes[i] == 0x3C, bytes[i + 1] == 0x3C {
                i += 2
                out[key] = .dict(parseDictBytes(bytes, index: &i))
            } else if bytes[i] == 0x5B {
                out[key] = readBracketArray(bytes, &i)
            } else if bytes[i] == 0x2F {
                i += 1
                out[key] = .name("/" + readToken(bytes, &i))
            } else {
                out[key] = readNumberOrRef(bytes, &i)
            }
        }
        return out
    }

    private static func readBracketArray(_ bytes: [UInt8], _ i: inout Int) -> PDFValue {
        let start = i + 1
        var depth = 1
        i += 1
        while i < bytes.count, depth > 0 {
            if bytes[i] == 0x5B { depth += 1 } else if bytes[i] == 0x5D { depth -= 1 }
            i += 1
        }
        return .raw(String(decoding: bytes[start ..< max(start, i - 1)], as: UTF8.self))
    }

    private static func readNumberOrRef(_ bytes: [UInt8], _ i: inout Int) -> PDFValue {
        let tok1 = readToken(bytes, &i)
        if let n1 = Int(tok1) {
            let saved = i
            skipWS(bytes, &i)
            let tok2 = readToken(bytes, &i)
            skipWS(bytes, &i)
            let tok3 = readToken(bytes, &i)
            if Int(tok2) != nil, tok3 == "R" { return .ref("\(n1) \(tok2)") }
            i = saved
            return .number(Double(n1))
        }
        if let d = Double(tok1) { return .number(d) }
        return .raw(tok1)
    }

    static func tokenizeContentStream(_ bytes: [UInt8]) -> [StreamToken] {
        var tokens: [StreamToken] = []
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x25 {
                while i < bytes.count, bytes[i] != 0x0A { i += 1 }
            } else if isPDFWS(b) {
                i += 1
            } else if b == 0x2F {
                i += 1
                tokens.append(.name("/" + readToken(bytes, &i)))
            } else if isNumberStart(b) {
                tokens.append(readNumberToken(bytes, &i))
            } else if isOpStart(b) {
                tokens.append(.op(readOpToken(bytes, &i)))
            } else {
                i += 1
            }
        }
        return tokens
    }

    private static func skipWS(_ bytes: [UInt8], _ i: inout Int) {
        while i < bytes.count, isPDFWS(bytes[i]) { i += 1 }
    }

    private static func isPDFWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 || b == 0x0C || b == 0x00
    }

    private static func isPDFDelim(_ b: UInt8) -> Bool {
        b == 0x2F || b == 0x3C || b == 0x3E || b == 0x5B || b == 0x5D || b == 0x28 || b == 0x29
            || b == 0x7B || b == 0x7D
    }

    private static func readToken(_ bytes: [UInt8], _ i: inout Int) -> String {
        let start = i
        while i < bytes.count, !isPDFWS(bytes[i]), !isPDFDelim(bytes[i]) { i += 1 }
        return String(decoding: bytes[start ..< i], as: UTF8.self)
    }

    private static func isNumberStart(_ b: UInt8) -> Bool {
        b == 0x2B || b == 0x2D || b == 0x2E || (b >= 0x30 && b <= 0x39)
    }

    private static func isOpStart(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2A || b == 0x27 || b == 0x22
    }

    private static func readNumberToken(_ bytes: [UInt8], _ i: inout Int) -> StreamToken {
        let start = i
        i += 1
        while i < bytes.count {
            let c = bytes[i]
            let prev = bytes[i - 1]
            let isExpSign = (c == 0x2D || c == 0x2B) && (prev == 0x65 || prev == 0x45)
            guard (c >= 0x30 && c <= 0x39) || c == 0x2E || c == 0x65 || c == 0x45 || isExpSign else {
                break
            }
            i += 1
        }
        let s = String(decoding: bytes[start ..< i], as: UTF8.self)
        if let num = Double(s), num.isFinite { return .number(num) }
        return .op(s)
    }

    private static func readOpToken(_ bytes: [UInt8], _ i: inout Int) -> String {
        let start = i
        i += 1
        while i < bytes.count {
            let c = bytes[i]
            guard isOpStart(c) || (c >= 0x30 && c <= 0x39) else { break }
            i += 1
        }
        return String(decoding: bytes[start ..< i], as: UTF8.self)
    }
}
