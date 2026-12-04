public import Foundation

/// Size-capped file reader used across `apple-docs` so untrusted, malformed, or unexpectedly
/// oversized files cannot exhaust process memory (CWE-400).
public enum BoundedFileReader: Sendable {
    /// Errors thrown by ``BoundedFileReader``.
    public enum ReadError: Error, Equatable, Sendable, CustomStringConvertible {
        case exceedsLimit(path: String, actualBytes: Int, maxBytes: Int)
        case invalidUTF8(path: String)
        case ioFailure(path: String, detail: String)

        public var description: String {
            switch self {
                case .exceedsLimit(let path, let actual, let limit):
                    "File '\(path)' (\(actual) bytes) exceeds the \(limit)-byte read limit."
                case .invalidUTF8(let path):
                    "File '\(path)' is not valid UTF-8."
                case .ioFailure(let path, let detail):
                    "Unable to read '\(path)': \(detail)"
            }
        }
    }

    /// Reads up to `maxBytes` from `url` via a streaming `FileHandle`, throwing
    /// ``ReadError/exceedsLimit(path:actualBytes:maxBytes:)`` if the file is larger than `maxBytes`.
    public static func readData(at url: URL, maxBytes: Int) throws(ReadError) -> Data {
        let clampedLimit = max(0, maxBytes)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .ioFailure(path: url.path, detail: String(describing: error))
        }
        defer { try? handle.close() }

        var buffer = Data()
        let chunkSize = min(65_536, max(4_096, clampedLimit))
        while true {
            let remaining = clampedLimit - buffer.count
            let toRead = min(chunkSize, remaining + 1)
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: toRead)
            } catch {
                throw .ioFailure(path: url.path, detail: String(describing: error))
            }
            guard let chunk, !chunk.isEmpty else { break }
            if buffer.count + chunk.count > clampedLimit {
                throw .exceedsLimit(
                    path: url.path,
                    actualBytes: buffer.count + chunk.count,
                    maxBytes: clampedLimit
                )
            }
            buffer.append(chunk)
        }
        return buffer
    }

    /// Convenience wrapper over ``readData(at:maxBytes:)`` for file paths.
    public static func readData(atPath path: String, maxBytes: Int) throws(ReadError) -> Data {
        try readData(at: URL(fileURLWithPath: path), maxBytes: maxBytes)
    }

    /// Reads a UTF-8 string up to `maxBytes` from `url`.
    public static func readUTF8(at url: URL, maxBytes: Int) throws(ReadError) -> String {
        let data = try readData(at: url, maxBytes: maxBytes)
        guard let text = String(data: data, encoding: .utf8) else {
            throw .invalidUTF8(path: url.path)
        }
        return text
    }

    /// Convenience wrapper over ``readUTF8(at:maxBytes:)`` for file paths.
    public static func readUTF8(atPath path: String, maxBytes: Int) throws(ReadError) -> String {
        try readUTF8(at: URL(fileURLWithPath: path), maxBytes: maxBytes)
    }
}
