import AemiVector
import AppleDocsStorage
import Foundation
import Testing

@testable import AppleDocsSearch

@Suite("ChunkVectorStore TurboQuant sidecar integration")
struct TurboQuantChunkStoreTests {
    private static func makeAnisotropic(count: Int, dim: Int, seed: UInt64) -> [[Float]] {
        var state = seed
        let bias = (0 ..< dim).map { Float(0.6) + ($0 % 9 == 0 ? Float(0.75) : 0) }
        return (0 ..< count)
            .map { _ in
                var v = (0 ..< dim)
                    .map { i -> Float in
                        state &+= 0x9E37_79B9_7F4A_7C15
                        var z = state
                        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                        z ^= (z >> 31)
                        let u = Float(Int64(bitPattern: z >> 1) % 2001 - 1000) / 1000.0
                        return bias[i] + u * 0.25
                    }
                let inv = 1.0 / v.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
                for i in 0 ..< dim { v[i] *= inv }
                return v
            }
    }

    @Test func `ChunkVectorStore sidecar .atq accelerates SemanticCandidates and improves recall over 1-bit BBQ`()
        throws
    {
        let db = try SQLiteConnection(path: ":memory:")
        try db.execute("CREATE TABLE snapshot_meta (key TEXT PRIMARY KEY, value TEXT)")
        try db.execute("INSERT INTO snapshot_meta VALUES ('embed_dims', '256')")
        try db.execute(
            "CREATE TABLE document_chunks (chunk_id INTEGER PRIMARY KEY, document_id INTEGER NOT NULL, ord INTEGER NOT NULL, vec_bin BLOB NOT NULL, vec_q8 BLOB)"
        )

        let dim = 256
        let count = 400
        let vectors = Self.makeAnisotropic(count: count, dim: dim, seed: 0xAD0C_5741_0001)
        let queries = Self.makeAnisotropic(count: 20, dim: dim, seed: 0xAD0C_5741_0002)
        for (i, v) in vectors.enumerated() {
            var bits = [UInt8](repeating: 0, count: dim / 8)
            for j in 0 ..< dim where v[j] >= 0 { bits[j >> 3] |= UInt8(1 << (j & 7)) }
            try db.execute(
                "INSERT INTO document_chunks (chunk_id, document_id, ord, vec_bin) VALUES (?, ?, 0, ?)",
                bindings: [.integer(Int64(i + 1)), .integer(Int64(1000 + i)), .blob(bits)]
            )
        }

        let tq = try TurboQuantIndex.build(
            vectors: vectors,
            ids: (0 ..< count).map { UInt64($0) },
            bitWidth: 4,
            centered: true,
            includeSignPlane: false
        )
        let sidecar = "/tmp/apple-docs-tq-test-\(ProcessInfo.processInfo.processIdentifier).atq"
        defer { try? FileManager.default.removeItem(atPath: sidecar) }
        try tq.writeAtomically(toPath: sidecar)

        let baseStore = try #require(try ChunkVectorStore.load(from: db))
        let tqStore = try #require(try ChunkVectorStore.load(from: db, turboQuantSidecarPath: sidecar))
        #expect(baseStore.turboQuant == nil)
        #expect(tqStore.turboQuant?.count == count)

        var bbqHits = 0
        var tqHits = 0
        let k = 10
        for q in queries {
            var exact: [(Int64, Float)] = []
            exact.reserveCapacity(count)
            for (idx, v) in vectors.enumerated() {
                var dot: Float = 0
                for d in 0 ..< dim { dot += q[d] * v[d] }
                exact.append((Int64(1000 + idx), dot))
            }
            exact.sort { $0.1 > $1.1 }
            let gt = Set(exact.prefix(k).map(\.0))
            bbqHits +=
                Set(SemanticCandidates.candidates(query: q, store: baseStore, topK: k, on: db).map(\.documentID))
                .intersection(gt).count
            tqHits +=
                Set(SemanticCandidates.candidates(query: q, store: tqStore, topK: k, on: db).map(\.documentID))
                .intersection(gt).count
        }
        let bbqR10 = Double(bbqHits) / Double(queries.count * k)
        let tqR10 = Double(tqHits) / Double(queries.count * k)
        #expect(tqR10 > bbqR10 + 0.25)
        #expect(tqR10 > 0.80)
    }
}
