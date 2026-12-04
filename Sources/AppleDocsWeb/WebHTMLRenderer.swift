import AemiKernel
import Foundation

/// Escaped, zero-dependency server-side HTML renderer for `apple-docs web serve` and static site export.
///
/// Matches Bun's visual layout, design system (`style.css`), interactive bundles (`core.js`, `listing.js`,
/// `lang-toggle.js`, `search-page.js`, `symbols-page.js`, `fonts-page.js`), SEO/OpenGraph/JSON-LD metadata,
/// and strict `style-src 'self'` CSP (powered by `AemiLexers` CSS-class highlighting instead of inline styles).
public enum WebHTMLRenderer: Sendable {
    /// Default display name for the site.
    public static let siteName = "Apple Developer Docs"

    /// Escapes untrusted text for safe insertion into HTML/XML element content or double-quoted attributes
    /// via `aemi`'s SIMD-backed `XMLEscape` (`AemiKernels.firstIndexOfAny`).
    public static func escapeHTML(_ raw: String) -> String {
        XMLEscape.escaped(raw)
    }

    /// URL-safe heading/section anchor slug matching Bun's `slugify`.
    public static func slugify(_ raw: String) -> String {
        var out = ""
        var prevDash = false
        for scalar in raw.lowercased().unicodeScalars {
            if ("a" ... "z").contains(scalar) || ("0" ... "9").contains(scalar) {
                out.unicodeScalars.append(scalar)
                prevDash = false
            } else if !prevDash, !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "section" : out
    }

    /// The styled "Page not found" page served with `404`, pre-filling the search input with a humanized query.
    public static func renderNotFoundPage(path: String) -> String {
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
            body: body
        )
    }

    /// Renders stored section Markdown (the converters' subset) to escaped HTML with `AemiLexers` code highlighting.
    public static func renderMarkdownFragment(_ markdown: String) -> String {
        WebMarkdownBlockRenderer.render(markdown)
    }

    /// The shared HTML5 layout matching Bun's `templates.js`: skip-link, header (brand, combobox quick-search,
    /// 3-way Light/System/Dark theme switcher), `<main id="main-content">`, footer, and deferred page scripts.
    static func page(
        title: String,
        description: String? = nil,
        canonical: String? = nil,
        alternate: String? = nil,
        ogType: String = "website",
        robots: String = "index, follow, max-image-preview:large",
        headExtra: String = "",
        mainClass: String = "main-content",
        scripts: [String] = [],
        body: String
    ) -> String {
        let desc = description.map { "\n  <meta name=\"description\" content=\"\(escapeHTML($0))\">" } ?? ""
        let seo = buildSEO(
            title: title,
            description: description,
            canonical: canonical,
            alternate: alternate,
            ogType: ogType,
            robots: robots
        )
        let extra = headExtra.isEmpty ? "" : "\n  \(headExtra)"
        let scriptTags = scripts.map { "<script src=\"\(WebAssetCatalog.assetHref($0))\" defer></script>" }
            .joined(separator: "\n")
        let cssHref = WebAssetCatalog.assetHref("style.css")
        let coreHref = WebAssetCatalog.assetHref("core.js")
        return """
            <!DOCTYPE html>
            <html lang="en" data-theme="auto" data-base="">
            <head>
              <meta charset="UTF-8">
              <meta name="viewport" content="width=device-width, initial-scale=1.0">
              <meta name="color-scheme" content="light dark">
              <meta name="agent:instructions" content="Use this search API to find relevant Apple developer documentation with keywords or natural-language queries instead of crawling individual pages. Results are returned in Markdown.">
              <meta name="agent:endpoint" content="/.well-known/search?q={query}">
              <meta name="agent:method" content="GET">
              <meta name="agent:documentation" content="https://developers.cloudflare.com/ai-search/how-to/search-for-agents/">
              <title>\(escapeHTML(title))</title>\(desc)\(seo)
              <link rel="stylesheet" href="\(cssHref)">
              <link rel="ai-catalog" href="/.well-known/ai-catalog.json">
              <link rel="search" type="application/opensearchdescription+xml" title="\(siteName)" href="/opensearch.xml">\(extra)
              <script src="\(coreHref)" defer></script>
            </head>
            <body>
            <a href="#main-content" class="skip-link">Skip to main content</a>
            \(headerHTML)
            <main id="main-content" class="\(mainClass)">
            \(body)
            </main>
            <footer class="site-footer">
              <p>Built by <a href="https://github.com/g-cqd" rel="noopener noreferrer">@g-cqd</a> &middot; based on <a href="https://developer.apple.com" rel="noopener noreferrer">Apple Developer Documentation</a> &middot; <a href="/llms.txt">llms.txt</a> &middot; <a href="/.well-known/mcp/server-card.json">MCP</a> &middot; <a href="/.well-known/agent-skills/index.json">Agent Skills</a></p>
            </footer>
            \(scriptTags)
            </body>
            </html>
            """
    }

