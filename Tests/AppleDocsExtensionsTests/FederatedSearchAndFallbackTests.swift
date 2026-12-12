import AemiJSONCore
import AppleDocsCommands
import AppleDocsCore
import AppleDocsExtensions
import AppleDocsMCP
import AppleDocsStorage
import Foundation
import OrderedCollections
import Testing

@Suite("Federated Search, Local-DB Fallback & Federated MCP")
struct FederatedSearchAndFallbackTests {
    @Test func `RRF ranker merges batches, preserves exact matches, and disambiguates collisions`() {
        let officialBatch = FederatedSearchRanker.SourceBatch(
            origin: "official",
            isExtension: false,
            results: [
                .object(["title": .string("Client"), "path": .string("network/client")]),
                .object(["title": .string("SharedName"), "path": .string("shared/item")])
            ]
        )
        let extBatch = FederatedSearchRanker.SourceBatch(
            origin: "ext:my-app",
            isExtension: true,
            results: [
                .object(["title": .string("SharedName"), "path": .string("shared/item")]),
                .object(["title": .string("LocalRouter"), "path": .string("myapp/localrouter")])
            ]
        )

        let merged = FederatedSearchRanker.merge(
            batches: [officialBatch, extBatch],
            query: "SharedName",
            localBoost: 1.15,
            limit: 10
        )
        #expect(merged.count == 4)
        // Exact match with local boost ranks first and gets disambiguated path `ext:my-app/shared/item`
        if case .object(let first) = merged[0] {
            #expect(first["origin"] == .string("ext:my-app"))
            #expect(first["path"] == .string("ext:my-app/shared/item"))
        } else {
            Issue.record("expected JSON object at index 0")
        }
        // Official exact match ranks second with clean path `shared/item`
        if case .object(let second) = merged[1] {
            #expect(second["origin"] == .string("official"))
            #expect(second["path"] == .string("shared/item"))
        } else {
            Issue.record("expected JSON object at index 1")
        }
    }

