import AppleDocsSetup
public import AppleDocsStorage
import Foundation
import Synchronization

/// Native in-process macOS SF Symbols pre-renderer: renders every indexed public and private SF Symbol
/// across the full 9×3 weight×scale variant matrix (`ultralight…black` × `small|medium|large`) directly
/// via AppKit/CoreGraphics `vectorGlyph.drawInContext:` → ``SymbolPDFToSVG`` with zero external subprocesses,
/// writing theme-neutral opaque-black SVGs atomically to `<resourcesDir>/symbols/<scope>/[<weight>-<scale>/]<name>.svg`
/// plus `meta.json`, and marking `bitmap_only` / `render_unsupported` / `unsupported_variants` in SQLite.
public enum DarwinSFSymbolPrerenderer: Sendable {
    /// Renderer version recorded in `resources/symbols/meta.json` (aligned with Bun `SYMBOL_RENDERER_VERSION`).
    public static let rendererVersion = 8

    public static let weights = [
        "ultralight", "thin", "light", "regular", "medium", "semibold", "bold", "heavy", "black"
    ]
    public static let scales = ["small", "medium", "large"]

    public struct Variant: Sendable, Hashable {
        public let weight: String
        public let scale: String
        public var key: String { "\(weight)/\(scale)" }
    }

    public static let allVariants: [Variant] = weights.flatMap { w in
        scales.map { s in Variant(weight: w, scale: s) }
    }

    public struct PrerenderReport: Sendable, Equatable {
        public let symbols: Int
        public let rendered: Int
        public let skipped: Int
        public let bitmapOnly: Int
        public let unsupported: Int
        public let partialUnsupported: Int
        public let failed: Int
    }

    /// Pre-renders SF Symbols from `store` into `<resourcesDirectory>/symbols/`.
    public static func prerender(
        from store: CorpusStore,
        resourcesDirectory: String,
        scope: String = "all",
        regularOnly: Bool = false,
        concurrency: Int? = nil,
        resetCache: Bool = false
    ) async throws -> PrerenderReport {
        #if os(macOS)
            let requestedConcurrency = concurrency ?? ProcessInfo.processInfo.activeProcessorCount
            let baseDir = URL(fileURLWithPath: resourcesDirectory, isDirectory: true)
                .appendingPathComponent("symbols", isDirectory: true)
            let fm = FileManager.default
            if resetCache { try? fm.removeItem(at: baseDir) }
            try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)

            let scopes: [String] =
                switch scope.lowercased() {
                    case "public": ["public"]
                    case "private": ["private"]
                    default: ["public", "private"]
                }
            let variants = regularOnly ? [Variant(weight: "regular", scale: "medium")] : allVariants
            let workers = max(1, min(requestedConcurrency, 12))
            var totals = PrerenderTotals()
            for sc in scopes {
                try await prerenderOneScope(
                    scope: sc,
                    baseDir: baseDir,
                    variants: variants,
                    workers: workers,
                    store: store,
                    totals: &totals
                )
            }
            try writeMetaJSON(
                to: baseDir.appendingPathComponent("meta.json"),
                variants: variants,
                rendered: totals.rendered,
                skipped: totals.skipped,
                failed: totals.failed
            )
            return PrerenderReport(
                symbols: totals.symbols,
                rendered: totals.rendered,
                skipped: totals.skipped,
                bitmapOnly: totals.bitmapOnly,
                unsupported: totals.unsupported,
                partialUnsupported: totals.partialUnsupported,
                failed: totals.failed
            )
        #else
            _ = (store, resourcesDirectory, scope, regularOnly, concurrency, resetCache)
            throw SetupError.unsupportedOnPlatform(feature: "SF Symbols SVG pre-rendering")
        #endif
    }

    /// Resolves the on-disk SVG path matching Bun's `getPrerenderedSymbolPath` layout.
    public static func svgPath(scopeDir: String, name: String, variant: Variant) -> String {
        if variant.weight == "regular", variant.scale == "medium" { return "\(scopeDir)/\(name).svg" }
        return "\(scopeDir)/\(variant.weight)-\(variant.scale)/\(name).svg"
    }
}

