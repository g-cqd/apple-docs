import AemiSearch
import AemiVector
import AppleDocsKernels
public import AppleDocsStorage
import Foundation

/// Semantic candidate retrieval: asymmetric 4-bit query × 1-bit document BBQ/RaBitQ shortlist
/// (default, powered by `AemiSearch.BinaryVectorScorer.shortlistAsymmetric4Bit`; +12 pts Recall@10
/// over symmetric Hamming with zero re-indexing; `APPLE_DOCS_BBQ=off` reverts to symmetric Hamming),
/// followed by int8 dot-product rescoring, best chunk per document, and top `topK` by score.
public enum SemanticCandidates {
    public struct Candidate: Sendable {
        public let documentID: Int64
        public let distance: Int
        public let score: Double
        /// The winning entry's packed sign bits (for MMR diversity).
        let bits: ArraySlice<UInt8>
    }

    struct Entry: Hashable, Sendable {
        let index: Int
        let distance: Int
    }

    public static func candidates(
        query vector: [Float],
        store: ChunkVectorStore,
        topK: Int = 50,
        on connection: SQLiteConnection
    ) -> [Candidate] {
        guard vector.count == store.dimensions else { return [] }
        let environment = ProcessInfo.processInfo.environment
        let useBBQ = environment["APPLE_DOCS_BBQ"] != "off"
        let queryBits = quantize(vector, dimensions: store.dimensions)
        let bitCount = Double(store.byteWidth * 8)

        if let tq = store.turboQuant, environment["APPLE_DOCS_TQ"] != "off",
            let hits = turboQuantCandidates(
                query: vector,
                queryBits: queryBits,
                store: store,
                tq: tq,
                topK: topK,
                environment: environment
            )
        {
            return hits
        }

        guard store.mode == .chunk else {
            return legacyCandidates(
                query: vector,
                queryBits: queryBits,
                store: store,
                topK: topK,
                useBBQ: useBBQ,
                bitCount: bitCount
            )
        }
        let shortlistSize = clamp(environment["APPLE_DOCS_SEMANTIC_SHORTLIST"], fallback: 200, range: 16 ... 5_000)
        let entries: [Entry] =
            if useBBQ {
                shortlistBBQ(vector, store: store, size: shortlistSize)
                    .map {
                        Entry(index: $0.index, distance: hamming(queryBits[...], store.bits(at: $0.index)))
                    }
            } else {
                shortlist(queryBits, store: store, size: shortlistSize)
            }
        let int8 =
            environment["APPLE_DOCS_RESCORE"] == "off"
            ? [:] : int8Vectors(entries.map { store.chunkIDs[$0.index] }, on: connection)
        var scored: [(index: Int, distance: Int, score: Double)] = []
        scored.reserveCapacity(entries.count)
        for entry in entries {
            var score = 1 - Double(entry.distance) / bitCount
            if let packed = int8[store.chunkIDs[entry.index]], packed.count == store.dimensions + 4 {
                score = dotInt8(vector, packed, dimensions: store.dimensions)
            }
            scored.append((entry.index, entry.distance, score))
        }
        return bestPerDocument(scored, store: store, topK: topK)
    }

    private static func bestPerDocument(
        _ scored: [(index: Int, distance: Int, score: Double)],
        store: ChunkVectorStore,
        topK: Int
    ) -> [Candidate] {
        var order: [Int64] = []
        var best: [Int64: (score: Double, distance: Int, index: Int)] = [:]
        for item in scored {
            let document = store.documentIDs[item.index]
            if let previous = best[document] {
                if item.score > previous.score { best[document] = (item.score, item.distance, item.index) }
            } else {
                order.append(document)
                best[document] = (item.score, item.distance, item.index)
            }
        }
        let candidates = order.compactMap { document -> Candidate? in
            guard let value = best[document] else { return nil }
            return Candidate(
                documentID: document,
                distance: value.distance,
                score: value.score,
                bits: store.bits(at: value.index)
            )
        }
        return Array(JSArraySort.sorted(candidates) { $1.score - $0.score }.prefix(topK))
    }

