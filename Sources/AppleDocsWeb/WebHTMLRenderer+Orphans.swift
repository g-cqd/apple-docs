import Foundation

extension WebHTMLRenderer {
    /// Renders the top-level Unlinked / Orphan Pages catalog (`/orphans`), listing every framework
    /// that contains documents with no incoming `child` relationship in Apple's upstream graph.
    public static func renderOrphansIndexPage(
        _ summary: WebOrphanCatalog.Summary,
        provenance: WebFooterProvenance = .init()
    ) -> String {
        let items = summary.frameworks.map { fw -> String in
            let href = "/orphans/\(escapeHTML(fw.slug))/"
            let label = escapeHTML(fw.displayName)
            return
                "<li data-filter-kind=\"framework\"><a href=\"\(href)\">\(label)</a> "
                + "<span class=\"badge badge-count\">\(fw.orphanCount)</span></li>"
        }
        let listHTML =
            items.isEmpty
            ? "<p>Every indexed framework document is linked in its upstream topic tree.</p>"
            : "<section id=\"frameworks\" class=\"framework-group\" data-filter-kind=\"framework\">"
                + "<h2 class=\"framework-kind\">Frameworks (\(summary.frameworks.count))</h2>"
                + "<ul class=\"framework-list\">\(items.joined())</ul></section>"

        let crumbs = breadcrumbs([("Apple Docs", "/"), ("Unlinked Pages", nil)])
        let body = """
            \(crumbs)
            <article class="doc-article">
              <div class="doc-header">
                <span class="role-eyebrow">Catalog &middot; \(summary.totalOrphans) pages</span>
                <h1>Unlinked Pages</h1>
                <p class="doc-abstract">Corpus pages whose upstream Apple/Swift DocC topic tree has no incoming parent-child link. All pages below are also attached automatically into their framework navigation tree.</p>
              </div>
              \(listHTML)
            </article>
            """
        return page(
            title: "Unlinked Pages — \(siteName)",
            description: "Browse \(summary.totalOrphans) unlinked pages across \(summary.frameworks.count) frameworks.",
            mainClass: "main-content listing",
            scripts: ["listing.js"],
            provenance: provenance,
            body: body
        )
    }

    /// Renders `/orphans/<framework>/`: all unlinked pages in one framework, grouped by role.
    static func renderOrphansFrameworkPage(
        _ detail: WebOrphanCatalog.FrameworkDetail,
        provenance: WebFooterProvenance = .init()
    ) -> String {
        let groupsHTML = detail.groups.map { group -> String in
            let filterKind = escapeHTML(group.id)
            let items = group.entries.map {
                renderCatalogListItem($0, filterKind: filterKind, includeMeta: false)
            }
            return """
                <section id="\(filterKind)" class="doc-section">
                  <h2>\(escapeHTML(group.label)) <span class="badge badge-count">\(group.entries.count)</span></h2>
                  <ul class="doc-list">\(items.joined())</ul>
                </section>
                """
        }

        let tocItems = detail.groups.map { ($0.id, "\($0.label) (\($0.entries.count))") }
        let chrome = listingSidebarChrome(tocItems: tocItems)
        let crumbs = breadcrumbs([
            ("Apple Docs", "/"),
            ("Unlinked Pages", "/orphans"),
            (detail.displayName, nil)
        ])
        let fwHref = WebDocPath.href(detail.slug)
        let body = """
            \(crumbs)
            \(chrome.mobileTOC)
            <article class="doc-article">
              <div class="doc-header">
                <span class="role-eyebrow">Unlinked Pages &middot; \(detail.totalOrphans) pages</span>
                <h1>\(escapeHTML(detail.displayName))</h1>
                <p class="doc-abstract">Pages in <a href="\(fwHref)">\(escapeHTML(detail.displayName))</a> without an incoming upstream <code>child</code> relationship.</p>
              </div>
              \(groupsHTML.joined(separator: "\n"))
            </article>
            \(chrome.sidebar)
            """
        return page(
            title: "\(detail.displayName) Unlinked Pages — \(siteName)",
            description: "\(detail.totalOrphans) unlinked documentation pages in \(detail.displayName).",
            mainClass: chrome.mainClass,
            scripts: ["listing.js"],
            provenance: provenance,
            body: body
        )
    }
}
