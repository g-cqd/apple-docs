import AppleDocsCore
import AppleDocsStorage
import AppleDocsWeb
import Crypto
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

@Suite("Static site perf & 1:1 parity")
struct StaticSitePerfParityTests {
    private static let siteConfig = WebSiteConfiguration(
        baseURL: "https://docs.example",
        provenance: WebFooterProvenance(
            buildDate: "2026-01-01",
            snapshotTag: "v1.0.0",
            buildMacos: "26.4",
            commitHash: "abcdef0"
        )
    )

    @Test func `1200-doc export matches direct SQLite rendering 1:1, is deterministic, and hardlinks unchanged files`()
        async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apple-docs-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (dbPath, resourcesDir) = try Self.seedScaledCorpus(root: root)
        let out = root.appendingPathComponent("dist").path
        let opts = StaticSiteBuilder.Options(
            limit: 5_000,
            site: Self.siteConfig,
            resourcesDirectory: resourcesDir,
            concurrency: 8,
            precompress: true
        )

        let t0 = ContinuousClock.now
        let coldReport = try await StaticSiteBuilder.build(databasePath: dbPath, outputDirectory: out, options: opts)
        let coldElapsed = t0.duration(to: .now)
        #expect(coldReport.failures == 0)
        #expect(coldReport.pagesExported == 1_206)

        let samplePath = "\(out)/docs/swiftui/symbol-0/index.html"
        let sampleInodeBefore = Self.inode(of: samplePath)
        let sampleZstInodeBefore = Self.inode(of: "\(samplePath).zst")
        let coldSnapshot = try Self.snapshotDirectory(URL(fileURLWithPath: out))
        try Self.verifyDirectRenderParity(databasePath: dbPath, outputDirectory: out)

        let t1 = ContinuousClock.now
        let rebuildReport = try await StaticSiteBuilder.build(databasePath: dbPath, outputDirectory: out, options: opts)
        let rebuildElapsed = t1.duration(to: .now)
        #expect(rebuildReport.failures == 0)
        #expect(rebuildReport.pagesExported == 1_206)

        let rebuildSnapshot = try Self.snapshotDirectory(URL(fileURLWithPath: out))
        #expect(coldSnapshot == rebuildSnapshot)
        #expect(Self.inode(of: samplePath) == sampleInodeBefore)
        #expect(Self.inode(of: "\(samplePath).zst") == sampleZstInodeBefore)

        let coldMs =
            Double(coldElapsed.components.seconds) * 1000
            + Double(coldElapsed.components.attoseconds) / 1e15
        let rebuildMs =
            Double(rebuildElapsed.components.seconds) * 1000
            + Double(rebuildElapsed.components.attoseconds) / 1e15
        print(String(format: "PERF_BENCH: files=%d cold=%.1fms rebuild=%.1fms", coldSnapshot.count, coldMs, rebuildMs))
    }

    @Test func `rebuilding with precompress toggled from false to true emits sidecars cleanly`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apple-docs-tog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (dbPath, resourcesDir) = try Self.seedScaledCorpus(root: root, frameworks: 1, docsPerFramework: 20)
        let out = root.appendingPathComponent("dist").path
        var opts = StaticSiteBuilder.Options(
            framework: "swiftui",
            limit: 50,
            site: Self.siteConfig,
            resourcesDirectory: resourcesDir,
            concurrency: 4,
            precompress: false
        )
        _ = try await StaticSiteBuilder.build(databasePath: dbPath, outputDirectory: out, options: opts)
        #expect(!FileManager.default.fileExists(atPath: "\(out)/docs/swiftui/symbol-0/index.html.zst"))

        opts.precompress = true
        _ = try await StaticSiteBuilder.build(databasePath: dbPath, outputDirectory: out, options: opts)
        #expect(FileManager.default.fileExists(atPath: "\(out)/docs/swiftui/symbol-0/index.html.zst"))
    }
}

extension StaticSitePerfParityTests {
    private static func verifyDirectRenderParity(databasePath: String, outputDirectory: String) throws {
        let store = try CorpusStore(path: databasePath, options: .readOnly)
        defer { store.close() }
        for checkKey in ["swiftui/symbol-0", "swiftui/symbol-0/member-1", "swift-evolution/0105-proposal-5"] {
            let key = try DocumentKey(checkKey)
            let directView = try #require(try WebDocumentView.load(key: key, store: store))
            let directHTML = siteConfig.rooted(
                WebHTMLRenderer.renderDocumentPage(
                    directView,
                    baseURL: siteConfig.baseURL,
                    provenance: siteConfig.provenance
                )
            )
            let exportedHTML = try String(
                contentsOfFile: "\(outputDirectory)/docs/\(checkKey)/index.html",
                encoding: .utf8
            )
            #expect(exportedHTML == directHTML)
        }
    }

    private static func seedScaledCorpus(root: URL, frameworks: Int = 6, docsPerFramework: Int = 200) throws -> (
        dbPath: String, resourcesDir: String
    ) {
        let dbPath = root.appendingPathComponent("corpus.db").path
        let resourcesDir = root.appendingPathComponent("resources", isDirectory: true).path
        let symDir = URL(fileURLWithPath: resourcesDir).appendingPathComponent("symbols/public", isDirectory: true)
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)