    @Test func `user config persists remote, offline, timeout, and local-boost with validation`() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ad-cfg-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }

        var cfg = AppleDocsUserConfig()
        try cfg.setValue("https://apple-docs.everest.mt/", forKey: "remote")
        #expect(cfg.remote == "https://apple-docs.everest.mt")
        try cfg.setValue("1.3", forKey: "local-boost")
        try cfg.setValue("4.5", forKey: "remote-timeout")
        try cfg.setValue("120", forKey: "cache-ttl")
        try cfg.setValue("true", forKey: "prefer-local-db")
        try cfg.setValue("15", forKey: "default-limit")
        try cfg.setValue("local", forKey: "default-scope")
        try cfg.setValue("false", forKey: "auto-sync-project")
        try cfg.save(configDirectory: dir)

        let loaded = AppleDocsUserConfig.load(configDirectory: dir, dataDirectory: dir + "-legacy")
        #expect(loaded == cfg)
        let xdgPath = AppleDocsUserConfig.configPath(environment: ["XDG_CONFIG_HOME": "/tmp/xdg-test"])
        #expect(xdgPath == "/tmp/xdg-test/apple-docs/config.json")

        #expect(throws: ConfigError.self) {
            try cfg.setValue("ftp://bad", forKey: "remote")
        }
        #expect(throws: ConfigError.unknownKey("bogus")) {
            try cfg.setValue("x", forKey: "bogus")
        }
    }

    @Test func `falls back to local whole DB when remote is offline and merges local extensions in MCP`() async throws {
        let workDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ad-fed-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: workDir) }

        // 1. Seed a mini "official whole DB"
        let officialDB = "\(workDir)/official.db"
        try seedOfficialDB(at: officialDB)

        // 2. Seed a local Swift project extension
        let projectDir = "\(workDir)/MyKit"
        let swiftPath = "\(projectDir)/Sources/MyKit/QuantumCache.swift"
        try FileManager.default.createDirectory(
            atPath: "\(projectDir)/Sources/MyKit",
            withIntermediateDirectories: true
        )
        try """
        /// In-memory quantum-safe cache for session tickets.
        public struct QuantumCache: Sendable {}
        """
        .write(toFile: swiftPath, atomically: true, encoding: .utf8)
        let syncReport = try ExtensionManager.syncProject(
            at: projectDir,
            explicitID: try ExtensionID("my-kit")
        )
        #expect(syncReport.totalDocuments == 1)

        // 3. Configure FederatedCorpusService with an unreachable remote URL + local whole DB fallback + project extension
        let config = FederatedCorpusConfiguration(
            databasePath: officialDB,
            remoteURL: "http://127.0.0.1:1",  // guaranteed connection refused -> triggers local fallback!
            offline: false,
            remoteTimeoutSeconds: 0.5,
            localBoost: 1.15,
            dataDirectory: "\(workDir)/home",
            projectDirectory: projectDir,
            autoSyncProject: false
        )
        let service = try FederatedCorpusService(configuration: config)
        let dispatcher = MCPServerDispatcher(federated: service)
        defer { Task { await dispatcher.close() } }

        let searchText = try await callToolText(
            dispatcher,
            id: 1,
            name: "search_docs",
            argsJSON: #"{"query":"cache","limit":10}"#
        )
        let parsedResult = try AemiJSON.parse(Array(searchText.utf8)).root
        let origins = Set((parsedResult["results"].array ?? []).compactMap { $0["origin"].string })
        #expect(origins.contains("official"))
        #expect(origins.contains("ext:my-kit"))
        let warnings = parsedResult["warnings"].array?.compactMap(\.string) ?? []
        #expect(warnings.contains { $0.contains("fell back to local database") })

        let readText = try await callToolText(
            dispatcher,
            id: 2,
            name: "read_doc",
            argsJSON: #"{"path":"ext:my-kit/mykit/quantumcache"}"#
        )
        #expect(readText.contains("QuantumCache"))
        #expect(readText.contains("quantum-safe cache"))

        let listText = try await callToolText(dispatcher, id: 3, name: "list_frameworks", argsJSON: "{}")
        #expect(listText.contains("swiftui"))
        #expect(listText.contains("mykit"))
    }

    private func seedOfficialDB(at path: String) throws {
        let store = try CorpusStore(path: path, options: .readWrite)
        defer { store.close() }
        let key = try DocumentKey("swiftui/urlcache")
        let doc = DocumentRecord(
            key: key,
            sourceType: .appleDocC,
            title: "URLCache",
            kind: "symbol",
            role: "symbol",
            roleHeading: "Class",
            framework: "swiftui",
            language: "swift",
            abstractText: "Maps URL requests to cached response objects in memory and on disk.",
            urlDepth: 1
        )
        let docID = try store.upsertDocument(doc)
        try store.replaceSections(
            forDocumentID: docID,
            sections: [
                DocumentSectionRecord(
                    sectionKind: "content",
                    heading: "Overview",
                    contentText: "Official Apple URLCache documentation for response caching.",
                    sortOrder: 0
                )
            ],
            document: doc
        )
        try store.connection.execute(
            "INSERT OR REPLACE INTO crawl_state (root_slug, path, status, depth) VALUES ('swiftui', 'swiftui/urlcache', 'done', 1)"
        )
        try store.upsertRoot(
            CorpusRootRecord(
                slug: "swiftui",
                displayName: "SwiftUI",
                kind: "framework",
                sourceType: .appleDocC,
                seedPath: "swiftui",
                pageCount: 1,
                status: "active"
            )
        )
    }

    private func callToolText(
        _ dispatcher: MCPServerDispatcher,
        id: Int,
        name: String,
        argsJSON: String
    ) async throws -> String {
        let req =
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)","arguments":\#(argsJSON)}}"#
        let bytes = try #require(await dispatcher.handleRawPayload(Array(req.utf8)))
        return try AemiJSON.parse(bytes).root["result"]["content"][index: 0]["text"].string ?? ""
    }
}
