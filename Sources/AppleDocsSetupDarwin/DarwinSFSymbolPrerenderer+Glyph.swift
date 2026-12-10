import AppleDocsStorage
import Foundation

#if os(macOS)
    import Abysm
    import AppKit
    import CoreGraphics
    import Obfuscation

    /// Bridges a `CGContext` pointer across Abysm's signature-verified `ObjCValue` boundary (`^{CGContext=}`).
    private struct ObjCCGContext: ObjCValue, BitwiseCopyable {
        let rawPointer: UnsafeRawPointer
        static var objcEncoding: String { "^{CGContext=}" }
    }

    /// AppKit/CoreGraphics vector-glyph PDF rendering (via Abysm signature-verified ObjC dispatch)
    /// and SQLite status-flag persistence for ``DarwinSFSymbolPrerenderer``.
    extension DarwinSFSymbolPrerenderer {
        private static let vectorGlyphSelector = #Obfuscated("vectorGlyph")
        private static let drawInContextSelector = #Obfuscated("drawInContext:")

        static func renderSymbolVariants(
            name: String,
            context: ScopeJobContext,
            tmpSuffix: String,
            into local: inout ScopeOutcome
        ) {
            var isBitmap = false
            for variant in context.variants {
                if isBitmap {
                    local.skipped += 1
                    continue
                }
                let target = svgPath(scopeDir: context.scopeDir, name: name, variant: variant)
                if context.existing.contains(target) {
                    local.skipped += 1
                    continue
                }
                let pdfOutcome = autoreleasepool {
                    renderVectorGlyphPDF(
                        name: name,
                        scope: context.scope,
                        weight: variant.weight,
                        scale: variant.scale,
                        privateBundles: context.privateBundles
                    )
                }
                switch pdfOutcome {
                    case .bitmapOnly:
                        isBitmap = true
                        local.bitmapNames.insert(name)
                        local.skipped += 1
                    case .failed:
                        local.failedCount += 1
                        local.failedBySymbol[name, default: []].append(variant.key)
                    case .pdf(let bytes):
                        do {
                            let svg = try SymbolPDFToSVG.convert(
                                bytes,
                                options: SymbolPDFToSVG.RenderOptions(
                                    name: name,
                                    weight: variant.weight,
                                    scale: variant.scale,
                                    pointSize: 128,
                                    color: "currentColor"
                                )
                            )
                            try Data(svg.utf8).write(to: URL(fileURLWithPath: target), options: .atomic)
                            local.rendered += 1
                        } catch {
                            local.failedCount += 1
                            local.failedBySymbol[name, default: []].append(variant.key)
                        }
                }
            }
        }

        static func renderVectorGlyphPDF(
            name: String,
            scope: String,
            weight: String,
            scale: String,
            privateBundles: [Bundle]
        ) -> GlyphRenderResult {
            let baseImage: NSImage? =
                if scope == "private" {
                    privateBundles.lazy.compactMap { $0.image(forResource: name) }.first
                } else {
                    NSImage(systemSymbolName: name, accessibilityDescription: nil)
                }
            guard let baseImage else { return .failed("symbol not found") }
            let cfg = NSImage.SymbolConfiguration(
                pointSize: 256,
                weight: parseNSWeight(weight),
                scale: parseNSScale(scale)
            )
            let image = baseImage.withSymbolConfiguration(cfg) ?? baseImage
            guard let rep = image.representations.first else { return .failed("no image representation") }
            let repProxy = RuntimeObject(rep)
            guard repProxy.responds(to: vectorGlyphSelector) else { return .bitmapOnly }
            let vg: NSObject
            do {
                let resolved: NSObject? = try repProxy.read(vectorGlyphSelector)
                guard let resolved else { return .failed("vectorGlyph nil") }
                vg = resolved
            } catch {
                return .failed("vectorGlyph dispatch failed: \(error)")
            }
            let pdfData = NSMutableData()
            guard let consumer = CGDataConsumer(data: pdfData) else { return .failed("consumer nil") }
            var box = CGRect(x: 0, y: 0, width: 2048, height: 2048)
            guard let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return .failed("ctx nil") }
            ctx.beginPDFPage(nil)
            ctx.setFillColor(NSColor.black.cgColor)
            do {
                let ctxPtr = unsafe Unmanaged.passUnretained(ctx).toOpaque()
                try withExtendedLifetime(ctx) {
                    try RuntimeObject(vg)
                        .send(
                            drawInContextSelector,
                            unsafe ObjCCGContext(rawPointer: UnsafeRawPointer(ctxPtr))
                        )
                }
            } catch {
                ctx.endPDFPage()
                ctx.closePDF()
                return .failed("drawInContext: failed: \(error)")
            }
            ctx.endPDFPage()
            ctx.closePDF()
            return .pdf(Array(pdfData as Data))
        }

        private static func parseNSWeight(_ s: String) -> NSFont.Weight {
            switch s {
                case "ultralight": .ultraLight
                case "thin": .thin
                case "light": .light
                case "medium": .medium
                case "semibold": .semibold
                case "bold": .bold
                case "heavy": .heavy
                case "black": .black
                default: .regular
            }
        }

        private static func parseNSScale(_ s: String) -> NSImage.SymbolScale {
            switch s {
                case "small": .small
                case "large": .large
                default: .medium
            }
        }

        static func inventoryExistingSVGs(in root: String) -> Set<String> {
            var out: Set<String> = []
            guard let enumerator = FileManager.default.enumerator(atPath: root) else { return out }
            while let rel = enumerator.nextObject() as? String {
                if rel.hasSuffix(".svg") { out.insert("\(root)/\(rel)") }
            }
            return out
        }

        static func recordRenderFlags(
            scope: String,
            variantsCount: Int,
            bitmapNames: Set<String>,
            failedBySymbol: [String: [String]],
            on connection: SQLiteConnection
        ) throws -> (wholeUnsupported: Int, partialUnsupported: Int) {
            var whole = 0
            var partial = 0
            try connection.transaction {
                for name in bitmapNames {
                    try connection.execute(
                        "UPDATE sf_symbols SET bitmap_only = 1, updated_at = datetime('now') WHERE scope = ? AND name = ?",
                        bindings: [.text(scope), .text(name)]
                    )
                }
                for (name, failedVariants) in failedBySymbol {
                    if failedVariants.count >= variantsCount {
                        try connection.execute(
                            "UPDATE sf_symbols SET render_unsupported = 1, updated_at = datetime('now') WHERE scope = ? AND name = ?",
                            bindings: [.text(scope), .text(name)]
                        )
                        whole += 1
                    } else if !failedVariants.isEmpty {
                        let json = "[\(failedVariants.sorted().map { "\"\($0)\"" }.joined(separator: ","))]"
                        try connection.execute(
                            "UPDATE sf_symbols SET unsupported_variants = ?, updated_at = datetime('now') WHERE scope = ? AND name = ?",
                            bindings: [.text(json), .text(scope), .text(name)]
                        )
                        partial += 1
                    }
                }
            }
            return (whole, partial)
        }

        static func writeMetaJSON(
            to url: URL,
            variants: [Variant],
            rendered: Int,
            skipped: Int,
            failed: Int
        ) throws {
            let varList = variants.map { "{\"weight\":\"\($0.weight)\",\"scale\":\"\($0.scale)\"}" }
                .joined(separator: ",")
            let iso = ISO8601DateFormatter().string(from: Date())
            let json = """
                {
                  "rendererVersion": \(rendererVersion),
                  "pointSize": 128,
                  "variants": {
                    "public": [\(varList)],
                    "private": [\(varList)]
                  },
                  "builtAt": "\(iso)",
                  "counts": { "rendered": \(rendered), "skipped": \(skipped), "failed": \(failed) }
                }
                """
            try Data(json.utf8).write(to: url, options: .atomic)
        }
    }
#endif
