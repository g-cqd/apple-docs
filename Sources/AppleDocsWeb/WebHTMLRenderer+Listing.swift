public import AppleDocsOutput
import Foundation

extension WebHTMLRenderer {
    /// Renders the landing page matching Bun's `index-page.js`: frameworks grouped by kind,
    /// Design section extras (`/fonts`, `/symbols`), sidebar TOC, and `listing.js` filter controls.
    public static func renderIndexPage(
        frameworks: [PublicFrameworkSummary],
        provenance: WebFooterProvenance = WebFooterProvenance()
    ) -> String {
        var order: [String] = []
        var groups: [String: [(href: String, label: String, count: Int?)]] = [:]
        for item in frameworks {
            if groups[item.kind] == nil { order.append(item.kind) }
            groups[item.kind, default: []]
                .append(
                    (WebDocPath.href(item.slug), item.displayName, item.pageCount > 0 ? item.pageCount : nil)
                )
        }
        // Inject Design extras (`/fonts`, `/symbols`) matching Bun's `homepage-extras.js`.
        if groups["design"] == nil { order.append("design") }
        groups["design", default: []].append(("/fonts", "Apple Fonts", nil))
        groups["design", default: []].append(("/symbols", "SF Symbols", nil))
        if groups["collection"] == nil { order.append("collection") }
        groups["collection", default: []].append(("/orphans", "Unlinked Pages", nil))

        let sortedKinds = order.sorted()
        let sections = sortedKinds.map { kind -> String in
            let id = slugify(kind)
            let items = (groups[kind] ?? [])
                .map { entry -> String in
                    let badge = entry.count.map { " <span class=\"badge badge-count\">\($0)</span>" } ?? ""
                    return
                        "<li data-filter-kind=\"\(escapeHTML(kind))\"><a href=\"\(escapeHTML(entry.href))\">\(escapeHTML(entry.label))</a>\(badge)</li>"
                }
            return """
                <section id="\(id)" class="framework-group" data-filter-kind="\(escapeHTML(kind))">
                  <h2 class="framework-kind">\(escapeHTML(kind))</h2>
                  <ul class="framework-list">\(items.joined())</ul>
                </section>
                """
        }
        let tocItems = sortedKinds.map { (slugify($0), $0) }
        let chrome = listingSidebarChrome(tocItems: tocItems)
        let (sidebar, mobileTOC, mainClass) = (chrome.sidebar, chrome.mobileTOC, chrome.mainClass)
        let body = """
            <h1>\(siteName)</h1>
            \(mobileTOC)
            <article class="doc-article">
            \(sections.isEmpty ? "<p>No frameworks indexed yet.</p>" : sections.joined(separator: "\n"))
            </article>
            \(sidebar)
            """
        return page(
            title: siteName,
            description: "Apple developer documentation, indexed locally.",
            mainClass: mainClass,
            scripts: ["listing.js"],
            provenance: provenance,
            body: body
        )
    }

    /// Renders `/search` matching Bun's `search.js` (full filter form: framework, kind, language,
    /// platforms, min OS versions, WWDC year/track, fuzzy/deep toggles, live `search-page.js`,
    /// plus server-rendered initial results when `query` is provided so no-JS & SEO work immediately).
    public static func renderSearchPage(
        query: String,
        results: [PublicSearchResult],
        provenance: WebFooterProvenance = WebFooterProvenance()
    ) -> String {
        let initialResults = renderInitialSearchResults(query: query, results: results)
        let body = """
            <h1>Search Documentation</h1>
            <form class="search-filters" id="search-form" action="/search" method="get" role="search" toolname="search_docs" tooldescription="Search Apple developer documentation by keyword, framework, kind, language, or platform">
              <div class="filter-row filter-row-query">
                <label class="filter-label" for="search-q">Query</label>
                <input class="filter-input" id="search-q" name="q" type="search" value="\(escapeHTML(query))" placeholder="Symbol, API, or keyword…" autocomplete="off" toolparamdescription="Keywords, symbol name, or natural-language question">
              </div>
              \(searchFormControls)
              <div class="filter-row filter-row-actions"><button type="submit" class="filter-button">Search</button></div>
            </form>
            <div id="search-status" class="search-status" role="status" hidden></div>
            <div id="search-results" class="search-results">\(initialResults)</div>
            <button id="search-load-more" class="load-more" hidden aria-label="Load more search results">Load more results</button>
            """
        let title = query.isEmpty ? "Search — \(siteName)" : "\(query) — Search — \(siteName)"
        return page(
            title: title,
            description: "Search Apple developer documentation with filters.",
            mainClass: "main-content search-page",
            scripts: ["search-page.js"],
            provenance: provenance,
            body: body
        )
    }

