import AemiHTTP
import AemiJSONCore
import AppleDocsCore
import AppleDocsMCP
import AppleDocsStorage
import Foundation
import Testing

@Suite("MCP Canary Regression Parity (Stage 2)")
struct MCPCanaryParityTests {
    private func call(_ dispatcher: MCPServerDispatcher, _ json: String) async throws -> JSON {
        let response = try #require(await dispatcher.handleRawPayload(Array(json.utf8)))
        return try AemiJSON.parse(response).root
    }

    private func makeFixture(in dir: URL) throws -> MCPServerDispatcher {
        let regularDir = dir.appendingPathComponent("symbols/public", isDirectory: true)
        let boldLargeDir = dir.appendingPathComponent("symbols/public/bold-large", isDirectory: true)
        try FileManager.default.createDirectory(at: boldLargeDir, withIntermediateDirectories: true)
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" data-v="reg"/>"#.utf8)
            .write(to: regularDir.appendingPathComponent("star.fill.svg"))
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" data-v="bold-large"/>"#.utf8)
            .write(to: boldLargeDir.appendingPathComponent("star.fill.svg"))

        let fontURL = dir.appendingPathComponent("fake.ttf")
        try Data([0x00, 0x01, 0x00, 0x00]).write(to: fontURL)

        let dbPath = dir.appendingPathComponent("corpus.db").path
        let store = try CorpusStore(path: dbPath, options: .readWrite)
        try store.connection.execute(
            "INSERT INTO apple_font_families (id, display_name) VALUES ('sf', 'SF Pro')"
        )
        try store.connection.execute(
            """
            INSERT INTO apple_font_files (id, family_id, file_name, file_path, format, size)
            VALUES ('font-1', 'sf', 'fake.ttf', ?, 'ttf', 4)
            """,
            bindings: [.text(fontURL.path)]
        )
        store.close()
        return MCPServerDispatcher(databasePath: dbPath, resourcesDirectory: dir.path)
    }

    @Test("initialize instructions, font resource, symbol weight/scale, and tool schema parity")
    func protocolAndAssetParity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-canary-\(UUID().uuidString)"
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        let dispatcher = try makeFixture(in: dir)
        defer { Task { await dispatcher.close() } }

        let initResp = try await call(
            dispatcher,
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#
        )
        #expect(initResp["result"]["instructions"].string?.contains("search_docs") == true)

        let templates = try await call(dispatcher, #"{"jsonrpc":"2.0","id":2,"method":"resources/templates/list"}"#)
        let uris = (templates["result"]["resourceTemplates"].array ?? []).compactMap { $0["uriTemplate"].string }
        #expect(uris.contains("apple-docs://font/{id}"))

        let fontRes = try await call(
            dispatcher,
            #"{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"apple-docs://font/font-1"}}"#
        )
        #expect(fontRes["result"]["contents"][index: 0]["mimeType"].string == "font/ttf")
        #expect(fontRes["result"]["contents"][index: 0]["blob"].string == "AAEAAA==")

        let sym = try await call(
            dispatcher,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"render_sf_symbol","arguments":{"name":"star.fill","format":"svg","weight":"bold","scale":"large"}}}"#
        )
        let symPayload = try AemiJSON.parse(Array((sym["result"]["content"][index: 0]["text"].string ?? "").utf8)).root
        #expect(symPayload["svg"].string?.contains("bold-large") == true)

        let tools = try await call(dispatcher, #"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#)
        let toolList = tools["result"]["tools"].array ?? []
        let fieldEnum =
            toolList.first { $0["name"].string == "list_taxonomy" }?[
                "inputSchema"
            ]["properties"]["field"]["enum"]
            .array?
            .compactMap(\.string)
        #expect(fieldEnum == ["kind", "role", "docKind", "roleHeading", "sourceType"])
        let searchProps = toolList.first { $0["name"].string == "search_docs" }?["inputSchema"]["properties"]
        #expect(searchProps?["platform"].exists == true)
        #expect(searchProps?["year"].exists == true)
        #expect(searchProps?["track"].exists == true)
    }

    @Test("MCPHTTPResponder handles OPTIONS CORS preflight, Allow on 405, and /readyz")
    func httpParity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "apple-docs-canary-http-\(UUID().uuidString)"
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        let dispatcher = try makeFixture(in: dir)
        defer { Task { await dispatcher.close() } }

        let http = MCPHTTPResponder(dispatcher: dispatcher, allowedOrigins: ["https://mcp.example"])
        var opt = HTTPRequest(method: .options, scheme: "http", authority: "127.0.0.1", path: "/mcp")
        _ = opt.headerFields.setValue("https://mcp.example", for: .origin)
        let optResp = await http.respond(to: opt, body: .collected([]), context: RequestContext())
        #expect(optResp.head.status == .noContent)
        #expect(optResp.head.headerFields[.accessControlAllowOrigin] == "https://mcp.example")

        let getMcp = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1", path: "/mcp")
        let methodResp = await http.respond(to: getMcp, body: .collected([]), context: RequestContext())
        #expect(methodResp.head.status == .methodNotAllowed)
        #expect(methodResp.head.headerFields[.allow] == "POST, OPTIONS")

        let ready = await http.respond(
            to: HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1", path: "/readyz"),
            body: .collected([]),
            context: RequestContext()
        )
        #expect(ready.head.status == .ok)
        #expect(String(decoding: ready.body, as: UTF8.self).contains("\"ready\":true"))
    }
}