        let store = try CorpusStore(path: dbPath, options: .readWrite)
        defer { store.close() }
        let slugs = ["swiftui", "foundation", "uikit", "metal", "swift-evolution", "swift-book"].prefix(frameworks)
        try store.connection.executeScript("BEGIN TRANSACTION;")
        for slug in slugs {
            try seedFramework(slug, count: docsPerFramework, in: store)
        }
        try seedSymbols(count: 60, in: store, symDir: symDir)
        try store.connection.executeScript("COMMIT;")
        return (dbPath, resourcesDir)
    }

    private static func seedFramework(_ slug: String, count: Int, in store: CorpusStore) throws {
        try store.upsertRoot(
            CorpusRootRecord(slug: slug, displayName: slug.capitalized, kind: "framework", pageCount: count)
        )
        for i in 0 ..< count {
            if slug == "swift-evolution" {
                try seedProposal(index: i, in: store)
                continue
            }
            let parentIdx = i / 10
            let keyStr = i % 10 == 0 ? "\(slug)/symbol-\(parentIdx)" : "\(slug)/symbol-\(parentIdx)/member-\(i)"
            let docID = try store.upsertDocument(
                DocumentRecord(
                    key: try DocumentKey(keyStr),
                    title: i % 10 == 0 ? "Symbol\(parentIdx)" : "member\(i)",
                    roleHeading: i % 10 == 0 ? "Structure" : "Instance Property",
                    framework: slug,
                    abstractText: "Abstract for \(keyStr) linking to swiftui/symbol-0."
                )
            )
            try store.replaceSections(
                forDocumentID: docID,
                sections: [
                    DocumentSectionRecord(
                        sectionKind: "discussion",
                        heading: "Overview",
                        contentText:
                            "Use [Symbol0](https://developer.apple.com/documentation/swiftui/symbol-0) and [SE-0101]."
                    )
                ]
            )
            if i > 0, i % 10 != 0 {
                let parentKey = "\(slug)/symbol-\(parentIdx)"
                try store.connection.execute(
                    "INSERT INTO document_relationships (from_key, to_key, relation_type, section, sort_order) VALUES (?, ?, 'child', 'Members', ?)",
                    bindings: [.text(parentKey), .text(keyStr), .integer(Int64(i % 10))]
                )
                try store.connection.execute(
                    "INSERT INTO document_relationships (from_key, to_key, relation_type, section, sort_order) VALUES (?, ?, 'see_also', 'Related', 0)",
                    bindings: [.text(keyStr), .text("swiftui/symbol-0")]
                )
            }
        }
    }

    private static func seedProposal(index i: Int, in store: CorpusStore) throws {
        let num = String(format: "%04d", 100 + i)
        let docID = try store.upsertDocument(
            DocumentRecord(
                key: try DocumentKey("swift-evolution/\(num)-proposal-\(i)"),
                title: "SE-\(num): Feature \(i)",
                roleHeading: "Proposal",
                framework: "swift-evolution",
                abstractText: "Introduces enhancement \(i) referencing [SE-0100]."
            )
        )
        try store.replaceSections(
            forDocumentID: docID,
            sections: [
                DocumentSectionRecord(
                    sectionKind: "discussion",
                    heading: "Introduction",
                    contentText: "See [SE-0100] and [View](https://developer.apple.com/documentation/swiftui/symbol-0)."
                )
            ]
        )
    }

    private static func seedSymbols(count: Int, in store: CorpusStore, symDir: URL) throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><circle cx="8" cy="8" r="6"/></svg>"#
        for i in 0 ..< count {
            let name = "symbol.\(i)"
            try store.connection.execute(
                "INSERT INTO sf_symbols (name, scope, keywords_json, codepoint) VALUES (?, 'public', '[\"test\"]', ?)",
                bindings: [.text(name), .integer(Int64(i + 1))]
            )
            try Data(svg.utf8).write(to: symDir.appendingPathComponent("\(name).svg"))
        }
    }

    private static func snapshotDirectory(_ dir: URL) throws -> [String: String] {
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey])
        else { return [:] }
        var hashes: [String: String] = [:]
        let prefix = dir.standardizedFileURL.path + "/"
        for case let fileURL as URL in enumerator {
            let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let stdPath = fileURL.standardizedFileURL.path
            guard !isDir, stdPath.hasPrefix(prefix) else { continue }
            let rel = String(stdPath.dropFirst(prefix.count))
            if rel == StaticSiteBuilder.markerFileName
                || rel == "data/search/search-manifest.json.zst"
                || rel == "data/search/search-manifest.json.gz"
            {
                continue
            }
            var data = try Data(contentsOf: fileURL)
            if rel == "data/search/search-manifest.json", var text = String(data: data, encoding: .utf8),
                let range = text.range(of: #""generatedAt":"[^"]+""#, options: .regularExpression)
            {
                text.replaceSubrange(range, with: #""generatedAt":"<NORMALIZED>""#)
                data = Data(text.utf8)
            }
            hashes[rel] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return hashes
    }

    private static func inode(of path: String) -> UInt64? {
        var st = stat()
        return stat(path, &st) == 0 ? UInt64(st.st_ino) : nil
    }
}
