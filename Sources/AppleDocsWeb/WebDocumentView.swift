import AppleDocsCommands
import AppleDocsContent
public import AppleDocsCore
public import AppleDocsOutput
public import AppleDocsStorage

/// Everything a `/doc/<key>` page shows: the document (absent for a framework without a root page), its body
/// sections, its framework, its outgoing relationships (topics, see also, conformances), and direct children.
public struct WebDocumentView: Sendable {
    public let key: DocumentKey
    public let detail: PublicDocumentDetail?
    public let sections: [WebDocumentSection]
    /// Declaration variants by language (more than one enables the Swift / Objective-C toggle).
    public let declarations: [WebDeclaration]
    /// Raw DocC `declaration` section `content_json` for rich semantic token rendering with type links.
    public let declarationJSON: String?
    /// Upstream Apple/Swift.org URL for the "Open on …" sidebar block and `<link rel="alternate">`.
    public let sourceURL: String?
    /// Platform availability map (`{"ios":"16.0","macos":"13.0",…}`) for availability badges & JSON-LD.
    public let platformsJSON: String?
    public let framework: PublicFrameworkSummary?
    public let related: [PublicRelatedDocument]
    public let children: [PublicDocumentSummary]
    /// Relative URL for a framework's lazy tree JSON (`/data/frameworks/<slug>/tree.<hash>.json`),
    /// populated on top-level framework pages (`key == slug`) when child hierarchy edges exist.
    public let frameworkTreeSrc: String?
    /// Display name of the page's framework: the root's display name, else its root page title, else the slug.
    public let frameworkName: String
    /// Resolved fallback reference-link definitions (e.g. `[SE-0300]: /docs/swift-evolution/0300-continuation/`) for legacy DB rows.
    public let resolvedReferenceDefinitions: String
    /// Corpus-verified internal link rewrites (`[normalizedBaseURL: "/docs/<canonicalKey>/"]`).
    public let rewrittenLinks: [String: String]

    /// Returns a copy carrying `frameworkTreeSrc` (for lazy interactive tree rendering on framework roots).
    public func withFrameworkTreeSrc(_ treeSrc: String?) -> WebDocumentView {
        WebDocumentView(
            key: key,
            detail: detail,
            sections: sections,
            declarations: declarations,
            declarationJSON: declarationJSON,
            sourceURL: sourceURL,
            platformsJSON: platformsJSON,
            framework: framework,
            related: related,
            children: children,
            frameworkTreeSrc: treeSrc,
            frameworkName: frameworkName,
            resolvedReferenceDefinitions: resolvedReferenceDefinitions,
            rewrittenLinks: rewrittenLinks
        )
    }

    /// Loads the view for `key`.
    public static func load(
        key: DocumentKey,
        store: CorpusStore,
        roots: [CorpusRootRecord]? = nil,
        rootsBySlug: [String: CorpusRootRecord]? = nil,
        rootTitlesBySlug: [String: String]? = nil
    ) throws(SQLiteError) -> WebDocumentView? {
        let slug = key.rootSlug
        let found = try store.documentWithID(forKey: key)
        let document = found?.document
        let rootRecord: CorpusRootRecord?
        if let rootsBySlug {
            rootRecord = rootsBySlug[slug]
        } else if let roots {
            rootRecord = roots.first { $0.slug == slug }
        } else {
            rootRecord = try store.listRoots().first { $0.slug == slug }
        }
        let framework = rootRecord.map(PublicFrameworkSummary.init)
        guard document != nil || (framework != nil && key.rawValue == slug) else { return nil }
        let records = try found.map { item throws(SQLiteError) in try store.sections(forDocumentID: item.id) } ?? []
        let related =
            document == nil ? [] : try CorpusQueryService.relatedDocuments(forKey: key, on: store.connection)
        let children = try CorpusQueryService.childDocuments(of: key, on: store.connection)
        var frameworkName = framework?.displayName ?? slug
        if frameworkName == slug {
            if let cachedTitle = rootTitlesBySlug?[slug] {
                frameworkName = cachedTitle
            } else if let rootKey = try? DocumentKey(slug) {
                let rootDocument = rootKey == key ? document : try store.document(forKey: rootKey)
                frameworkName = rootDocument?.title ?? slug
            }
        }
        return try assemble(
            key: key,
            document: document,
            records: records,
            framework: framework,
            frameworkName: frameworkName,
            related: related,
            children: children,
            exportIndex: nil,
            on: store.connection
        )
    }

