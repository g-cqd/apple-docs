import AppleDocsCore
import AppleDocsStorage
import Foundation
import Testing

@testable import AppleDocsWeb

@Suite("Footer Provenance & Corpus-Verified Internal Link Rewriting")
struct WebFooterAndLinkRewriterTests {
    @Test("renders previous footer format with Built on, Snapshot (macOS), and Commit links")
    func rendersProvenanceFooter() {
        let provenance = WebFooterProvenance(
            buildDate: "2026-12-10",
            snapshotTag: "snapshot-20261206",
            buildMacos: "27.0.1",
            commitHash: "61ccf096698315d25bb28f943e4b223662a07728"
        )
        let html = WebHTMLRenderer.renderIndexPage(frameworks: [], provenance: provenance)
        #expect(html.contains("Built on 2026-12-10"))
        #expect(
            html.contains(
                #"<span class="footer-snapshot">Snapshot <a href="https://github.com/g-cqd/apple-docs/releases/tag/snapshot-20261206" rel="noopener noreferrer"><code>snapshot-20261206</code></a> (macOS 27.0.1)</span>"#
            )
        )
        #expect(
            html.contains(
                #"<span class="footer-commit">Commit <a href="https://github.com/g-cqd/apple-docs/commit/61ccf09" rel="noopener noreferrer"><code>61ccf09</code></a></span>"#
            )
        )
        #expect(html.contains("by <a href=\"https://github.com/g-cqd\""))
    }

    @Test("resolves snapshot & commit provenance from sibling state directory automatically")
    func resolvesProvenanceFromStateDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prov-test-\(UUID().uuidString)")
        let stateDir = dir.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("apple-docs-v1.db").path
        let store = try CorpusStore(path: dbPath, options: .readWrite)
        store.close()

        try "snapshot-20261206\n"
            .write(
                to: stateDir.appendingPathComponent("applied-snapshot"),
                atomically: true,
                encoding: .utf8
            )
        try "61ccf096698315d25bb28f943e4b223662a07728\n"
            .write(
                to: stateDir.appendingPathComponent("apple-docs-sha"),
                atomically: true,
                encoding: .utf8
            )

        try "27.0.1\n"
            .write(
                to: stateDir.appendingPathComponent("applied-snapshot-macos"),
                atomically: true,
                encoding: .utf8
            )
        let resolved = WebFooterProvenance.resolve(databasePath: dbPath, environment: [:])
        #expect(resolved.snapshotTag == "snapshot-20261206")
        #expect(resolved.buildMacos == "27.0.1")
        #expect(resolved.commitHash == "61ccf09")
        #expect(resolved.buildDate == "2026-12-06")
    }

    @Test("rewrites verified Apple, Swift, HIG, WWDC, Swift Book, Evolution, Archive, and Package URLs to /docs/")
    func rewritesVerifiedCorpusLinksOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("link-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("corpus.db").path
        let store = try CorpusStore(path: dbPath, options: .readWrite)
        defer { store.close() }

        try seedRewriteCorpus(store)

        let md = """
            See [Sequence](https://developer.apple.com/documentation/swift/sequence#overview),
            [Diagnostics](https://developer.apple.com/documentation/xcode/diagnosing_memory_thread_and_crash_issues_early),
            [Animate](https://developer.apple.com/documentation/uikit/uiview/1622418-animate),
            [Layout](https://developer.apple.com/design/human-interface-guidelines/layout#grids),
            [WWDC](https://developer.apple.com/videos/play/wwdc2019/416/?time=10),
            [Statements](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/statements),
            [SE-0300](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0300-continuation.md),
            [Governance](https://www.swift.org/community/how-we-work/),
            [SwiftNIO](https://github.com/apple/swift-nio),
            [RelativeArchive](../Articles/Terms.html#sec1),
            [NotIndexed](https://developer.apple.com/documentation/nonexistent/symbol),
            [PR](https://github.com/swiftlang/swift/pull/91981).
            """
        let map = try WebCorpusLinkRewriter.buildRewriteMap(
            markdownTexts: [md],
            jsonTexts: [],
            sourceURL: "https://developer.apple.com/library/archive/documentation/Safari/Intro/Intro.html",
            documentKey: "apple-archive/documentation/safari/intro/intro.html",
            on: store.connection
        )
        let html = WebMarkdownBlockRenderer.render(
            md,
            context: WebMarkdownBlockRenderer.Context(
                documentKey: "apple-archive/documentation/safari/intro/intro.html",
                sourceURL: "https://developer.apple.com/library/archive/documentation/Safari/Intro/Intro.html",
                rewrittenLinks: map
            )
        )

        #expect(html.contains(#"href="/docs/swift/sequence/#overview""#))
        #expect(html.contains(#"href="/docs/xcode/diagnosing-memory-thread-and-crash-issues-early/""#))
        #expect(html.contains(#"href="/docs/uikit/uiview/animate(withduration:animations:)/""#))
        #expect(html.contains(#"href="/docs/design/human-interface-guidelines/layout/#grids""#))
        #expect(html.contains(#"href="/docs/wwdc/wwdc2019-416/""#))
        #expect(html.contains(#"href="/docs/swift-book/referencemanual/statements/""#))
        #expect(html.contains(#"href="/docs/swift-evolution/0300-continuation/""#))
        #expect(html.contains(#"href="/docs/swift-org/community/how-we-work/""#))
        #expect(html.contains(#"href="/docs/packages/apple/swift-nio/""#))
        #expect(html.contains(#"href="/docs/apple-archive/documentation/safari/articles/terms.html/#sec1""#))
        // Unindexed Apple URL and GitHub PR stay outbound (zero 404 internal links!)
        #expect(html.contains(#"href="https://developer.apple.com/documentation/nonexistent/symbol""#))
        #expect(html.contains(#"href="https://github.com/swiftlang/swift/pull/91981""#))

        // Verify DocC structured JSON link rewriting too!
        let doccJSON =
            #"[{"type":"paragraph","inlineContent":[{"type":"link","title":"Sequence","destination":"https://developer.apple.com/documentation/swift/sequence#top"}]}]"#
        let doccHTML = WebDocCRenderer.renderStructuredSection(
            kind: "discussion",
            heading: "Overview",
            contentJSON: doccJSON,
            rewrittenLinks: map
        )
        #expect(doccHTML?.contains(#"href="/docs/swift/sequence/#top""#) == true)
        #expect(doccHTML?.contains("developer.apple.com") == false)
    }

    private func seedRewriteCorpus(_ store: CorpusStore) throws {
        let seedKeys: [(String, SourceKind)] = [
            ("swift/sequence", .appleDocC),
            ("xcode/diagnosing-memory-thread-and-crash-issues-early", .appleDocC),
            ("uikit/uiview/animate(withduration:animations:)", .appleDocC),
            ("design/human-interface-guidelines/layout", .hig),
            ("wwdc/wwdc2019-416", .wwdc),
            ("swift-book/ReferenceManual/Statements", .swiftBook),
            ("swift-evolution/0300-continuation", .swiftEvolution),
            ("swift-org/community/how-we-work", .swiftOrg),
            ("packages/apple/swift-nio", .packages),
            ("apple-archive/documentation/safari/articles/terms.html", .appleArchive)
        ]
        for (rawKey, kind) in seedKeys {
            let key = try DocumentKey(rawKey)
            _ = try store.upsertDocument(
                DocumentRecord(key: key, sourceType: kind, title: rawKey, framework: key.rootSlug)
            )
        }
    }
}
