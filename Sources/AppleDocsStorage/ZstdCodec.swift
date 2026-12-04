internal import HTTPZstd
import Synchronization

/// Transparent Zstandard (`zstd`) codec for compressed corpus section & raw payload blobs,
/// supporting both raw Zstandard frames (RFC 8878) and trained shared dictionaries (`ZstdDictionary`
/// from `g-cqd/AemiHTTP`'s `HTTPZstd` — RFC 8878 §5, cutting `document_sections` storage by ~23%).
///
/// Frames beginning with the 4-byte Zstd magic (`28 B5 2F FD`) are inspected via
/// `Zstd.frameDictionaryID(_:)`:
/// - `dictID == 0`: decompressed with standard `Zstd.decompress(_:maxOutputSize:)` (100% backwards-compatible
///   with every existing Bun and Swift snapshot).
/// - `dictID != 0`: decompressed with the registered `ZstdDictionary` loaded from `snapshot_meta`
///   (`sections_zstd_dict`), enforcing `maxDecodedBytes` to prevent decompression bombs.
public enum ZstdCodec: Sendable {
    /// Maximum output size accepted during decompression (16 MiB default — Threat Model T-04).
    public static let defaultMaxDecodedBytes = 16_777_216

    /// Minimum UTF-8 byte length before trying Zstandard section compression.
    public static let minCompressBytes = 96

    /// `snapshot_meta` key storing the optional trained section dictionary (Base64-encoded).
    public static let sectionDictionaryMetaKey = "sections_zstd_dict_b64"

    private static let registeredDicts = Mutex<[UInt32: ZstdDictionary]>([:])

    /// Registers a trained `ZstdDictionary` for transparent decompression of dictionary-coded frames.
    /// Returns the dictionary's RFC 8878 dictionary ID (`0` if invalid/raw-content).
    @discardableResult
    static func registerDictionary(_ dictionary: ZstdDictionary) -> UInt32 {
        let probe = (try? dictionary.compress([0x7B, 0x7D])) ?? []
        let dictID = Zstd.frameDictionaryID(probe)
        if dictID != 0 {
            registeredDicts.withLock { $0[dictID] = dictionary }
        }
        return dictID
    }

    /// Trains a shared `ZstdDictionary` from sample section payloads and registers it for decoding.
    static func trainDictionary(
        from samples: [[UInt8]],
        capacity: Int = 112_640,
        level: Int = Zstd.defaultLevel
    ) throws(SQLiteError) -> ZstdDictionary {
        do {
            let dict = try ZstdDictionary.train(from: samples, capacity: capacity, level: level)
            registerDictionary(dict)
            return dict
        } catch {
            throw .transactionFailed("Zstd dictionary training failed: \(error).")
        }
    }

    /// Digests raw persisted dictionary bytes into a `ZstdDictionary` and registers it for decoding.
    static func loadDictionary(bytes: [UInt8], level: Int = Zstd.defaultLevel) throws(SQLiteError)
        -> ZstdDictionary
    {
        do {
            let dict = try ZstdDictionary(bytes: bytes, level: level)
            registerDictionary(dict)
            return dict
        } catch {
            throw .transactionFailed("Zstd dictionary load failed: \(error).")
        }
    }

    /// Compresses `text` with Zstandard (level 3) when the compressed frame is smaller than the raw UTF-8 bytes.
    public static func encodeSectionText(_ text: String) -> SQLiteValue {
        encodeSectionText(text, dictionary: nil)
    }

    /// Optional variant of ``encodeSectionText(_:)`` for nullable `content_json` columns.
    public static func encodeOptionalSectionText(_ text: String?) -> SQLiteValue {
        encodeOptionalSectionText(text, dictionary: nil)
    }

    static func encodeSectionText(_ text: String, dictionary: ZstdDictionary?) -> SQLiteValue {
        let utf8Count = text.utf8.count
        let minBytes = dictionary == nil ? minCompressBytes : 48
        guard utf8Count >= minBytes else { return .text(text) }
        let raw = Array(text.utf8)
        let compressed: [UInt8]? =
            if let dictionary {
                try? dictionary.compress(raw)
            } else {
                try? Zstd.compress(raw)
            }
        if let compressed, compressed.count < raw.count {
            return .blob(compressed)
        }
        return .text(text)
    }

    static func encodeOptionalSectionText(_ text: String?, dictionary: ZstdDictionary?) -> SQLiteValue {
        guard let text else { return .null }
        return encodeSectionText(text, dictionary: dictionary)
    }

    /// Returns `true` when `bytes` starts with the standard Zstandard frame magic (`0x28 0xB5 0x2F 0xFD`).
    public static func isZstdFrame(_ bytes: [UInt8]) -> Bool {
        Zstd.isFrame(bytes)
    }

    /// Decompresses a Zstandard frame (raw or dictionary-coded) with a strict output cap (`maxDecodedBytes`).
    public static func decompress(
        _ bytes: [UInt8],
        maxDecodedBytes: Int = defaultMaxDecodedBytes
    ) throws(SQLiteError) -> [UInt8] {
        try decompress(bytes, maxDecodedBytes: maxDecodedBytes, dictionary: nil)
    }

    static func decompress(
        _ bytes: [UInt8],
        maxDecodedBytes: Int,
        dictionary: ZstdDictionary?
    ) throws(SQLiteError) -> [UInt8] {
        guard isZstdFrame(bytes) else { return bytes }
        let dictID = Zstd.frameDictionaryID(bytes)
        do {
            if dictID != 0 {
                guard let resolved = dictionary ?? registeredDicts.withLock({ $0[dictID] }) else {
                    throw SQLiteError.transactionFailed("Zstd frame requires unregistered dictionary id \(dictID).")
                }
                return try resolved.decompress(bytes, maxOutputSize: maxDecodedBytes)
            }
            return try Zstd.decompress(bytes, maxOutputSize: maxDecodedBytes)
        } catch let error as SQLiteError {
            throw error
        } catch ZstdError.outputLimitExceeded {
            throw .transactionFailed("Zstd frame exceeds max decoded size (\(maxDecodedBytes) bytes).")
        } catch {
            throw .transactionFailed("Zstd decompression failed: \(error).")
        }
    }

    /// Decodes a `document_sections` TEXT or Zstd-compressed BLOB into a UTF-8 `String`.
    public static func decodeText(
        from value: SQLiteValue,
        maxDecodedBytes: Int = defaultMaxDecodedBytes
    ) throws(SQLiteError) -> String? {
        switch value {
            case .null:
                return nil
            case .text(let string):
                return string
            case .blob(let bytes):
                let decoded =
                    isZstdFrame(bytes)
                    ? try decompress(bytes, maxDecodedBytes: maxDecodedBytes, dictionary: nil) : bytes
                return String(decoding: decoded, as: UTF8.self)
            default:
                throw .typeMismatch(column: 0, expected: "TEXT|BLOB?")
        }
    }
}
