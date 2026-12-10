import AemiSearch
public import AemiVector
public import AppleDocsStorage
import Foundation

/// The binary vector index Bun's semantic tier scans (`search/semantic.js` `loadVectors`): chunk vectors
/// (`document_chunks.vec_bin`, ordered by document then chunk) when present, else legacy per-document vectors.
/// Also precomputes per-row bit popcounts via `AemiSearch.BinaryVectorScorer.rowPopcounts` (2 B/chunk ≈ 1.8 MiB
/// for 952k chunks) for zero-reindex asymmetric 4×1-bit BBQ/RaBitQ scoring, and optionally attaches a 2-bit/4-bit
/// `AemiVector.TurboQuantIndex` sidecar (`.atq`) for higher-recall SIMD scoring without SQLite int8 roundtrips.
public final class ChunkVectorStore: Sendable {
    public enum Mode: Sendable {
        case chunk
        case legacy
    }

    public let mode: Mode
    public let dimensions: Int
    public let byteWidth: Int
    /// Row-major packed sign bits, `byteWidth` bytes per entry.
    let packed: [UInt8]
    /// Precomputed popcount of each packed binary row (`count` entries), used by asymmetric 4×1-bit BBQ scoring.
    let popcounts: [UInt16]
    let documentIDs: [Int64]
    /// Chunk row ids (chunk mode) for the int8 rescoring lookup.
    let chunkIDs: [Int64]
    /// Optional 2-bit/4-bit `TurboQuantIndex` sidecar keyed by dense entry index `0 ..< count`.
    public let turboQuant: TurboQuantIndex?

    public var count: Int { documentIDs.count }

    private init(
        mode: Mode,
        dimensions: Int,
        byteWidth: Int,
        packed: [UInt8],
        documentIDs: [Int64],
        chunkIDs: [Int64],
        turboQuant: TurboQuantIndex? = nil
    ) {
        self.mode = mode
        self.dimensions = dimensions
        self.byteWidth = byteWidth
        self.packed = packed
        self.popcounts = BinaryVectorScorer.rowPopcounts(packedCodes: packed, codeByteWidth: byteWidth)
        self.documentIDs = documentIDs
        self.chunkIDs = chunkIDs
        self.turboQuant = turboQuant
    }

    /// Returns a store sharing this store's packed metadata with an attached `TurboQuantIndex`
    /// whose IDs match dense entry indices `0 ..< count` (or returns `self` on dimension/count mismatch).
    public func attaching(turboQuant index: TurboQuantIndex) -> ChunkVectorStore {
        guard index.dimension == dimensions, index.count == count else { return self }
        return ChunkVectorStore(
            mode: mode,
            dimensions: dimensions,
            byteWidth: byteWidth,
            packed: packed,
            documentIDs: documentIDs,
            chunkIDs: chunkIDs,
            turboQuant: index
        )
    }

    /// Loads the store, or `nil` when the corpus has no usable vectors. When `turboQuantSidecarPath` points to a
    /// valid CRC32C-verified `.atq` snapshot matching `(dimensions, count)`, attaches it automatically.
    public static func load(
        from connection: SQLiteConnection,
        turboQuantSidecarPath: String? = nil
    ) throws(SQLiteError) -> ChunkVectorStore? {
        let chunkCount = (try? connection.queryOne("SELECT COUNT(*) FROM document_chunks")?.integer(at: 0)) ?? 0
        let base =
            chunkCount > 0
            ? try loadChunks(from: connection, count: Int(chunkCount))
            : try loadLegacy(from: connection)
        guard let store = base else { return nil }
        if let sidecar = turboQuantSidecarPath,
            let data = FileManager.default.contents(atPath: sidecar),
            let tq = try? TurboQuantIndex(serialized: Array(data))
        {
            return store.attaching(turboQuant: tq)
        }
        return store
    }

    private static func loadChunks(from connection: SQLiteConnection, count: Int) throws(SQLiteError)
        -> ChunkVectorStore?
    {
        let sampleWidth = try connection.queryOne("SELECT length(vec_bin) FROM document_chunks LIMIT 1")?.integer(at: 0)
        let metaDims = (try? connection.queryOne("SELECT value FROM snapshot_meta WHERE key = 'embed_dims'"))
            .flatMap { try? $0?.text(at: 0) }.flatMap { Int($0) }
        let dimensions = metaDims.flatMap { $0 > 0 ? $0 : nil } ?? Int(sampleWidth ?? 0) * 8
        guard dimensions > 0 else { return nil }
        let width = (dimensions + 7) / 8
        let buffers = try pack(
            "SELECT chunk_id, document_id, vec_bin FROM document_chunks ORDER BY document_id, ord",
            capacity: count,
            width: width,
            withChunkIDs: true,
            on: connection
        )
        guard !buffers.documentIDs.isEmpty else { return nil }
        return ChunkVectorStore(
            mode: .chunk,
            dimensions: dimensions,
            byteWidth: width,
            packed: buffers.packed,
            documentIDs: buffers.documentIDs,
            chunkIDs: buffers.chunkIDs
        )
    }

    private static func loadLegacy(from connection: SQLiteConnection) throws(SQLiteError) -> ChunkVectorStore? {
        let width = 64  // VECTOR_BYTES (512 dimensions)
        guard
            let buffers = try? pack(
                "SELECT 0, document_id, vec FROM document_vectors",
                capacity: 0,
                width: width,
                withChunkIDs: false,
                on: connection
            ), !buffers.documentIDs.isEmpty
        else { return nil }
        return ChunkVectorStore(
            mode: .legacy,
            dimensions: width * 8,
            byteWidth: width,
            packed: buffers.packed,
            documentIDs: buffers.documentIDs,
            chunkIDs: []
        )
    }

    /// Streams `(chunk_id, document_id, bits)` rows of `sql` into packed buffers (rows of another width skipped).
    private static func pack(
        _ sql: String,
        capacity: Int,
        width: Int,
        withChunkIDs: Bool,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> (packed: [UInt8], documentIDs: [Int64], chunkIDs: [Int64]) {
        var packed: [UInt8] = []
        var documentIDs: [Int64] = []
        var chunkIDs: [Int64] = []
        packed.reserveCapacity(capacity * width)
        documentIDs.reserveCapacity(capacity)
        if withChunkIDs { chunkIDs.reserveCapacity(capacity) }
        do {
            try connection.forEachRow(sql) { row in
                guard let bits = try? row.optionalBlob(at: 2), bits.count == width else { return }
                packed.append(contentsOf: bits)
                documentIDs.append(try row.integer(at: 1))
                if withChunkIDs { chunkIDs.append(try row.integer(at: 0)) }
            }
        } catch let error as SQLiteError {
            throw error
        } catch {
            throw .closed
        }
        return (packed, documentIDs, chunkIDs)
    }

    /// Entry `index`'s packed sign bits.
    func bits(at index: Int) -> ArraySlice<UInt8> {
        packed[index * byteWidth ..< (index + 1) * byteWidth]
    }
}