    private static func renderInitialSearchResults(query: String, results: [PublicSearchResult]) -> String {
        guard !query.isEmpty else { return "" }
        guard !results.isEmpty else { return "<p class=\"muted\">No results for “\(escapeHTML(query))”.</p>" }
        return
            results.map { result -> String in
                let doc = result.document
                let kindBadge = doc.kind.map { "<span class=\"badge badge-role\">\(escapeHTML($0))</span>" } ?? ""
                let renderedAbstract = doc.abstract.map {
                    WebMarkdownBlockRenderer.renderInlineCatalogSummary($0)
                }
                let abstract =
                    renderedAbstract.flatMap {
                        $0.isEmpty ? nil : "<p class=\"result-card-abstract\">\($0)</p>"
                    } ?? ""
                return
                    "<a href=\"\(escapeHTML(WebDocPath.href(doc.path)))\" class=\"search-result-card\">"
                    + "<div class=\"result-card-header\">"
                    + "<span class=\"result-card-title\">\(escapeHTML(doc.title))</span>"
                    + "<span class=\"result-card-badges\"><span class=\"badge badge-framework\">\(escapeHTML(doc.framework))</span>\(kindBadge)</span>"
                    + "</div>\(abstract)</a>"
            }
            .joined(separator: "\n")
    }

    private static let searchFormControls = """
        <div class="filter-row filter-row-selects">
          <div class="filter-group"><label class="filter-label" for="filter-framework">Framework</label><select class="filter-select" id="filter-framework" name="framework"><option value="">All</option></select></div>
          <div class="filter-group"><label class="filter-label" for="filter-kind">Kind</label><select class="filter-select" id="filter-kind" name="kind"><option value="">All</option></select></div>
        </div>
        <div class="filter-row filter-row-toggles">
          <fieldset class="filter-group"><legend class="filter-label">Language</legend><div class="filter-chips">
            <label><input type="radio" name="language" value="" checked> All</label>
            <label><input type="radio" name="language" value="swift"> Swift</label>
            <label><input type="radio" name="language" value="objc"> ObjC</label>
          </div></fieldset>
          <fieldset class="filter-group"><legend class="filter-label">Platform</legend><div class="filter-chips">
            <label><input type="checkbox" name="platform" value="ios"> iOS</label>
            <label><input type="checkbox" name="platform" value="macos"> macOS</label>
            <label><input type="checkbox" name="platform" value="watchos"> watchOS</label>
            <label><input type="checkbox" name="platform" value="tvos"> tvOS</label>
            <label><input type="checkbox" name="platform" value="visionos"> visionOS</label>
          </div></fieldset>
        </div>
        <details class="filter-advanced"><summary>Advanced filters</summary>
          <div class="filter-row filter-row-versions">
            <div class="filter-group"><label class="filter-label" for="filter-min-ios">Min iOS</label><input class="filter-input filter-input-sm" id="filter-min-ios" name="min_ios" type="text" placeholder="e.g. 17.0"></div>
            <div class="filter-group"><label class="filter-label" for="filter-min-macos">Min macOS</label><input class="filter-input filter-input-sm" id="filter-min-macos" name="min_macos" type="text" placeholder="e.g. 14.0"></div>
            <div class="filter-group"><label class="filter-label" for="filter-min-watchos">Min watchOS</label><input class="filter-input filter-input-sm" id="filter-min-watchos" name="min_watchos" type="text" placeholder="e.g. 10.0"></div>
            <div class="filter-group"><label class="filter-label" for="filter-min-tvos">Min tvOS</label><input class="filter-input filter-input-sm" id="filter-min-tvos" name="min_tvos" type="text" placeholder="e.g. 17.0"></div>
            <div class="filter-group"><label class="filter-label" for="filter-min-visionos">Min visionOS</label><input class="filter-input filter-input-sm" id="filter-min-visionos" name="min_visionos" type="text" placeholder="e.g. 1.0"></div>
          </div>
          <div class="filter-row">
            <div class="filter-group"><label class="filter-label" for="filter-year">WWDC Year</label><select class="filter-select" id="filter-year" name="year"><option value="">Any</option></select></div>
            <div class="filter-group"><label class="filter-label" for="filter-track">WWDC Track</label><input class="filter-input filter-input-sm" id="filter-track" name="track" type="text" placeholder="e.g. SwiftUI"></div>
          </div>
          <div class="filter-row">
            <label class="filter-checkbox"><input type="checkbox" name="fuzzy" value="1"> Include typo/fuzzy matching</label>
            <label class="filter-checkbox"><input type="checkbox" name="deep" value="1"> Include full-text body search</label>
          </div>
        </details>
        """

