import AppleDocsCore
import Foundation
import Testing

@Suite("BoundedFileReader")
struct BoundedFileReaderTests {
    @Test("reads data and UTF-8 text within the configured byte cap")
    func readsWithinLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-bounded-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("sample.txt")
        try Data("hello apple-docs".utf8).write(to: file)

        let text = try BoundedFileReader.readUTF8(at: file, maxBytes: 16)
        #expect(text == "hello apple-docs")
    }

    @Test("rejects files exceeding maxBytes with exceedsLimit")
    func rejectsOversizedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-bounded-over-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("big.bin")
        try Data(repeating: 0x41, count: 1_024).write(to: file)

        #expect(throws: BoundedFileReader.ReadError.self) {
            _ = try BoundedFileReader.readData(at: file, maxBytes: 512)
        }
    }
}
