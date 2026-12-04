import AemiHTTP
import AemiJSONCore
import AppleDocsCore
import AppleDocsStorage
import AppleDocsWeb
import Foundation
import Testing

@Suite("Web Bun-Parity Routes & Discovery Headers (Stage 3)")
struct WebBunParityTests {
    private func makeFixture(in dir: URL) throws -> WebHTTPResponder {
        let symbolsDir = dir.appendingPathComponent("symbols/public/bold-large", isDirectory: true)
        try FileManager.default.createDirectory(at: symbolsDir, withIntermediateDirectories: true)
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" data-v="bold"/>"#.utf8)
            .write(to: symbolsDir.appendingPathComponent("star.fill.svg"))

        let fontURL = dir.appendingPathComponent("NewYork.ttf")
        try Data([0x00, 0x01, 0x00, 0x00]).write(to: fontURL)

        let dbPath = dir.appendingPathComponent("corpus.db").path
        let store = try CorpusStore(path: dbPath, options: .readWrite)
        try seedCorpus(store: store, fontPath: fontURL.path)
        store.close()
        return WebHTTPResponder(
            databasePath: dbPath,
            resourcesDirectory: dir.path,
            site: WebSiteConfiguration(baseURL: "https://apple-docs.example")
        )
    }

    private func seedCorpus(store: CorpusStore, fontPath: String) throws {
        try store.upsertRoot(
            CorpusRootRecord(slug: "swiftui", displayName: "SwiftUI", kind: "framework", sourceType: .appleDocC)
        )
        _ = try store.upsertDocument(
            DocumentRecord(
                key: try DocumentKey("swiftui"),
                sourceType: .appleDocC,
                title: "SwiftUI",
                kind: "collection",
                role: "collection",
                roleHeading: "Framework",
                framework: "swiftui",
                abstractText: "Declarative UI."
            )
        )
        _ = try store.upsertDocument(
            DocumentRecord(
                key: try DocumentKey("swiftui/navigationstack"),
                sourceType: .appleDocC,
                title: "NavigationStack",
                kind: "symbol",
                role: "symbol",
                roleHeading: "Structure",
                framework: "swiftui",
                abstractText: "A view that displays a root view."
            )
        )
        try store.connection.execute(
            "INSERT INTO document_relationships (from_key, to_key, relation_type, sort_order) VALUES ('swiftui', 'swiftui/navigationstack', 'child', 0)"
        )
        try store.connection.execute("INSERT INTO framework_synonyms (canonical, alias) VALUES ('swiftui', 'sui')")
        try store.connection.execute(
            """
            INSERT INTO sf_symbols (name, scope, categories_json, keywords_json, aliases_json, order_index)
            VALUES ('star.fill', 'public', '["multicolor"]', '["favorite"]', '[]', 10)
            """
        )
        try store.connection.execute(
            "INSERT INTO apple_font_families (id, display_name) VALUES ('new-york', 'New York')"
        )
        try store.connection.execute(
            """
            INSERT INTO apple_font_files (id, family_id, file_name, file_path, format, size)
            VALUES ('ny-1', 'new-york', 'NewYork.ttf', ?, 'ttf', 4)
            """,
            bindings: [.text(fontPath)]
        )
    }

    private func get(_ responder: WebHTTPResponder, _ path: String) async -> ServerResponse {
        await responder.respond(
            to: HTTPRequest(method: .get, scheme: "https", authority: "apple-docs.example", path: path),
            body: .collected([]),
            context: RequestContext()
        )
    }

    @Test("serves /docs/<key>/, /docs/<key>.md, /opensearch.xml, /llms.txt, and Link/Content-Signal headers")
    func docsMarkdownAndDiscovery() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-web-p1-\(UUID().uuidString)"
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        let responder = try makeFixture(in: dir)
        defer { Task { await responder.close() } }

        let htmlResp = await get(responder, "/docs/swiftui/navigationstack/")
        #expect(htmlResp.head.status == .ok)
        let htmlBody = String(decoding: htmlResp.body, as: UTF8.self)
        #expect(htmlBody.contains("NavigationStack"))
        #expect(htmlBody.contains(#"type="application/ld+json""#))
        #expect(htmlBody.contains("BreadcrumbList"))
        #expect(htmlResp.head.headerFields[.contentSignal] == WebHTTPResponder.contentSignalHeader)
        #expect(htmlResp.head.headerFields[.link] == WebHTTPResponder.discoveryLinks)
        #expect(htmlResp.head.headerFields[.permissionsPolicy]?.contains("camera=()") == true)

        // Framework root renders lazy tree container pointing to /data/frameworks/<slug>/tree.<hash>.json
        let fwResp = await get(responder, "/docs/swiftui/")
        #expect(fwResp.head.status == .ok)
        let fwHTML = String(decoding: fwResp.body, as: UTF8.self)
        #expect(fwHTML.contains(#"id="tree-container" data-tree-src="/data/frameworks/swiftui/tree."#))
        #expect(fwHTML.contains(#"/assets/listing.js"#))

        let mdResp = await get(responder, "/docs/swiftui/navigationstack.md")
        #expect(mdResp.head.status == .ok)
        #expect(mdResp.head.headerFields[.contentType]?.contains("text/markdown") == true)
        #expect(String(decoding: mdResp.body, as: UTF8.self).contains("# NavigationStack"))

        // Search worker & Bun interactive client bundles served
        let worker = await get(responder, "/worker/search-worker.js")
        #expect(worker.head.status == .ok)
        for asset in [
            "style.css", "core.js", "listing.js", "lang-toggle.js", "search-page.js", "symbols-page.js", "fonts-page.js"
        ] {
            let resp = await get(responder, "/assets/\(asset)")
            #expect(resp.head.status == .ok)
        }

