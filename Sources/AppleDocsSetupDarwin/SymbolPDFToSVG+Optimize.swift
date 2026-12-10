import Foundation

/// Compact SVG 2 path serializer (`m`/`l`/`h`/`v`/`c`/`s`/`z`) and primitive recovery (`<circle>`, `<rect>`)
/// for ``SymbolPDFToSVG``.
extension SymbolPDFToSVG {
    enum RecoveredShape {
        case circle(cx: Double, cy: Double, r: Double)
        case rect(x: Double, y: Double, w: Double, h: Double)
    }

    /// Attempts to recover a single closed subpath as a native `<circle>` or axis-aligned `<rect>`.
    static func recoverPrimitive(subpaths: [[SubpathCommand]], bounds: Bounds, framing: Framing) -> RecoveredShape? {
        guard subpaths.count == 1 else { return nil }
        let sub = subpaths[0]
        return matchRect(sub, bounds: bounds, framing: framing)
            ?? matchCircle(sub, bounds: bounds, framing: framing)
    }

    /// Emits a compact SVG path string using relative/axis/smooth shorthands (`m`/`l`/`h`/`v`/`c`/`s`/`z`).
    static func compactSubpathsToD(_ subpaths: [[SubpathCommand]], bounds: Bounds, framing: Framing) -> String {
        var writer = CompactPathWriter(bounds: bounds, framing: framing)
        for sub in subpaths {
            for cmd in sub { writer.write(cmd) }
        }
        return writer.out
    }

