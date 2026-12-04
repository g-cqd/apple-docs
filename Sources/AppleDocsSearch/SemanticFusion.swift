import AemiSearch
import Foundation

/// Lexical/semantic hybrid fusion using `AemiSearch.HybridRankFusion` (RRF+minMax by default,
/// optional `APPLE_DOCS_FUSION=convex` for Bruch/Gai/Ingber ACM TOIS 2023 Convex Combination or
/// `APPLE_DOCS_FUSION=rrf` for pure rank-only RRF), keeping exact symbol matches pinned at the
/// top and applying MMR diversity via `HybridRankFusion.selectMMR`.
enum SemanticFusion {
    struct SemanticHit {
        let item: SearchResultItem
        let score: Double
        let bits: ArraySlice<UInt8>
    }

    static func fuse(
        lexical: [SearchResultItem],
        semantic: [SemanticHit],
        requestedWindow: Int
    ) -> [SearchResultItem] {
        let environment = ProcessInfo.processInfo.environment
        var results = lexical
        var seen = Set(lexical.map(\.path))
        let lexicalRanked = lexical.map(\.path)
        var lexicalScores: [String: Double] = [:]
        for item in lexical { lexicalScores[item.path] = item.score ?? 0 }
        var semanticRanked: [String] = []
        var semanticScores: [String: Double] = [:]
        var bitsByPath: [String: [UInt8]] = [:]
        for hit in semantic {
            semanticRanked.append(hit.item.path)
            semanticScores[hit.item.path] = hit.score
            bitsByPath[hit.item.path] = Array(hit.bits)
            if seen.insert(hit.item.path).inserted { results.append(hit.item) }
        }
        let rankedLists = [
            HybridRankFusion.RankedList(keys: lexicalRanked, weight: 1.0, scores: lexicalScores),
            HybridRankFusion.RankedList(keys: semanticRanked, weight: 0.6, scores: semanticScores)
        ]
        let mode = environment["APPLE_DOCS_FUSION"] ?? "hybrid"
        let fused: [String: Double] =
            switch mode {
                case "rrf":
                    HybridRankFusion.fuse(rankedLists, k: 60, beta: 0)
                case "convex":
                    HybridRankFusion.fuseConvex(rankedLists, normalization: .theoreticalMax())
                default:
                    HybridRankFusion.fuse(rankedLists, k: 60, beta: 0.5)
            }
        for index in results.indices { results[index].score = fused[results[index].path] ?? 0 }
        results = JSArraySort.sorted(results) { ($1.score ?? 0) - ($0.score ?? 0) }

        let exact = results.filter { $0.matchQuality == "exact" }
        if !exact.isEmpty, exact.count <= 5 {
            var position: [String: Int] = [:]
            for (index, path) in lexicalRanked.enumerated() where position[path] == nil { position[path] = index }
            let orderedExact = JSArraySort.sorted(exact) {
                Double(position[$0.path] ?? Int.max) - Double(position[$1.path] ?? Int.max)
            }
            results = orderedExact + results.filter { $0.matchQuality != "exact" }
        }

        guard environment["APPLE_DOCS_MMR"] != "off", !bitsByPath.isEmpty else { return results }
        let lambda = Double(environment["APPLE_DOCS_MMR_LAMBDA"] ?? "0.7").map { min(1, max(0, $0)) } ?? 0.7
        let window = min(results.count, max(requestedWindow, 20))
        let reordered = HybridRankFusion.selectMMR(
            Array(results[..<window]),
            lambda: lambda,
            vector: { bitsByPath[$0.path] },
            similarity: { BinaryVectorScorer.binarySimilarity($0, $1) }
        )
        return reordered + results[window...]
    }
}
