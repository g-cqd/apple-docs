import Foundation

/// Full PDF graphics-state content-stream interpreter (`q`/`Q`, `cm`, strokes, clips, Form XObjects)
/// for ``SymbolPDFToSVG``.
extension SymbolPDFToSVG {
    private struct GraphicsState {
        var ctm: AffineMatrix = .identity
        var fillAlpha = 1.0
        var strokeAlpha = 1.0
        var stroke = StrokeStyle()
        var clipIndices: [Int] = []
    }

    private struct StreamState {
        var gStack: [GraphicsState] = [GraphicsState()]
        var curX = 0.0
        var curY = 0.0
        var path: [[SubpathCommand]] = []
        var pendingClipEvenOdd: Bool?
        var draws: [DrawRecord] = []
        var clips: [ClipRecord] = []

        var cur: GraphicsState {
            get { gStack[gStack.count - 1] }
            set { gStack[gStack.count - 1] = newValue }
        }

        mutating func apply(
            _ op: String,
            numOps: [Double],
            nameOp: String?,
            resources: ParsedResources,
            objects: [String: PDFObject],
            depth: Int
        ) {
            switch op {
                case "q": gStack.append(cur)
                case "Q": if gStack.count > 1 { gStack.removeLast() }
                case "cm" where numOps.count >= 6:
                    let m = AffineMatrix(
                        a: numOps[0],
                        b: numOps[1],
                        c: numOps[2],
                        d: numOps[3],
                        e: numOps[4],
                        f: numOps[5]
                    )
                    cur.ctm = cur.ctm.concatenated(m)
                case "gs":
                    if let nm = nameOp, nm.hasPrefix("/") {
                        let key = String(nm.dropFirst())
                        if let fa = resources.fillAlphaByName[key] { cur.fillAlpha = fa }
                        if let sa = resources.strokeAlphaByName[key] { cur.strokeAlpha = sa }
                    }
                case "w" where !numOps.isEmpty: cur.stroke.lineWidth = max(0, numOps[0])
                case "J" where !numOps.isEmpty: cur.stroke.lineCap = Int(numOps[0])
                case "j" where !numOps.isEmpty: cur.stroke.lineJoin = Int(numOps[0])
                case "M" where !numOps.isEmpty: cur.stroke.miterLimit = max(1, numOps[0])
                case "m" where numOps.count >= 2:
                    appendPoint(numOps[0], numOps[1], isMove: true)
                case "l" where numOps.count >= 2 && !path.isEmpty:
                    appendPoint(numOps[0], numOps[1], isMove: false)
                case "c", "v", "y":
                    appendCubicOp(op, numOps)
                case "re" where numOps.count >= 4:
                    appendRect(x: numOps[0], y: numOps[1], w: numOps[2], h: numOps[3])
                case "h" where !path.isEmpty:
                    path[path.count - 1].append(SubpathCommand(op: .close, args: []))
                case "W": pendingClipEvenOdd = false
                case "W*": pendingClipEvenOdd = true
                case "f", "F", "f*":
                    paintPath(fill: true, stroke: false, closeFirst: false, evenOdd: op == "f*")
                case "S", "s":
                    paintPath(fill: false, stroke: true, closeFirst: op == "s", evenOdd: false)
                case "B", "B*", "b", "b*":
                    paintPath(fill: true, stroke: true, closeFirst: op == "b" || op == "b*", evenOdd: op.contains("*"))
                case "n":
                    applyPendingClip()
                    path.removeAll(keepingCapacity: true)
                case "Do" where depth < 8:
                    invokeXObject(nameOp: nameOp, resources: resources, objects: objects, depth: depth)
                default: break
            }
        }

        private mutating func concatMatrix(_ m: [Double]) {
            cur.ctm = cur.ctm.concatenated(AffineMatrix(a: m[0], b: m[1], c: m[2], d: m[3], e: m[4], f: m[5]))
        }

        private mutating func appendPoint(_ x: Double, _ y: Double, isMove: Bool) {
            (curX, curY) = (x, y)
            let (tx, ty) = cur.ctm.apply(x: x, y: y)
            if isMove {
                path.append([SubpathCommand(op: .move, args: [tx, ty])])
            } else {
                path[path.count - 1].append(SubpathCommand(op: .line, args: [tx, ty]))
            }
        }