    struct BatchedSource {
        let document: DocumentRecord?
        let sections: [DocumentSectionRecord]
        let related: [PublicRelatedDocument]
    }

    static func loadBatched(
        key: DocumentKey,
        source: BatchedSource,
        rootsBySlug: [String: CorpusRootRecord],
        exportIndex: StaticSiteExportIndex,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> WebDocumentView? {
        let slug = key.rootSlug
        let framework = rootsBySlug[slug].map(PublicFrameworkSummary.init)
        guard source.document != nil || (framework != nil && key.rawValue == slug) else { return nil }
        let displayName = framework?.displayName ?? slug
        let frameworkName = displayName == slug ? (exportIndex.rootTitlesBySlug[slug] ?? slug) : displayName
        return try assemble(
            key: key,
            document: source.document,
            records: source.sections,
            framework: framework,
            frameworkName: frameworkName,
            related: source.related,
            children: exportIndex.children(of: key),
            exportIndex: exportIndex,
            on: connection
        )
    }

    // swiftlint:disable:next function_parameter_count
    private static func assemble(
        key: DocumentKey,
        document: DocumentRecord?,
        records: [DocumentSectionRecord],
        framework: PublicFrameworkSummary?,
        frameworkName: String,
        related: [PublicRelatedDocument],
        children: [PublicDocumentSummary],
        exportIndex: StaticSiteExportIndex?,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> WebDocumentView {
        let linked = Set(related.map(\.path))
        let markdownTexts =
            records.compactMap(\.contentText)
            + (document?.abstractText.map { [$0] } ?? [])
        let resolvedRefs = try resolveMissingProposalReferences(
            in: markdownTexts,
            exportIndex: exportIndex,
            on: connection
        )
        let rewrittenLinks = try WebCorpusLinkRewriter.buildRewriteMap(
            markdownTexts: markdownTexts + (resolvedRefs.isEmpty ? [] : [resolvedRefs]),
            jsonTexts: records.compactMap(\.contentJSON),
            sourceURL: document?.url,
            documentKey: key.rawValue,
            on: connection,
            exportIndex: exportIndex
        )
        return WebDocumentView(
            key: key,
            detail: document.map { PublicDocumentDetail(document: $0, sections: records) },
            sections: records.filter { !PublicDocumentDetail.metadataSectionKinds.contains($0.sectionKind) }
                .map(WebDocumentSection.init),
            declarations: WebDeclaration.variants(in: records),
            declarationJSON: records.first(where: { $0.sectionKind == "declaration" })?.contentJSON,
            sourceURL: document?.url,
            platformsJSON: document?.platformsJSON,
            framework: framework,
            related: related,
            children: children.filter { !linked.contains($0.path) },
            frameworkTreeSrc: nil,
            frameworkName: frameworkName,
            resolvedReferenceDefinitions: resolvedRefs,
            rewrittenLinks: rewrittenLinks
        )
    }

    private static func resolveMissingProposalReferences(
        in sectionTexts: [String],
        exportIndex: StaticSiteExportIndex?,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> String {
        let existing = MarkdownSanitizer.extractReferenceDefinitions(from: sectionTexts)
        let missing = MarkdownSanitizer.unresolvedSEProposalNumbers(in: sectionTexts, existingDefinitions: existing)
        guard !missing.isEmpty else { return "" }
        var lines: [String] = []
        lines.reserveCapacity(missing.count)
        for num in missing {
            let resolvedKey: String?
            if let exportIndex {
                resolvedKey = exportIndex.firstKey(
                    inFramework: "swift-evolution",
                    withLowerPrefix: "swift-evolution/\(num)-"
                )
            } else {
                let row = try connection.queryOne(
                    "SELECT key FROM documents WHERE framework = 'swift-evolution' AND key LIKE ? LIMIT 1",
                    bindings: [.text("swift-evolution/\(num)-%")]
                )
                resolvedKey = try row?.text(at: 0)
            }
            if let resolvedKey {
                lines.append("[SE-\(num)]: /docs/\(resolvedKey)/")
            } else {
                lines.append("[SE-\(num)]: /search?q=SE-\(num)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Page title: the document's title, else the framework's display name.
    public var title: String {
        detail?.document.title ?? frameworkName
    }
}
