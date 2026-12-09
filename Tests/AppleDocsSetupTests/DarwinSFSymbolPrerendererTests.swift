import AppleDocsCore
import AppleDocsSetupDarwin
import AppleDocsStorage
import Foundation
import Testing

@Suite("SF Symbols PDF->SVG Converter & Prerenderer")
struct DarwinSFSymbolPrerendererTests {
    @Test("converts a minimal vector PDF with alpha-0 cutout into a luminance-masked SVG")
    func pdfToSVGWithCutoutMask() throws {
        // Minimal uncompressed PDF with two fills: solid black square + alpha-0 inner cutout.
        let stream = """
            q
            /GS1 gs
            0 0 100 100 re f
            /GS0 gs
            25 25 50 50 re f
            Q
            """
        let pdf = """
            %PDF-1.4
            1 0 obj << /Type /Page /Resources << /ExtGState << /GS1 << /ca 1 >> /GS0 << /ca 0 >> >> >> /Contents 2 0 R >> endobj
            2 0 obj << /Length \(stream.utf8.count) >>
            stream
            \(stream)
            endstream
            endobj
            """
        let svg = try SymbolPDFToSVG.convert(
            Array(pdf.utf8),
            options: SymbolPDFToSVG.RenderOptions(name: "xmark.circle.fill", pointSize: 128, color: "#000000")
        )
        #expect(svg.contains(#"<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128""#))
        #expect(svg.contains(#"<mask id=""#))
        #expect(svg.contains(#"mask-type="luminance""#))
        #expect(svg.contains(##"fill="#000""##))
        #expect(svg.contains(#"<g mask="url(#"#))
    }

    #if os(macOS)
        @Test("in-process prerenderer renders both regular/medium and bold/large variants of star.fill")
        func prerenderStarFillLive() async throws {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "apple-docs-sym-pre-\(UUID().uuidString)"
            )
            defer { try? FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let dbPath = dir.appendingPathComponent("corpus.db").path
            let store = try CorpusStore(path: dbPath, options: .readWrite)
            defer { store.close() }
            try store.connection.execute(
                "INSERT INTO sf_symbols (name, scope, categories_json, keywords_json, aliases_json) VALUES ('star.fill', 'public', '[]', '[]', '[]')"
            )

            let report = try await DarwinSFSymbolPrerenderer.prerender(
                from: store,
                resourcesDirectory: dir.path,
                scope: "public",
                regularOnly: false,
                concurrency: 2
            )
            #expect(report.symbols == 1)
            #expect(report.rendered == 27)
            #expect(report.failed == 0)

            let regSVG = try BoundedFileReader.readUTF8(
                at: dir.appendingPathComponent("symbols/public/star.fill.svg"),
                maxBytes: 1_048_576
            )
            let boldSVG = try BoundedFileReader.readUTF8(
                at: dir.appendingPathComponent("symbols/public/bold-large/star.fill.svg"),
                maxBytes: 1_048_576
            )
            #expect(regSVG.contains("<path d="))
            #expect(boldSVG.contains("<path d="))
            #expect(regSVG != boldSVG)
        }

        @Test("CoreGlyphs sync excludes renamed aliases from standalone rows and purges stale alias rows")
        func coreGlyphsSyncExcludesRenamedAliases() throws {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "apple-docs-cg-alias-\(UUID().uuidString)"
            )
            defer { try? FileManager.default.removeItem(at: dir) }
            let resources = dir.appendingPathComponent("CoreGlyphs.bundle/Contents/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

            let writePlist: (Any, String) throws -> Void = { obj, rel in
                let data = try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
                try data.write(to: dir.appendingPathComponent("CoreGlyphs.bundle/Contents/\(rel)"))
            }
            try writePlist(["CFBundleShortVersionString": "1.0"], "Info.plist")
            try writePlist(
                ["symbols": ["numbers.rectangle": "2024", "123.rectangle": "2021"]],
                "Resources/name_availability.plist"
            )
            try writePlist(["numbers.rectangle"], "Resources/symbol_order.plist")
            try writePlist(["numbers.rectangle": ["textformatting"]], "Resources/symbol_categories.plist")
            try writePlist(["123.rectangle": "numbers.rectangle"], "Resources/name_aliases.strings")

            let store = try CorpusStore(path: dir.appendingPathComponent("corpus.db").path, options: .readWrite)
            defer { store.close() }
            try store.connection.execute(
                "INSERT INTO sf_symbols (name, scope, categories_json, keywords_json, aliases_json) VALUES ('123.rectangle', 'public', '[]', '[]', '[]')"
            )

            let report = try DarwinCoreGlyphsSync.sync(
                into: store,
                bundlePath: dir.appendingPathComponent("CoreGlyphs.bundle").path,
                scope: "public"
            )
            #expect(report.symbolsSynced == 1)
            let ghost = try store.connection.queryOne("SELECT name FROM sf_symbols WHERE name = '123.rectangle'")
            #expect(ghost == nil)
            let canonical = try store.connection.queryOne(
                "SELECT aliases_json FROM sf_symbols WHERE name = 'numbers.rectangle'"
            )
            #expect(try canonical?.text(at: 0).contains("123.rectangle") == true)
        }
    #endif
}