    static func compactNum(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 100.0).rounded() / 100.0
        if abs(rounded) < 0.005 { return "0" }
        var s = String(format: "%.2f", rounded)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        if s.hasPrefix("0.") { s.removeFirst() } else if s.hasPrefix("-0.") { s = "-" + s.dropFirst(2) }
        return s == "-0" || s.isEmpty ? "0" : s
    }

    private static func mapPoint(_ x: Double, _ y: Double, bounds: Bounds, framing: Framing) -> (Double, Double) {
        (x - bounds.minX + framing.padX, bounds.maxY - y + framing.padY)
    }

    private struct CompactPathWriter {
        let bounds: Bounds
        let framing: Framing
        var out = ""
        var curX = 0.0
        var curY = 0.0
        var startX = 0.0
        var startY = 0.0
        var prevCtrl: (x: Double, y: Double)?
        var lastOp: Character = "\0"

        private func roundedPoint(_ x: Double, _ y: Double) -> (Double, Double) {
            let (px, py) = SymbolPDFToSVG.mapPoint(x, y, bounds: bounds, framing: framing)
            return ((px * 100.0).rounded() / 100.0, (py * 100.0).rounded() / 100.0)
        }

        mutating func write(_ cmd: SubpathCommand) {
            switch cmd.op {
                case .move where cmd.args.count >= 2: writeMove(cmd.args[0], cmd.args[1])
                case .line where cmd.args.count >= 2: writeLine(cmd.args[0], cmd.args[1])
                case .cubic where cmd.args.count >= 6: writeCubic(cmd.args)
                case .close:
                    out.append("z")
                    lastOp = "z"
                    (curX, curY) = (startX, startY)
                    prevCtrl = nil
                default: break
            }
        }

        private mutating func writeMove(_ rawX: Double, _ rawY: Double) {
            let (x, y) = roundedPoint(rawX, rawY)
            if out.isEmpty {
                emit("M", [x, y])
            } else {
                emitShortest(relOp: "m", absOp: "M", rel: [x - curX, y - curY], abs: [x, y])
            }
            (curX, curY, startX, startY) = (x, y, x, y)
            prevCtrl = nil
        }

        private mutating func writeLine(_ rawX: Double, _ rawY: Double) {
            let (x, y) = roundedPoint(rawX, rawY)
            let (dx, dy) = (x - curX, y - curY)
            if abs(dx) < 0.005, abs(dy) < 0.005 { return }
            if abs(dy) < 0.005 {
                emitShortest(relOp: "h", absOp: "H", rel: [dx], abs: [x])
            } else if abs(dx) < 0.005 {
                emitShortest(relOp: "v", absOp: "V", rel: [dy], abs: [y])
            } else {
                emitShortest(relOp: "l", absOp: "L", rel: [dx, dy], abs: [x, y])
            }
            (curX, curY) = (x, y)
            prevCtrl = nil
        }

        private mutating func writeCubic(_ args: [Double]) {
            let (x1, y1) = roundedPoint(args[0], args[1])
            let (x2, y2) = roundedPoint(args[2], args[3])
            let (x3, y3) = roundedPoint(args[4], args[5])
            let isSmooth =
                prevCtrl.map { abs(x1 - (2 * curX - $0.x)) <= 0.015 && abs(y1 - (2 * curY - $0.y)) <= 0.015 } ?? false
            if isSmooth {
                emitShortest(
                    relOp: "s",
                    absOp: "S",
                    rel: [x2 - curX, y2 - curY, x3 - curX, y3 - curY],
                    abs: [x2, y2, x3, y3]
                )
            } else {
                emitShortest(
                    relOp: "c",
                    absOp: "C",
                    rel: [x1 - curX, y1 - curY, x2 - curX, y2 - curY, x3 - curX, y3 - curY],
                    abs: [x1, y1, x2, y2, x3, y3]
                )
            }
            prevCtrl = (x2, y2)
            (curX, curY) = (x3, y3)
        }

        private mutating func emitShortest(relOp: Character, absOp: Character, rel: [Double], abs: [Double]) {
            let relLen = rel.reduce(0) { $0 + SymbolPDFToSVG.compactNum($1).count }
            let absLen = abs.reduce(0) { $0 + SymbolPDFToSVG.compactNum($1).count }
            emit(relLen <= absLen ? relOp : absOp, relLen <= absLen ? rel : abs)
        }

        private mutating func emit(_ op: Character, _ nums: [Double]) {
            let omitOp = (op == lastOp && op != "M" && op != "m" && op != "Z" && op != "z")
            if !omitOp { out.append(op) }
            for (idx, val) in nums.enumerated() {
                let s = SymbolPDFToSVG.compactNum(val)
                if idx > 0 || omitOp, let first = s.first, first != "-" {
                    if !(first == "." && lastNumberHasDot(out)) { out.append(" ") }
                }
                out.append(s)
            }
            lastOp = op
        }

        private func lastNumberHasDot(_ s: String) -> Bool {
            var idx = s.endIndex
            while idx > s.startIndex {
                idx = s.index(before: idx)
                if s[idx] == "." { return true }
                if !(s[idx] >= "0" && s[idx] <= "9") { return false }
            }
            return false
        }
    }

    private static func isClosedUniformSubpath(
        _ sub: [SubpathCommand],
        segmentCount: Int,
        op: SubpathCommand.Op
    ) -> Bool {
        sub.count == segmentCount + 2
            && sub.first?.op == .move
            && sub.last?.op == .close
            && sub.dropFirst().dropLast().allSatisfy { $0.op == op }
    }

    private static func matchRect(_ sub: [SubpathCommand], bounds: Bounds, framing: Framing) -> RecoveredShape? {
        guard isClosedUniformSubpath(sub, segmentCount: 3, op: .line) else { return nil }
        let pts = (0 ..< 4).map { mapPoint(sub[$0].args[0], sub[$0].args[1], bounds: bounds, framing: framing) }
        let eps = 0.05
        let xs = pts.map(\.0).sorted()
        let ys = pts.map(\.1).sorted()
        guard abs(xs[0] - xs[1]) <= eps, abs(xs[2] - xs[3]) <= eps,
            abs(ys[0] - ys[1]) <= eps, abs(ys[2] - ys[3]) <= eps
        else { return nil }
        let (x, y) = ((xs[0] + xs[1]) * 0.5, (ys[0] + ys[1]) * 0.5)
        let (w, h) = ((xs[2] + xs[3]) * 0.5 - x, (ys[2] + ys[3]) * 0.5 - y)
        return (w > 0.1 && h > 0.1) ? .rect(x: x, y: y, w: w, h: h) : nil
    }

    private static func matchCircle(_ sub: [SubpathCommand], bounds: Bounds, framing: Framing) -> RecoveredShape? {
        guard isClosedUniformSubpath(sub, segmentCount: 4, op: .cubic) else { return nil }
        let pt: (Int, Int) -> (Double, Double) = { idx, arg in
            mapPoint(sub[idx].args[arg], sub[idx].args[arg + 1], bounds: bounds, framing: framing)
        }
        let anchors = [pt(0, 0), pt(1, 4), pt(2, 4), pt(3, 4)]
        let end = mapPoint(sub[4].args[4], sub[4].args[5], bounds: bounds, framing: framing)
        guard hypot(end.0 - anchors[0].0, end.1 - anchors[0].1) <= 0.1 else { return nil }
        let cx = anchors.reduce(0.0) { $0 + $1.0 } / 4.0
        let cy = anchors.reduce(0.0) { $0 + $1.1 } / 4.0
        let radii = anchors.map { hypot($0.0 - cx, $0.1 - cy) }
        let r = radii.reduce(0.0, +) / 4.0
        let tol = max(0.08, r * 0.004)
        guard r > 0.5, radii.allSatisfy({ abs($0 - r) <= tol }) else { return nil }
        for i in 0 ..< 4 {
            let p0 = anchors[i]
            let c = sub[i + 1].args
            let p1 = mapPoint(c[0], c[1], bounds: bounds, framing: framing)
            let p2 = mapPoint(c[2], c[3], bounds: bounds, framing: framing)
            let p3 = mapPoint(c[4], c[5], bounds: bounds, framing: framing)
            let mx = 0.125 * p0.0 + 0.375 * p1.0 + 0.375 * p2.0 + 0.125 * p3.0
            let my = 0.125 * p0.1 + 0.375 * p1.1 + 0.375 * p2.1 + 0.125 * p3.1
            guard abs(hypot(mx - cx, my - cy) - r) <= tol else { return nil }
        }
        return .circle(cx: cx, cy: cy, r: r)
    }
}
