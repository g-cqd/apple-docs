import AppleDocsCore

/// Framework & collection entry-point page renderer matching Bun's `src/web/templates/framework.js`:
/// - Scope-grouped collections (WWDC, Swift Evolution, Sample Code, App Store Review, Release Notes,
///   Swift Book, Packages, Technotes, Apple Archive, HIG) render curated grouped lists with jump-nav,
///   `#collection-controls` filter bar, and optional List/Tree toggle when tree edges also exist.
/// - Standard DocC frameworks with tree edges render the fast lazy `#tree-container` (5 KB shell)
///   backed by `/data/frameworks/<slug>/tree.<hash>.json` with relative links.
extension WebHTMLRenderer {
    static func renderCollectionPage(
        _ loaded: WebScopeGrouping.LoadedCollection,
        baseURL: String? = nil,
        provenance: WebFooterProvenance = WebFooterProvenance()
    ) -> String {
        let root = loaded.root
        let showList = loaded.treeSrc == nil || isCuratedCollection(root)
        let articleParts = buildCollectionParts(loaded: loaded, showList: showList)
        let tocItems = showList ? loaded.groups.prefix(60).map { ($0.id, $0.label) } : []
        let sidebarBlocks = buildCollectionSidebar(root: root, tocItems: tocItems)
        let sidebarHTML = sidebarBlocks.isEmpty ? "" : "<aside class=\"doc-sidebar\">\n\(sidebarBlocks)\n</aside>"
        // @dl:disable -- collection page HTML shell call
        let crumbs: [(label: String, href: String?)] = [("Home", "/"), (root.displayName, nil)]
        let canonical = baseURL.map { "\($0)\(WebDocPath.href(root.slug))" }
        let body = [
            breadcrumbs(crumbs),
            "<h1>\(escapeHTML(root.displayName))</h1>",
            renderTOC(tocItems, mobile: true),
            "<article class=\"doc-article\">\n\(articleParts.joined(separator: "\n"))\n</article>",
            sidebarHTML
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")

        return page(
            title: "\(root.displayName) — \(siteName)",
            description: "\(root.displayName) documentation index.",
            canonical: canonical,
            ogType: "website",
            mainClass: sidebarHTML.isEmpty ? "main-content listing" : "main-content has-sidebar listing",
            scripts: ["listing.js"],
            provenance: provenance,
            body: body
        )
        // @dl:enable
    }

    private static func buildCollectionParts(
        loaded: WebScopeGrouping.LoadedCollection,
        showList: Bool
    ) -> [String] {
        var parts: [String] = []
        if loaded.treeSrc != nil, showList {
            parts.append(
                """
                <div class="view-toggle" role="group" aria-label="View mode">\
                <button type="button" class="active" data-view="list" aria-pressed="true">List</button>\
                <button type="button" data-view="tree" aria-pressed="false">Tree</button>\
                </div>
                """
            )
        }
        if showList {
            var listParts: [String] = []
            if loaded.hasJumpNav {
                let navLinks = loaded.groups.filter { $0.entries.count >= loaded.jumpNavMinCount }
                    .map { group in
                        "<a href=\"#\(escapeHTML(group.id))\">\(escapeHTML(group.label)) <span class=\"group-count\">(\(group.entries.count))</span></a>"
                    }
                if !navLinks.isEmpty {
                    listParts.append(
                        "<nav class=\"scope-jump-nav\" aria-label=\"Jump to section\">\(navLinks.joined(separator: "\n"))</nav>"
                    )
                }
            }
            listParts.append(loaded.groups.map(renderScopeSection).joined(separator: "\n"))
            parts.append("<div id=\"collection-controls\"></div>")
            parts.append("<div id=\"list-container\">\n\(listParts.joined(separator: "\n"))\n</div>")
        }
        if let treeSrc = loaded.treeSrc {
            let hidden = showList ? " class=\"hidden\"" : ""
            parts.append("<div id=\"tree-container\"\(hidden) data-tree-src=\"\(escapeHTML(treeSrc))\"></div>")
            if !showList {
                let topLinks = loaded.groups.flatMap(\.entries)
                    .filter { !$0.key.dropFirst(loaded.root.slug.count + 1).contains("/") }
                    .prefix(200)
                    .map { ($0.key, $0.title) }
                if !topLinks.isEmpty {
                    parts.append("<noscript>\(linkList(Array(topLinks)))</noscript>")
                }
            }
        }
        return parts
    }

    private static func isCuratedCollection(_ root: CorpusRootRecord) -> Bool {
        let curatedScopes: Set<String> = [
            "wwdc", "swift-evolution", "sample-code", "guidelines",
            "swift-book", "packages", "apple-archive", "hig"
        ]
        let curatedSlugs: Set<String> = [
            "wwdc", "swift-evolution", "sample-code", "app-store-review",
            "swift-book", "packages", "technotes", "apple-archive", "design"
        ]
        return root.kind == "release-notes"
            || curatedScopes.contains(root.sourceType.rawValue)
            || curatedSlugs.contains(root.slug)
    }

    private static func renderScopeSection(_ group: WebScopeGrouping.Group) -> String {
        let label = escapeHTML(group.label)
        let items = group.entries.map { entry in
            renderCatalogListItem(
                entry,
                filterKind: escapeHTML(entry.roleHeading ?? group.label),
                includeMeta: true
            )
        }
        return """
            <section id="\(escapeHTML(group.id))" class="role-group" data-filter-kind="\(label)">
              <h2 class="role-heading">\(label) <span class="group-count">(\(group.entries.count))</span></h2>
              <ul class="doc-list">\(items.joined(separator: "\n"))</ul>
            </section>
            """
    }

    private static func buildCollectionSidebar(
        root: CorpusRootRecord,
        tocItems: [(id: String, label: String)]
    ) -> String {
        var blocks: [String] = []
        if root.sourceType == .appleDocC {
            let url = "https://developer.apple.com/documentation/\(root.slug)"
            blocks.append(
                "<div class=\"sidebar-block sidebar-source\"><a href=\"\(escapeHTML(url))\" target=\"_blank\" rel=\"noopener noreferrer\" class=\"sidebar-source-link\">Open on developer.apple.com</a></div>"
            )
        }
        let toc = renderTOC(tocItems, mobile: false)
        if !toc.isEmpty { blocks.append("<div class=\"sidebar-block\">\(toc)</div>") }
        return blocks.joined(separator: "\n")
    }

    static func renderCatalogListItem(
        _ entry: WebScopeGrouping.Group.Entry,
        filterKind: String,
        includeMeta: Bool
    ) -> String {
        let href = escapeHTML(WebDocPath.href(entry.key))
        let title = escapeHTML(entry.title)
        let metaText = includeMeta ? (entry.meta ?? entry.roleHeading) : nil
        let meta = metaText.map { " <span class=\"doc-item-meta\">\(escapeHTML($0))</span>" } ?? ""
        let summaryHTML = entry.abstract.map { WebMarkdownBlockRenderer.renderInlineCatalogSummary($0) } ?? ""
        let summary = summaryHTML.isEmpty ? "" : " <span class=\"doc-item-abstract\">— \(summaryHTML)</span>"
        var badges = ""
        if entry.isDeprecated { badges += " <span class=\"badge badge-deprecated\">Deprecated</span>" }
        if entry.isBeta { badges += " <span class=\"badge badge-beta\">Beta</span>" }
        let depAttr = entry.isDeprecated ? " data-deprecated=\"true\"" : ""
        return
            "<li data-filter-kind=\"\(filterKind)\"\(depAttr)><a href=\"\(href)\">\(title)</a>\(meta)\(badges)\(summary)</li>"
    }
}