    private static func buildSEO(
        title: String,
        description: String?,
        canonical: String?,
        alternate: String?,
        ogType: String,
        robots: String
    ) -> String {
        var lines: [String] = []
        if let canonical { lines.append("  <link rel=\"canonical\" href=\"\(escapeHTML(canonical))\">") }
        if let alternate { lines.append("  <link rel=\"alternate\" href=\"\(escapeHTML(alternate))\">") }
        lines.append("  <meta name=\"robots\" content=\"\(escapeHTML(robots))\">")
        lines.append("  <meta property=\"og:type\" content=\"\(escapeHTML(ogType))\">")
        lines.append("  <meta property=\"og:title\" content=\"\(escapeHTML(title))\">")
        if let canonical { lines.append("  <meta property=\"og:url\" content=\"\(escapeHTML(canonical))\">") }
        lines.append("  <meta property=\"og:site_name\" content=\"\(siteName)\">")
        if let description, !description.isEmpty {
            lines.append("  <meta property=\"og:description\" content=\"\(escapeHTML(description))\">")
            lines.append("  <meta name=\"twitter:description\" content=\"\(escapeHTML(description))\">")
        }
        lines.append("  <meta name=\"twitter:card\" content=\"summary\">")
        lines.append("  <meta name=\"twitter:title\" content=\"\(escapeHTML(title))\">")
        return "\n" + lines.joined(separator: "\n")
    }

    private static let headerHTML = """
        <header class="site-header">
          <nav class="site-nav">
            <a class="site-name" href="/">Apple Developer Docs</a>
            <div class="search-container">
              <input class="search-input" type="search" role="combobox" aria-haspopup="listbox" placeholder="Search… (/)" aria-label="Search documentation" autocomplete="off" enterkeyhint="search" aria-expanded="false" aria-controls="search-listbox" aria-activedescendant="" aria-autocomplete="list">
              <button class="search-clear" type="button" aria-label="Clear search" hidden>&times;</button>
              <div class="search-dropdown" id="search-listbox" hidden></div>
              <div id="header-search-status" aria-live="polite" class="sr-only"></div>
            </div>
            <fieldset class="theme-switcher" role="radiogroup" aria-label="Color scheme">
              <button class="theme-option" type="button" role="radio" aria-checked="false" data-theme-value="light" aria-label="Light theme"><svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><circle cx="8" cy="8" r="3"/><path d="M8 1.5v2M8 12.5v2M1.5 8h2M12.5 8h2M3.4 3.4l1.4 1.4M11.2 11.2l1.4 1.4M3.4 12.6l1.4-1.4M11.2 4.8l1.4-1.4"/></svg></button>
              <button class="theme-option" type="button" role="radio" aria-checked="true" data-theme-value="auto" aria-label="System theme"><svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><circle cx="8" cy="8" r="5.5"/><path d="M8 2.5v11" fill="currentColor"/><path d="M8 2.5A5.5 5.5 0 0 1 8 13.5" fill="currentColor"/></svg></button>
              <button class="theme-option" type="button" role="radio" aria-checked="false" data-theme-value="dark" aria-label="Dark theme"><svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M13 9.5A5.5 5.5 0 1 1 6.5 3 4.5 4.5 0 0 0 13 9.5z"/></svg></button>
            </fieldset>
          </nav>
        </header>
        """

    /// A Bun-styled breadcrumb trail (`<nav class="breadcrumbs">`).
    static func breadcrumbs(_ crumbs: [(label: String, href: String?)]) -> String {
        let sep = "<span class=\"breadcrumb-sep\" aria-hidden=\"true\"> / </span>"
        let items = crumbs.map { crumb -> String in
            if let href = crumb.href {
                return "<a href=\"\(escapeHTML(href))\">\(escapeHTML(crumb.label))</a>"
            }
            return "<span aria-current=\"page\">\(escapeHTML(crumb.label))</span>"
        }
        return "<nav class=\"breadcrumbs\" aria-label=\"Breadcrumb\">\(items.joined(separator: sep))</nav>"
    }

    /// Renders a sidebar or mobile collapsible Table of Contents when at least 2 items exist.
    static func renderTOC(_ items: [(id: String, label: String)], mobile: Bool) -> String {
        guard items.count >= 2 else { return "" }
        let list = items.map { "<li><a href=\"#\(escapeHTML($0.id))\">\(escapeHTML($0.label))</a></li>" }.joined()
        let nav = "<nav class=\"page-toc\"><ul>\(list)</ul></nav>"
        return mobile ? "<details class=\"page-toc-mobile\"><summary>Contents</summary>\(nav)</details>" : nav
    }

    /// A `<ul class="link-list">` of canonical `/doc/<path>` or `/docs/<path>/` links.
    static func linkList(_ links: [(path: String, title: String)]) -> String {
        let items = links.map { link in
            "<li><a href=\"\(escapeHTML(WebDocPath.href(link.path)))\">\(escapeHTML(link.title))</a></li>"
        }
        return "<ul class=\"link-list\">\(items.joined())</ul>"
    }

    /// Splits camelCase/kebab/snake identifiers into space-separated human words.
    static func humanizeSlug(_ raw: String) -> String {
        var out = ""
        var prevLowerOrDigit = false
        for ch in raw {
            if ch == "-" || ch == "_" {
                out.append(" ")
                prevLowerOrDigit = false
            } else if ch.isUppercase, prevLowerOrDigit {
                out.append(" ")
                out.append(ch)
                prevLowerOrDigit = false
            } else {
                out.append(ch)
                prevLowerOrDigit = ch.isLowercase || ch.isNumber
            }
        }
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
}
