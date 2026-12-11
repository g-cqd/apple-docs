import AemiVector
public import AppleDocsStorage
import Foundation

extension ChunkVectorStore {
    /// Streams `document_chunks.vec_i8` (`dim` signed int8s + trailing little-endian FP32 scale) in
    /// the exact `(document_id, ord)` order used by ``load(from:turboQuantSidecarPath:)``,
    /// builds a centered `TurboQuantIndex` in two O(dim)-memory streaming passes, and atomically writes
    /// a CRC32C-verified `.atq` sidecar at `path`.
    ///
    /// Returns the number of chunks indexed into the sidecar.
    @discardableResult
    public static func buildTurboQuantSidecar(
        from connection: SQLiteConnection,
        toPath path: String,
        bitWidth: Int = 4,
        centered: Bool = true,
        includeSignPlane: Bool = false
    ) throws -> Int {
        let dimsRaw = try connection.queryOne("SELECT value FROM snapshot_meta WHERE key = 'embed_dims'")?.text(at: 0)
        guard let dims = dimsRaw.flatMap(Int.init), dims >= 8, dims % 8 == 0 else {
            throw VectorQuantError.invalidDimension(dimsRaw.flatMap(Int.init) ?? 0)
        }
        let expectedPayload = dims + 4
        let binWidth = (dims + 7) / 8
        let sql = "SELECT vec_bin, vec_i8 FROM document_chunks ORDER BY document_id, ord"

        var totalCount = 0
        var centroidSum = [Double](repeating: 0, count: dims)
        var scratch = [Float](repeating: 0, count: dims)

        // Pass 1: stream centroid (and count) in O(dims) RAM — never materialises all float32 vectors at once.
        try connection.forEachRow(sql) { row in
            guard let bits = try? row.optionalBlob(at: 0), bits.count == binWidth else { return }
            if centered, let bytes = try? row.optionalBlob(at: 1), bytes.count == expectedPayload {
                decodeInt8(bytes, into: &scratch, dims: dims)
                for i in 0 ..< dims { centroidSum[i] += Double(scratch[i]) }
            }
            totalCount += 1
        }
        guard totalCount > 0 else { throw VectorQuantError.invalidSampleCount(0) }

        let centroid: [Float]? =
            if centered {
                centroidSum.map { Float($0 / Double(totalCount)) }
            } else {
                nil
            }
        var index = try TurboQuantIndex(
            dimension: dims,
            bitWidth: bitWidth,
            centroid: centroid,
            includeSignPlane: includeSignPlane
        )
        index.reserveCapacity(totalCount)

        // Pass 2: stream vectors into `TurboQuantIndex` keyed by dense chunk index `0 ..< totalCount`.
        var slot: UInt64 = 0
        try connection.forEachRow(sql) { row in
            guard let bits = try? row.optionalBlob(at: 0), bits.count == binWidth else { return }
            if let bytes = try? row.optionalBlob(at: 1), bytes.count == expectedPayload {
                decodeInt8(bytes, into: &scratch, dims: dims)
            } else {
                for i in 0 ..< dims { scratch[i] = 0 }
            }
            try index.add(scratch, id: slot)
            slot += 1
        }
        try index.writeAtomically(toPath: path)
        return totalCount
    }

    private static func decodeInt8(_ payload: [UInt8], into out: inout [Float], dims: Int) {
        let bits =
            UInt32(payload[dims])
            | (UInt32(payload[dims + 1]) << 8)
            | (UInt32(payload[dims + 2]) << 16)
            | (UInt32(payload[dims + 3]) << 24)
        let scale = Float(bitPattern: bits)
        for i in 0 ..< dims {
            out[i] = Float(Int8(bitPattern: payload[i])) * scale
        }
    }
}