        private mutating func appendCubicOp(_ op: String, _ a: [Double]) {
            guard !path.isEmpty else { return }
            let pts: [Double]
            if op == "c", a.count >= 6 {
                pts = [a[0], a[1], a[2], a[3], a[4], a[5]]
            } else if op == "v", a.count >= 4 {
                pts = [curX, curY, a[0], a[1], a[2], a[3]]
            } else if op == "y", a.count >= 4 {
                pts = [a[0], a[1], a[2], a[3], a[2], a[3]]
            } else {
                return
            }
            (curX, curY) = (pts[4], pts[5])
            let (tx1, ty1) = cur.ctm.apply(x: pts[0], y: pts[1])
            let (tx2, ty2) = cur.ctm.apply(x: pts[2], y: pts[3])
            let (tx3, ty3) = cur.ctm.apply(x: pts[4], y: pts[5])
            path[path.count - 1].append(SubpathCommand(op: .cubic, args: [tx1, ty1, tx2, ty2, tx3, ty3]))
        }

        private mutating func appendRect(x: Double, y: Double, w: Double, h: Double) {
            let (p0x, p0y) = cur.ctm.apply(x: x, y: y)
            let (p1x, p1y) = cur.ctm.apply(x: x + w, y: y)
            let (p2x, p2y) = cur.ctm.apply(x: x + w, y: y + h)
            let (p3x, p3y) = cur.ctm.apply(x: x, y: y + h)
            path.append([
                SubpathCommand(op: .move, args: [p0x, p0y]),
                SubpathCommand(op: .line, args: [p1x, p1y]),
                SubpathCommand(op: .line, args: [p2x, p2y]),
                SubpathCommand(op: .line, args: [p3x, p3y]),
                SubpathCommand(op: .close, args: [])
            ])
            curX = x
            curY = y
        }

        private mutating func applyPendingClip() {
            guard let evenOdd = pendingClipEvenOdd else { return }
            pendingClipEvenOdd = nil
            guard !path.isEmpty else { return }
            let idx = clips.count
            clips.append(ClipRecord(subpaths: path, evenOdd: evenOdd))
            cur.clipIndices.append(idx)
        }

        private mutating func paintPath(fill: Bool, stroke: Bool, closeFirst: Bool, evenOdd: Bool) {
            if closeFirst, !path.isEmpty { path[path.count - 1].append(SubpathCommand(op: .close, args: [])) }
            guard !path.isEmpty else {
                pendingClipEvenOdd = nil
                return
            }
            if fill {
                draws.append(
                    DrawRecord(
                        subpaths: path,
                        alpha: cur.fillAlpha,
                        evenOdd: evenOdd,
                        isStroke: false,
                        strokeStyle: nil,
                        clipIndices: cur.clipIndices
                    )
                )
            }
            if stroke {
                var scaledStroke = cur.stroke
                scaledStroke.lineWidth *= cur.ctm.scaleFactor
                draws.append(
                    DrawRecord(
                        subpaths: path,
                        alpha: cur.strokeAlpha,
                        evenOdd: false,
                        isStroke: true,
                        strokeStyle: scaledStroke,
                        clipIndices: cur.clipIndices
                    )
                )
            }
            applyPendingClip()
            path.removeAll(keepingCapacity: true)
        }

        private mutating func invokeXObject(
            nameOp: String?,
            resources: ParsedResources,
            objects: [String: PDFObject],
            depth: Int
        ) {
            guard let nm = nameOp, nm.hasPrefix("/"),
                let objID = resources.xObjectIDByName[String(nm.dropFirst())],
                let xObj = objects[objID],
                case .name("/Form") = xObj.dict["Subtype"],
                let raw = xObj.stream,
                let decoded = try? SymbolPDFToSVG.decodeStream(raw, dict: xObj.dict)
            else { return }
            gStack.append(cur)
            if case .raw(let matStr) = xObj.dict["Matrix"] {
                let nums = matStr.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
                if nums.count >= 6 { concatMatrix(nums) }
            }
            let xRes =
                xObj.dict["Resources"] != nil
                ? SymbolPDFToSVG.extractResources(from: xObj.dict, objects: objects)
                : resources
            runStream(decoded, resources: xRes, objects: objects, depth: depth + 1)
            if gStack.count > 1 { gStack.removeLast() }
        }

        mutating func runStream(
            _ bytes: [UInt8],
            resources: ParsedResources,
            objects: [String: PDFObject],
            depth: Int
        ) {
            var numOps: [Double] = []
            var nameOp: String?
            for tok in SymbolPDFToSVG.tokenizeContentStream(bytes) {
                switch tok {
                    case .number(let v): numOps.append(v)
                    case .name(let nm): nameOp = nm
                    case .op(let op):
                        apply(op, numOps: numOps, nameOp: nameOp, resources: resources, objects: objects, depth: depth)
                        numOps.removeAll(keepingCapacity: true)
                        nameOp = nil
                }
            }
        }
    }

    static func parseContentStream(
        _ bytes: [UInt8],
        resources: ParsedResources,
        objects: [String: PDFObject]
    ) -> ParsedStream {
        var state = StreamState()
        state.runStream(bytes, resources: resources, objects: objects, depth: 0)
        return ParsedStream(draws: state.draws, clips: state.clips)
    }
}
