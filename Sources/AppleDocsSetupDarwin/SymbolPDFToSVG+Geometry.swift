import Foundation

/// Exact analytical cubic Bézier bounding-box & symmetric framing math for ``SymbolPDFToSVG``.
extension SymbolPDFToSVG {
    struct Bounds {
        var minX = Double.infinity
        var maxX = -Double.infinity
        var minY = Double.infinity
        var maxY = -Double.infinity

        mutating func include(x: Double, y: Double, margin: Double = 0) {
            if x - margin < minX { minX = x - margin }
            if x + margin > maxX { maxX = x + margin }
            if y - margin < minY { minY = y - margin }
            if y + margin > maxY { maxY = y + margin }
        }
    }

    struct Framing {
        let padX: Double
        let padY: Double
        let width: Double
        let height: Double
    }

    /// Computes exact curve bounds over visible (`alpha > 0`) draws only, falling back to all draws
    /// only if no positive draw exists. Solves `B'(t) = 0` analytically for every cubic Bézier so
    /// off-curve control points and invisible cutout masks never inflate or off-center `viewBox`.
    static func computeExactBounds(_ draws: [DrawRecord]) -> Bounds {
        let visible = draws.filter { $0.alpha > 0 }
        let source = visible.isEmpty ? draws : visible
        var b = Bounds()
        for draw in source {
            let strokeMargin = draw.isStroke ? (draw.strokeStyle?.lineWidth ?? 1.0) * 0.5 : 0.0
            for sub in draw.subpaths {
                var cur = (x: 0.0, y: 0.0)
                var start = (x: 0.0, y: 0.0)
                for cmd in sub {
                    switch cmd.op {
                        case .move where cmd.args.count >= 2:
                            cur = (cmd.args[0], cmd.args[1])
                            start = cur
                            b.include(x: cur.x, y: cur.y, margin: strokeMargin)
                        case .line where cmd.args.count >= 2:
                            cur = (cmd.args[0], cmd.args[1])
                            b.include(x: cur.x, y: cur.y, margin: strokeMargin)
                        case .cubic where cmd.args.count >= 6:
                            let a = cmd.args
                            b.include(x: a[4], y: a[5], margin: strokeMargin)
                            let roots = cubicExtrema(cur.x, a[0], a[2], a[4]) + cubicExtrema(cur.y, a[1], a[3], a[5])
                            for t in roots {
                                b.include(
                                    x: evalCubic(cur.x, a[0], a[2], a[4], t: t),
                                    y: evalCubic(cur.y, a[1], a[3], a[5], t: t),
                                    margin: strokeMargin
                                )
                            }
                            cur = (a[4], a[5])
                        case .close:
                            cur = start
                        default: break
                    }
                }
            }
        }
        return b
    }

    /// Computes clean, snapped padding and viewBox dimensions so near-square circular icons stay
    /// cleanly centered without sub-unit float noise.
    static func computeFraming(bounds: Bounds) -> Framing {
        let rawW = max(0, bounds.maxX - bounds.minX)
        let rawH = max(0, bounds.maxY - bounds.minY)
        let span = max(rawW, rawH)
        let snapHalf: (Double) -> Double = { ($0 * 2.0).rounded() * 0.5 }
        let pad = snapHalf((span > 0 ? span : 1.0) * 0.06)
        let isNearSquare = span > 1.0 && abs(rawW - rawH) <= max(0.3, span * 0.002)
        let width = snapHalf((isNearSquare ? span : rawW) + pad * 2.0)
        let height = isNearSquare ? width : snapHalf(rawH + pad * 2.0)
        return Framing(padX: (width - rawW) * 0.5, padY: (height - rawH) * 0.5, width: width, height: height)
    }

    private static func cubicExtrema(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double) -> [Double] {
        let a = 3.0 * (-p0 + 3.0 * p1 - 3.0 * p2 + p3)
        let b = 6.0 * (p0 - 2.0 * p1 + p2)
        let c = 3.0 * (p1 - p0)
        var roots: [Double] = []
        if abs(a) < 1e-12 {
            if abs(b) > 1e-12 {
                let t = -c / b
                if t > 0 && t < 1 { roots.append(t) }
            }
            return roots
        }
        let disc = b * b - 4.0 * a * c
        guard disc >= 0 else { return roots }
        let sq = disc.squareRoot()
        for t in [(-b + sq) / (2.0 * a), (-b - sq) / (2.0 * a)] where t > 0 && t < 1 {
            roots.append(t)
        }
        return roots
    }

    private static func evalCubic(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, t: Double) -> Double {
        let mt = 1.0 - t
        return mt * mt * mt * p0 + 3.0 * mt * mt * t * p1 + 3.0 * mt * t * t * p2 + t * t * t * p3
    }
}
