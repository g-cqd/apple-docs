import AppleDocsSetupDarwin
import AppleDocsStorage
import Foundation
import Testing

@Suite("Darwin Apple Fonts Sync & hdiutil Plist Parsing")
struct DarwinAppleFontsSyncTests {
    @Test("parses all mount points from hdiutil attach -plist output (including SLA preamble)")
    func parseHdiutilPlist() {
        let sample = """
            Apple SLA preamble text...
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>system-entities</key>
              <array>
                <dict><key>dev-entry</key><string>/dev/disk4</string></dict>
                <dict><key>mount-point</key><string>/Volumes/SFProFonts</string></dict>
                <dict><key>mount-point</key><string>/Volumes/SFProFonts 1</string></dict>
              </array>
            </dict>
            </plist>
            """
        #expect(
            DarwinDiskImageAdapter.parseMountPoints(fromPlistXML: sample) == [
                "/Volumes/SFProFonts", "/Volumes/SFProFonts 1"
            ]
        )
    }

    @Test("indexes extracted SFNT fonts into apple_font_families & apple_font_files without downloading")
    func indexOfflineExtractedFonts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-fonts-sync-\(UUID().uuidString)"
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let sfProDir = dir.appendingPathComponent("fonts/extracted/sf-pro", isDirectory: true)
        try FileManager.default.createDirectory(at: sfProDir, withIntermediateDirectories: true)
        // Minimal valid TrueType 1.0 SFNT header (00 01 00 00 + 0 tables)
        let sfntBytes: [UInt8] = [0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        try Data(sfntBytes).write(to: sfProDir.appendingPathComponent("SF-Pro-Display-BoldItalic.otf"))

        let dbPath = dir.appendingPathComponent("corpus.db").path
        let store = try CorpusStore(path: dbPath, options: .readWrite)
        defer { store.close() }

        let report = try await DarwinAppleFontsSync.sync(
            into: store,
            resourcesDirectory: dir.path,
            downloadDMGs: false
        )
        #expect(report.families == 8)
        #expect(report.indexedFiles == 1)
        #expect(report.failures.isEmpty)

        let row = try #require(
            try store.connection.queryOne(
                "SELECT family_id, file_name, style_name, weight, variant, italic, format FROM apple_font_files LIMIT 1"
            )
        )
        #expect(try row.text(at: 0) == "sf-pro")
        #expect(try row.text(at: 1) == "SF-Pro-Display-BoldItalic.otf")
        #expect(try row.text(at: 2) == "Bold Italic")
        #expect(try row.text(at: 3) == "Bold")
        #expect(try row.text(at: 4) == "Display")
        #expect(try row.integer(at: 5) == 1)
        #expect(try row.text(at: 6) == "otf")
    }
}