    private static func turboQuantCandidates(
        query vector: [Float],
        queryBits: [UInt8],
        store: ChunkVectorStore,
        tq: TurboQuantIndex,
        topK: Int,
        environment: [String: String]
    ) -> [Candidate]? {
        let shortlistSize = clamp(environment["APPLE_DOCS_SEMANTIC_SHORTLIST"], fallback: 200, range: 16 ... 5_000)
        let mode: TurboQuantSearchMode =
            if environment["APPLE_DOCS_TQ_MODE"] == "full" || !tq.hasSignPlane {
                .full(rescoreFactor: 4)
            } else {
                .staged(shortlistFactor: 4)
            }
        guard let hits = try? tq.search(query: vector, topK: shortlistSize, mode: mode) else {
            return nil
        }
        let scored = hits.compactMap { hit -> (index: Int, distance: Int, score: Double)? in
            let idx = Int(hit.id)
            guard idx >= 0, idx < store.count else { return nil }
            return (idx, hamming(queryBits[...], store.bits(at: idx)), Double(hit.score))
        }
        return bestPerDocument(scored, store: store, topK: topK)
    }

    private static func legacyCandidates(
        query vector: [Float],
        queryBits: [UInt8],
        store: ChunkVectorStore,
        topK: Int,
        useBBQ: Bool,
        bitCount: Double
    ) -> [Candidate] {
        if useBBQ {
            return shortlistBBQ(vector, store: store, size: topK)
                .map { entry in
                    let bits = store.bits(at: entry.index)
                    return Candidate(
                        documentID: store.documentIDs[entry.index],
                        distance: hamming(queryBits[...], bits),
                        score: Double(entry.score),
                        bits: bits
                    )
                }
        }
        return shortlist(queryBits, store: store, size: topK)
            .map { entry in
                Candidate(
                    documentID: store.documentIDs[entry.index],
                    distance: entry.distance,
                    score: 1 - Double(entry.distance) / bitCount,
                    bits: store.bits(at: entry.index)
                )
            }
    }

    /// `quantizeTo`: bit `i` set when component `i` is `>= 0` (dispatched through `AppleDocsKernels` SIMD).
    static func quantize(_ vector: [Float], dimensions: Int) -> [UInt8] {
        AppleDocsKernels.quantizeSignBits(vector, dimensions: dimensions)
    }

    /// `dotI8`: `Σ q[i]·i8[i]` in double precision, times the trailing little-endian float32 scale.
    static func dotInt8(_ query: [Float], _ packed: [UInt8], dimensions: Int) -> Double {
        AppleDocsKernels.dotInt8(query: query, packedPayload: packed, dimensions: dimensions)
    }

    static func hamming(_ lhs: ArraySlice<UInt8>, _ rhs: ArraySlice<UInt8>) -> Int {
        var distance = 0
        for (left, right) in zip(lhs, rhs) { distance += (left ^ right).nonzeroBitCount }
        return distance
    }

    private static func int8Vectors(_ chunkIDs: [Int64], on connection: SQLiteConnection) -> [Int64: [UInt8]] {
        var out: [Int64: [UInt8]] = [:]
        for start in stride(from: 0, to: chunkIDs.count, by: 500) {
            let batch = chunkIDs[start ..< min(start + 500, chunkIDs.count)]
            let sql =
                "SELECT chunk_id, vec_i8 FROM document_chunks WHERE chunk_id IN ("
                + SQLiteConnection.placeholders(batch.count) + ")"
            for row in (try? connection.query(sql, bindings: batch.map(SQLiteValue.integer))) ?? [] {
                if let id = try? row.integer(at: 0), let bytes = try? row.optionalBlob(at: 1) { out[id] = bytes }
            }
        }
        return out
    }

    private static func clamp(_ raw: String?, fallback: Int, range: ClosedRange<Int>) -> Int {
        guard let raw, let value = Int(raw) else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}