        let openSearch = await get(responder, "/opensearch.xml")
        #expect(openSearch.head.status == .ok)
        #expect(String(decoding: openSearch.body, as: UTF8.self).contains("OpenSearchDescription"))

        let llms = await get(responder, "/llms.txt")
        #expect(llms.head.status == .ok)
        #expect(String(decoding: llms.body, as: UTF8.self).contains("/docs/<key>.md"))

        let ready = await get(responder, "/readyz")
        #expect(ready.head.status == .ok)
        #expect(String(decoding: ready.body, as: UTF8.self).contains("\"ready\":true"))
    }

    @Test("highlights code with AemiLexers and renders Swift Book Markdown cleanly")
    func highlightingAndSwiftBookMarkdown() {
        let highlighted = WebCodeHighlighter.renderCodeBlock(
            #"@MainActor struct Demo: View { let s = "hi" }"#,
            language: "swift"
        )
        #expect(highlighted.contains(#"<pre class="shiki"><code class="language-swift">"#))
        #expect(highlighted.contains(#"<span class="hl-k">struct</span>"#))
        #expect(highlighted.contains(#"<span class="hl-s">&quot;hi&quot;</span>"#))
        #expect(!highlighted.contains("style="))

        let swiftBookMD = """
            <!--
            - test: `sample`
            ```swift
            let hidden = 1
            ```
            -->

            > Note: See <doc:TheBasics#Type-Safety-and-Type-Inference> and [`assert(_:)`](https://developer.apple.com/documentation/swift/assert).
            >
            > ```swift
            > let x = <#value#>
            > ```
            """
        let renderedMD = WebHTMLRenderer.renderMarkdownFragment(swiftBookMD)
        #expect(!renderedMD.contains("hidden"))
        #expect(!renderedMD.contains("&lt;!--"))
        #expect(renderedMD.contains("<aside><p><strong>Note:</strong></p>"))
        #expect(renderedMD.contains("The Basics — Type Safety and Type Inference"))
        #expect(
            renderedMD.contains(
                #"<a href="https://developer.apple.com/documentation/swift/assert" rel="noopener noreferrer"><code>assert(_:)</code></a>"#
            )
        )
        #expect(renderedMD.contains(#"<span class="placeholder">value</span>"#))
        #expect(renderedMD.contains(#"<span class="hl-k">let</span>"#))
    }

    @Test("serves /api/filters, /api/search Bun shape, /api/symbols/*, /api/fonts/*, and /data/*")
    func apiAndDataParity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-web-p2-\(UUID().uuidString)"
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        let responder = try makeFixture(in: dir)
        defer { Task { await responder.close() } }

        let filters = try AemiJSON.parse((await get(responder, "/api/filters")).body).root
        #expect(filters["frameworks"][index: 0]["value"].string == "swiftui")
        #expect((filters["kinds"].array ?? []).compactMap(\.string).contains("Structure"))

        let search = try AemiJSON.parse((await get(responder, "/api/search?q=NavigationStack&limit=5")).body).root
        #expect(search["query"].string == "NavigationStack")
        #expect(search["results"][index: 0]["webPath"].string == "swiftui/navigationstack")

        let symSearch = try AemiJSON.parse((await get(responder, "/api/symbols/search?q=star")).body).root
        #expect(symSearch["results"][index: 0]["name"].string == "star.fill")

        let symMeta = try AemiJSON.parse((await get(responder, "/api/symbols/public/star.fill.json")).body).root
        #expect(symMeta["name"].string == "star.fill")

        let symSVG = await get(responder, "/api/symbols/public/star.fill.svg?weight=bold&scale=large")
        #expect(symSVG.head.status == .ok)
        #expect(String(decoding: symSVG.body, as: UTF8.self).contains("bold"))

        let symIndex = try AemiJSON.parse((await get(responder, "/api/symbols/index.json")).body).root
        #expect(symIndex["count"].int == 1)
        #expect(symIndex["symbols"][index: 0]["categories"][index: 0].string == "multicolor")
        #expect(symIndex["symbols"][index: 0]["keywords"][index: 0].string == "favorite")
        #expect(symIndex["symbols"][index: 0]["bitmapOnly"].bool == false)

        let faces = await get(responder, "/api/fonts/faces.css")
        #expect(faces.head.status == .ok)
        #expect(String(decoding: faces.body, as: UTF8.self).contains("apple-docs-new-york-ny-1"))

        let fontFile = await get(responder, "/api/fonts/file/ny-1")
        #expect(fontFile.head.status == .ok)
        #expect(fontFile.body == [0x00, 0x01, 0x00, 0x00])

        let fontZip = await get(responder, "/api/fonts/family/new-york.zip")
        #expect(fontZip.head.status == .ok)
        #expect(fontZip.body.prefix(4) == [0x50, 0x4B, 0x03, 0x04])  // PK\x03\x04 ZIP magic

        let manifest = try AemiJSON.parse((await get(responder, "/data/search/search-manifest.json")).body).root
        #expect(manifest["version"].int == 2)
        #expect(manifest["titleCount"].int == 2)
        let titleFile = try #require(manifest["files"]["title-index"].string)
        let titleIdx = try AemiJSON.parse((await get(responder, "/data/search/\(titleFile)")).body).root
        #expect(titleIdx["v"].int == 2)

        let tree = try AemiJSON.parse((await get(responder, "/data/frameworks/swiftui/tree.abcdef1234.json")).body).root
        #expect(tree["edges"][index: 0]["to_key"].string == "swiftui/navigationstack")
        #expect(tree["docs"]["swiftui/navigationstack"]["href"].string == "/docs/swiftui/navigationstack/")
    }
}
