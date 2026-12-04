import Foundation
internal import HTTPZstd

/// Trained Zstandard section dictionary persistence & recompression (`snapshot_meta.sections_zstd_dict_b64`).
extension CorpusStore {
    /// Summary returned by ``recompressSectionsWithTrainedDictionary(sampleLimit:dictBytes:batchSize:)``.
    public struct DictionaryCompressionReport: Sendable, Equatable {
        public let dictBytes: Int
        public let dictID: UInt32
        public let rowsProcessed: Int
        public let bytesBefore: Int64
        public let bytesAfter: Int64
    }

    /// Loads any persisted trained section dictionary from `snapshot_meta` and registers it with ``ZstdCodec``.
    @discardableResult
    public static func registerPersistedSectionDictionary(from connection: SQLiteConnection) -> UInt32? {
        guard
            let row = try? connection.queryOne(
                "SELECT value FROM snapshot_meta WHERE key = ?",
                bindings: [.text(ZstdCodec.sectionDictionaryMetaKey)]
            ),
            let b64 = try? row.optionalText(at: 0),
            let data = Data(base64Encoded: b64),
            !data.isEmpty,
            let dict = try? ZstdCodec.loadDictionary(bytes: Array(data))
        else { return nil }
        return ZstdCodec.registerDictionary(dict)
    }

    /// Trains a shared Zstandard dictionary on up to `sampleLimit` existing `document_sections` cells,
    /// stores it in `snapshot_meta`, and recompresses every `content_text` / `content_json` cell in batches.
    public func recompressSectionsWithTrainedDictionary(
        sampleLimit: Int = 4_000,
        dictBytes: Int = 112_640,
        batchSize: Int = 5_000
    ) throws(SQLiteError) -> DictionaryCompressionReport {
        _ = Self.registerPersistedSectionDictionary(from: connection)
        let samples = try collectSectionSamples(limit: sampleLimit)
        let dict = try ZstdCodec.trainDictionary(from: samples, capacity: dictBytes)
        let dictID = ZstdCodec.registerDictionary(dict)
        try connection.execute(
            "INSERT OR REPLACE INTO snapshot_meta (key, value) VALUES (?, ?)",
            bindings: [
                .text(ZstdCodec.sectionDictionaryMetaKey),
                .text(Data(dict.bytes).base64EncodedString())
            ]
        )

        var lastID: Int64 = 0
        var rowsProcessed = 0
        var bytesBefore: Int64 = 0
        var bytesAfter: Int64 = 0
        while true {
            let batch = try connection.query(
                "SELECT id, content_text, content_json FROM document_sections WHERE id > ? ORDER BY id LIMIT ?",
                bindings: [.integer(lastID), .integer(Int64(max(100, batchSize)))]
            )
            guard !batch.isEmpty else { break }
            try recompressBatch(
                batch,
                dict: dict,
                lastID: &lastID,
                rowsProcessed: &rowsProcessed,
                bytesBefore: &bytesBefore,
                bytesAfter: &bytesAfter
            )
        }
        return DictionaryCompressionReport(
            dictBytes: dict.bytes.count,
            dictID: dictID,
            rowsProcessed: rowsProcessed,
            bytesBefore: bytesBefore,
            bytesAfter: bytesAfter
        )
    }

    private func recompressBatch(
        _ batch: [SQLiteRow],
        dict: ZstdDictionary,
        lastID: inout Int64,
        rowsProcessed: inout Int,
        bytesBefore: inout Int64,
        bytesAfter: inout Int64
    ) throws(SQLiteError) {
        do {
            try connection.transaction {
                for row in batch {
                    let rowID = try row.integer(at: 0)
                    lastID = rowID
                    let rawTextCell = try row.value(at: 1)
                    let rawJSONCell = try row.value(at: 2)
                    bytesBefore += Int64(Self.cellByteCount(rawTextCell) + Self.cellByteCount(rawJSONCell))
                    let newText = ZstdCodec.encodeSectionText(
                        try ZstdCodec.decodeText(from: rawTextCell) ?? "",
                        dictionary: dict
                    )
                    let newJSON = ZstdCodec.encodeOptionalSectionText(
                        try ZstdCodec.decodeText(from: rawJSONCell),
                        dictionary: dict
                    )
                    bytesAfter += Int64(Self.cellByteCount(newText) + Self.cellByteCount(newJSON))
                    try connection.execute(
                        "UPDATE document_sections SET content_text = ?, content_json = ? WHERE id = ?",
                        bindings: [newText, newJSON, .integer(rowID)]
                    )
                    rowsProcessed += 1
                }
            }
        } catch let error as SQLiteError {
            throw error
        } catch {
            throw .transactionFailed("\(error)")
        }
    }

    private func collectSectionSamples(limit: Int) throws(SQLiteError) -> [[UInt8]] {
        var samples: [[UInt8]] = []
        samples.reserveCapacity(limit)
        let rows = try connection.query(
            "SELECT content_text, content_json FROM document_sections ORDER BY id LIMIT ?",
            bindings: [.integer(Int64(max(200, limit / 2)))]
        )
        for row in rows where samples.count < limit {
            if let text = try ZstdCodec.decodeText(from: try row.value(at: 0)), text.utf8.count >= 32 {
                samples.append(Array(text.utf8))
            }
            if samples.count < limit,
                let json = try ZstdCodec.decodeText(from: try row.value(at: 1)), json.utf8.count >= 32
            {
                samples.append(Array(json.utf8))
            }
        }
        return samples
    }

    private static func cellByteCount(_ value: SQLiteValue) -> Int {
        switch value {
            case .text(let s): s.utf8.count
            case .blob(let b): b.count
            default: 0
        }
    }
}
