import Foundation

/// PDF dictionary parser and content-stream interpreter for ``SymbolPDFToSVG``.
extension SymbolPDFToSVG {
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
            let key = readPDFName(bytes, &i)
            skipWS(bytes, &i)
            guard i < n else { break }
            if i + 1 < n, bytes[i] == 0x3C, bytes[i + 1] == 0x3C {
                i += 2
                out[key] = .dict(parseDictBytes(bytes, index: &i))
            } else if bytes[i] == 0x5B {
                out[key] = readBracketArray(bytes, &i)
            } else if bytes[i] == 0x2F {
                i += 1
                out[key] = .name("/" + readPDFName(bytes, &i))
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

    private static func skipWS(_ bytes: [UInt8], _ i: inout Int) {
        while i < bytes.count, isPDFWS(bytes[i]) { i += 1 }
    }

    private static func isPDFWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 || b == 0x0C || b == 0x00
    }

    private static func isPDFDelim(_ b: UInt8) -> Bool {
        b == 0x2F || b == 0x3C || b == 0x3E || b == 0x5B || b == 0x5D || b == 0x28 || b == 0x29 || b == 0x7B
            || b == 0x7D
    }

    private static func readPDFName(_ bytes: [UInt8], _ i: inout Int) -> String {
        let start = i
        while i < bytes.count, !isPDFWS(bytes[i]), !isPDFDelim(bytes[i]) { i += 1 }
        return String(decoding: bytes[start ..< i], as: UTF8.self)
    }

    private static func readToken(_ bytes: [UInt8], _ i: inout Int) -> String {
        let start = i
        while i < bytes.count, !isPDFWS(bytes[i]), !isPDFDelim(bytes[i]) { i += 1 }
        return String(decoding: bytes[start ..< i], as: UTF8.self)
    }

    private struct StreamState {
        let alphaByName: [String: Double]
        var alphaStack: [Double] = [1.0]
        var curX = 0.0
        var curY = 0.0
        var path: [[SubpathCommand]] = []
        var fills: [FillRecord] = []

        mutating func apply(_ op: String, numOps: [Double], nameOp: String?) {
            switch op {
                case "q": alphaStack.append(alphaStack.last ?? 1.0)
                case "Q": if alphaStack.count > 1 { alphaStack.removeLast() }
                case "gs":
                    if let nm = nameOp, nm.hasPrefix("/"), let a = alphaByName[String(nm.dropFirst())] {
                        alphaStack[alphaStack.count - 1] = a
                    }
                case "m" where numOps.count >= 2:
                    curX = numOps[0]
                    curY = numOps[1]
                    path.append([SubpathCommand(op: .move, args: [curX, curY])])
                case "l" where numOps.count >= 2 && !path.isEmpty:
                    curX = numOps[0]
                    curY = numOps[1]
                    path[path.count - 1].append(SubpathCommand(op: .line, args: [curX, curY]))
                case "c" where numOps.count >= 6 && !path.isEmpty:
                    curX = numOps[4]
                    curY = numOps[5]
                    path[path.count - 1].append(SubpathCommand(op: .cubic, args: Array(numOps.prefix(6))))
                case "v" where numOps.count >= 4 && !path.isEmpty:
                    let args = [curX, curY, numOps[0], numOps[1], numOps[2], numOps[3]]
                    curX = numOps[2]
                    curY = numOps[3]
                    path[path.count - 1].append(SubpathCommand(op: .cubic, args: args))
                case "y" where numOps.count >= 4 && !path.isEmpty:
                    let args = [numOps[0], numOps[1], numOps[2], numOps[3], numOps[2], numOps[3]]
                    curX = numOps[2]
                    curY = numOps[3]
                    path[path.count - 1].append(SubpathCommand(op: .cubic, args: args))
                case "re" where numOps.count >= 4:
                    appendRect(x: numOps[0], y: numOps[1], w: numOps[2], h: numOps[3])
                case "h" where !path.isEmpty:
                    path[path.count - 1].append(SubpathCommand(op: .close, args: []))
                case "f", "F", "f*", "B", "B*", "b", "b*":
                    flushFill(closeFirst: op == "b" || op == "b*", evenOdd: op.contains("*"))
                case "n", "S", "s":
                    path.removeAll(keepingCapacity: true)
                default: break
            }
        }

        private mutating func appendRect(x: Double, y: Double, w: Double, h: Double) {
            path.append([
                SubpathCommand(op: .move, args: [x, y]),
                SubpathCommand(op: .line, args: [x + w, y]),
                SubpathCommand(op: .line, args: [x + w, y + h]),
                SubpathCommand(op: .line, args: [x, y + h]),
                SubpathCommand(op: .close, args: [])
            ])
            curX = x
            curY = y
        }

        private mutating func flushFill(closeFirst: Bool, evenOdd: Bool) {
            if closeFirst, !path.isEmpty { path[path.count - 1].append(SubpathCommand(op: .close, args: [])) }
            guard !path.isEmpty else { return }
            fills.append(FillRecord(subpaths: path, alpha: alphaStack.last ?? 1.0, evenOdd: evenOdd))
            path.removeAll(keepingCapacity: true)
        }
    }

    static func parseContentStream(_ bytes: [UInt8], alphaByName: [String: Double]) -> [FillRecord] {
        var state = StreamState(alphaByName: alphaByName)
        var numOps: [Double] = []
        var nameOp: String?
        for tok in tokenizeContentStream(bytes) {
            switch tok {
                case .number(let v): numOps.append(v)
                case .name(let nm): nameOp = nm
                case .op(let op):
                    state.apply(op, numOps: numOps, nameOp: nameOp)
                    numOps.removeAll(keepingCapacity: true)
                    nameOp = nil
            }
        }
        return state.fills
    }

    private enum StreamToken {
        case number(Double)
        case name(String)
        case op(String)
    }

    private static func tokenizeContentStream(_ bytes: [UInt8]) -> [StreamToken] {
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
                tokens.append(.name("/" + readPDFName(bytes, &i)))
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

    private static func isNumberStart(_ b: UInt8) -> Bool {
        b == 0x2D || b == 0x2E || (b >= 0x30 && b <= 0x39)
    }

    private static func isOpStart(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2A || b == 0x27 || b == 0x22
    }

    private static func readNumberToken(_ bytes: [UInt8], _ i: inout Int) -> StreamToken {
        let start = i
        i += 1
        while i < bytes.count {
            let c = bytes[i]
            guard (c >= 0x30 && c <= 0x39) || c == 0x2E || c == 0x2D || c == 0x2B || c == 0x65 || c == 0x45 else {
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
