import AppleDocsCore
import AppleDocsStorage
import Foundation
import Testing

@testable import AppleDocsWeb

@Suite("Framework Tree Orphan Re-Attachment & /orphans Catalog")
struct WebOrphanCatalogTests {
    @Test("buildFrameworkTree attaches detached roots (swift-compiler style) and unlinked leaves")
    func buildFrameworkTreeAttachesAllNodes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tree-orph-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try CorpusStore(path: dir.appendingPathComponent("corpus.db").path, options: .readWrite)
        defer { store.close() }

        try store.upsertRoot(
            CorpusRootRecord(slug: "swift-compiler", displayName: "Swift Compiler", kind: "tooling", pageCount: 3)
        )
        for keyStr in [
            "swift-compiler/documentation/diagnostics",
            "swift-compiler/documentation/diagnostics/err1",
            "swift-compiler/unlinked-note"
        ] {
            let key = try DocumentKey(keyStr)
            _ = try store.upsertDocument(
                DocumentRecord(key: key, sourceType: .swiftDocC, title: keyStr, framework: "swift-compiler")
            )
        }
        let diagKey = try DocumentKey("swift-compiler/documentation/diagnostics")
        let errKey = try DocumentKey("swift-compiler/documentation/diagnostics/err1")
        try store.replaceRelationships(
            from: diagKey,
            relationships: [
                DocumentRelationshipRecord(
                    fromKey: diagKey,
                    toKey: errKey,
                    relationType: "child",
                    sortOrder: 0
                )
            ]
        )

        let bytes = try #require(try WebDataCache.buildFrameworkTree(slug: "swift-compiler", on: store.connection))
        let jsonText = String(decoding: bytes, as: UTF8.self)
        #expect(
            jsonText.contains(
                #"{"from_key":"swift-compiler","to_key":"swift-compiler/documentation/diagnostics"}"#
            )
        )
        #expect(
            jsonText.contains(
                #"{"from_key":"swift-compiler/documentation/diagnostics","to_key":"swift-compiler/documentation/diagnostics/err1"}"#
            )
        )
        #expect(
            jsonText.contains(
                #"{"from_key":"swift-compiler","to_key":"swift-compiler/unlinked-note"}"#
            )
        )
    }

    @Test("WebOrphanCatalog summarizes & renders unlinked DocC pages while excluding collection roots")
    func orphanCatalogLoadsAndRenders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orph-cat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try CorpusStore(path: dir.appendingPathComponent("corpus.db").path, options: .readWrite)
        defer { store.close() }

        try store.upsertRoot(CorpusRootRecord(slug: "iokit", displayName: "IOKit", kind: "framework", pageCount: 3))
        try store.upsertRoot(CorpusRootRecord(slug: "wwdc", displayName: "WWDC", kind: "collection", pageCount: 1))
        for (raw, kind, fw, role) in [
            ("iokit", SourceKind.appleDocC, "iokit", "Framework"),
            ("iokit/linked", SourceKind.appleDocC, "iokit", "Structure"),
            ("iokit/orphan_macro", SourceKind.appleDocC, "iokit", "Macro"),
            ("wwdc/wwdc2024-10144", SourceKind.wwdc, "wwdc", "Session")
        ] {
            let key = try DocumentKey(raw)
            _ = try store.upsertDocument(
                DocumentRecord(key: key, sourceType: kind, title: raw, roleHeading: role, framework: fw)
            )
        }
        let iokitKey = try DocumentKey("iokit")
        let linkedKey = try DocumentKey("iokit/linked")
        try store.replaceRelationships(
            from: iokitKey,
            relationships: [
                DocumentRelationshipRecord(fromKey: iokitKey, toKey: linkedKey, relationType: "child", sortOrder: 0)
            ]
        )

        let summary = try WebOrphanCatalog.loadSummary(on: store.connection)
        #expect(summary.totalOrphans == 1)
        #expect(summary.frameworks == [.init(slug: "iokit", displayName: "IOKit", orphanCount: 1)])

        let indexHTML = WebHTMLRenderer.renderOrphansIndexPage(summary)
        #expect(indexHTML.contains("/orphans/iokit/"))
        #expect(indexHTML.contains("IOKit"))

        let detail = try #require(try WebOrphanCatalog.loadFramework(slug: "iokit", on: store.connection))
        #expect(detail.totalOrphans == 1)
        let detailHTML = WebHTMLRenderer.renderOrphansFrameworkPage(detail)
        #expect(detailHTML.contains("/docs/iokit/orphan_macro/"))
        #expect(!detailHTML.contains("/docs/iokit/linked/"))
    }
}