#if os(macOS)
    extension DarwinSFSymbolPrerenderer {
        struct PrerenderTotals {
            var symbols = 0
            var rendered = 0
            var skipped = 0
            var bitmapOnly = 0
            var unsupported = 0
            var partialUnsupported = 0
            var failed = 0
        }

        struct ScopeOutcome: Sendable {
            var rendered = 0
            var skipped = 0
            var failedCount = 0
            var bitmapNames: Set<String> = []
            var failedBySymbol: [String: [String]] = [:]
        }

        struct ScopeJobContext: Sendable {
            let scope: String
            let variants: [Variant]
            let scopeDir: String
            let existing: Set<String>
            let privateBundles: [Bundle]
        }

        enum GlyphRenderResult {
            case pdf([UInt8])
            case bitmapOnly
            case failed(String)
        }

        static func prerenderOneScope(
            scope: String,
            baseDir: URL,
            variants: [Variant],
            workers: Int,
            store: CorpusStore,
            totals: inout PrerenderTotals
        ) async throws {
            let rows = try store.connection.query(
                """
                SELECT name FROM sf_symbols WHERE scope = ? AND bitmap_only = 0
                ORDER BY COALESCE(order_index, 999999), name
                """,
                bindings: [.text(scope)]
            )
            let names = try rows.map { try $0.text(at: 0) }.filter { $0 != "symbols" && $0 != "year_to_release" }
            guard !names.isEmpty else { return }
            totals.symbols += names.count

            let fm = FileManager.default
            let scopeDir = baseDir.appendingPathComponent(scope, isDirectory: true)
            try fm.createDirectory(at: scopeDir, withIntermediateDirectories: true)
            for v in variants where !(v.weight == "regular" && v.scale == "medium") {
                try fm.createDirectory(
                    at: scopeDir.appendingPathComponent("\(v.weight)-\(v.scale)", isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            let privateBundles =
                scope == "private"
                ? DarwinAssetLocator.coreGlyphsPrivateCandidates.compactMap { Bundle(path: $0) }
                : []
            let ctx = ScopeJobContext(
                scope: scope,
                variants: variants,
                scopeDir: scopeDir.path,
                existing: inventoryExistingSVGs(in: scopeDir.path),
                privateBundles: privateBundles
            )
            let outcome = await renderScope(names: names, context: ctx, workers: workers)
            totals.rendered += outcome.rendered
            totals.skipped += outcome.skipped
            totals.bitmapOnly += outcome.bitmapNames.count
            totals.failed += outcome.failedCount

            let marked = try recordRenderFlags(
                scope: scope,
                variantsCount: variants.count,
                bitmapNames: outcome.bitmapNames,
                failedBySymbol: outcome.failedBySymbol,
                on: store.connection
            )
            totals.unsupported += marked.wholeUnsupported
            totals.partialUnsupported += marked.partialUnsupported
        }

        private static func renderScope(
            names: [String],
            context: ScopeJobContext,
            workers: Int
        ) async -> ScopeOutcome {
            let state = Mutex(ScopeOutcome())
            let nextIdx = Mutex(0)
            let pid = ProcessInfo.processInfo.processIdentifier
            await withTaskGroup(of: Void.self) { group in
                for workerID in 0 ..< min(workers, names.count) {
                    group.addTask {
                        var local = ScopeOutcome()
                        while let idx = nextIdx.withLock({ cur -> Int? in
                            guard cur < names.count else { return nil }
                            defer { cur += 1 }
                            return cur
                        }) {
                            renderSymbolVariants(
                                name: names[idx],
                                context: context,
                                tmpSuffix: "\(pid)-\(workerID)",
                                into: &local
                            )
                        }
                        let snapshot = local
                        state.withLock { acc in
                            acc.rendered += snapshot.rendered
                            acc.skipped += snapshot.skipped
                            acc.failedCount += snapshot.failedCount
                            acc.bitmapNames.formUnion(snapshot.bitmapNames)
                            for (k, v) in snapshot.failedBySymbol {
                                acc.failedBySymbol[k, default: []].append(contentsOf: v)
                            }
                        }
                    }
                }
            }
            return state.withLock(\.self)
        }
    }
#endif