    /// Renders the static-export `/search` page with client-side search index hook.
    public static func renderStaticSearchPage(
        indexPath: String,
        provenance: WebFooterProvenance = WebFooterProvenance()
    ) -> String {
        let body = """
            <h1>Search Documentation</h1>
            <form class="search-form" action="/search" method="get" role="search">\
            <input type="search" name="q" placeholder="Search documentation" aria-label="Search documentation">\
            <button type="submit">Search</button></form>
            <ul class="results" data-static-search="\(escapeHTML(indexPath))" aria-live="polite"></ul>
            """
        return page(
            title: "Search — \(siteName)",
            mainClass: "main-content search-page",
            scripts: ["app.js"],
            provenance: provenance,
            body: body
        )
    }

    /// The styled "Page not found" page served with `404`, pre-filling the search input with a humanized query.
    public static func renderNotFoundPage(path: String, provenance: WebFooterProvenance = WebFooterProvenance())
        -> String
    {
        let inferred = inferredSearchQuery(from: path)
        let body = """
            <h1>Page not found</h1>
            <p class="not-found-lede">The page you tried to open isn’t in this corpus.</p>
            <p class="not-found-meta">
              <span class="not-found-meta__label">You requested:</span>
              <code id="not-found-url">\(escapeHTML(path))</code>
            </p>
            <form class="not-found-search" role="search" action="/search" method="get">
              <label for="not-found-q" class="not-found-search__label">Search the docs for the title you clicked on:</label>
              <div class="not-found-search__row">
                <input type="search" id="not-found-q" name="q" value="\(escapeHTML(inferred))" autocomplete="off" autofocus enterkeyhint="search">
                <button type="submit">Search</button>
              </div>
            </form>
            <p class="not-found-links">
              Or jump to: <a href="/">home</a> · <a href="/search">search</a> · <a href="/fonts">fonts</a> · <a href="/symbols">symbols</a>
            </p>
            """
        return page(
            title: "Not Found — \(siteName)",
            description: "The page you requested could not be found.",
            robots: "noindex",
            mainClass: "main-content not-found-page",
            provenance: provenance,
            body: body
        )
    }

    private static func inferredSearchQuery(from rawPath: String) -> String {
        var path = rawPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawPath
        while path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasPrefix("docs/") { path = String(path.dropFirst(5)) }
        if path.hasPrefix("doc/") { path = String(path.dropFirst(4)) }
        let segs = path.split(separator: "/").suffix(2).map(String.init)
        let decoded = segs.joined(separator: " ").removingPercentEncoding ?? segs.joined(separator: " ")
        return humanizeSlug(decoded)
    }

    static func listingSidebarChrome(
        tocItems: [(String, String)]
    ) -> (sidebar: String, mobileTOC: String, mainClass: String) {
        let hasSidebar = tocItems.count >= 2
        let sidebar =
            hasSidebar
            ? "<aside class=\"doc-sidebar\"><div class=\"sidebar-block\">\(renderTOC(tocItems, mobile: false))</div></aside>"
            : ""
        return (
            sidebar, renderTOC(tocItems, mobile: true),
            hasSidebar ? "main-content has-sidebar listing" : "main-content listing"
        )
    }
}
