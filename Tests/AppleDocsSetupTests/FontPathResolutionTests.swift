import AppleDocsCommands
import AppleDocsStorage
import Foundation
import Testing

@Suite("Relocatable Apple Font Path Resolution")
struct FontPathResolutionTests {
    @Test("resolves relocated CI-runner font paths relative to active resourcesDirectory")
    func resolvesRelocatedCIRunnerPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-font-reloc-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let fontDir = root.appendingPathComponent("fonts/extracted/sf-pro", isDirectory: true)
        try FileManager.default.createDirectory(at: fontDir, withIntermediateDirectories: true)
        let fontURL = fontDir.appendingPathComponent("SF-Pro-Text-Regular.otf")
        let sfntBytes = Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        try sfntBytes.write(to: fontURL)

        let dbPath = root.appendingPathComponent("corpus.db").path
        let store = try CorpusStore(path: dbPath, options: .readWrite)
        defer { store.close() }
        try store.connection.execute(
            """
            INSERT INTO apple_font_families (id, display_name, category, status)
            VALUES ('sf-pro', 'SF Pro', 'sans-serif', 'downloaded')
            """
        )
        try store.connection.execute(
            """
            INSERT INTO apple_font_files (id, family_id, file_name, file_path, format)
            VALUES ('sfpro-reg', 'sf-pro', 'SF-Pro-Text-Regular.otf',
                    '/srv/runner/work/apple-docs/darwin-assets/resources/fonts/extracted/sf-pro/SF-Pro-Text-Regular.otf',
                    'otf')
            """
        )

        let read = try AssetRenderService.readFontFile(
            fontID: "sfpro-reg",
            resourcesDirectory: root.path,
            on: store.connection
        )
        #expect(read.mimeType == "font/otf")
        #expect(read.bytes == Array(sfntBytes))
    }

    @Test("resolves relative font paths and blocks traversal outside resourcesDirectory")
    func resolvesRelativeAndRejectsTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-font-rel-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let fontDir = root.appendingPathComponent("fonts/extracted/sf-mono", isDirectory: true)
        try FileManager.default.createDirectory(at: fontDir, withIntermediateDirectories: true)
        let fontURL = fontDir.appendingPathComponent("SF-Mono-Regular.otf")
        try Data([0x4F, 0x54, 0x54, 0x4F]).write(to: fontURL)

        let resolved = try #require(
            AssetRenderService.resolveFontFilePath(
                storedPath: "fonts/extracted/sf-mono/SF-Mono-Regular.otf",
                familyID: "sf-mono",
                fileName: "SF-Mono-Regular.otf",
                resourcesDirectory: root.path
            )
        )
        #expect(URL(fileURLWithPath: resolved).standardizedFileURL == fontURL.standardizedFileURL)

        let traversal = AssetRenderService.resolveFontFilePath(
            storedPath: "../../etc/passwd",
            familyID: "../etc",
            fileName: "passwd",
            resourcesDirectory: root.path
        )
        #expect(traversal == nil)

        let absoluteEscape = AssetRenderService.resolveFontFilePath(
            storedPath: "/etc/passwd",
            familyID: nil,
            fileName: nil,
            resourcesDirectory: root.path
        )
        #expect(absoluteEscape == nil)
    }

    @Test("hbViewArguments isolates user text via --text= and separates fontFilePath with -- (CWE-88)")
    func hbViewArgumentsPreventOptionInjection() {
        let args = AssetRenderService.hbViewArguments(
            fontFilePath: "/srv/fonts/SF.otf",
            text: "--output-file=/tmp/pwned.svg\0extra",
            size: 48
        )
        #expect(args.contains("--text=--output-file=/tmp/pwned.svgextra"))
        #expect(!args.contains("--output-file=/tmp/pwned.svg"))
        guard let dashDash = args.firstIndex(of: "--") else {
            Issue.record("expected -- option terminator")
            return
        }
        #expect(args[dashDash + 1] == "/srv/fonts/SF.otf")
    }
}
