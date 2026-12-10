import AppleDocsContent
import AppleDocsCore
import AppleDocsOutput
import Foundation

extension WebHTMLRenderer {
    /// Renders a `/docs/<key>/` (and `/doc/<key>`) page matching Bun's layout: breadcrumbs, `<article class="doc-article">`
    /// with structured DocC sections & `AemiLexers` syntax highlighting (or lazy framework tree `#tree-container`
    /// on top-level framework roots), JSON-LD structured data, plus `<aside class="doc-sidebar">`.
    public static func renderDocumentPage(
        _ view: WebDocumentView,
        baseURL: String? = nil,
        provenance: WebFooterProvenance = WebFooterProvenance()
    ) -> String {
        var groups = WebLinkGroups(view.related)
        let built = buildArticleParts(view: view, groups: &groups)
        let relationships = groups.take(.relationships)
        var articleParts = built.parts
        var tocItems = built.toc
        appendRelatedAndChildren(view: view, groups: &groups, parts: &articleParts, toc: &tocItems)
        let sidebarHTML = buildDocumentSidebar(
            view: view,
            tocItems: tocItems,
            hasLangToggle: built.hasLangToggle,
            relationships: relationships
        )
        let crumbs = trail(for: view)
        let canonical = baseURL.map { "\($0)\(WebDocPath.href(view.key.rawValue))" }
        let jsonLD = documentJSONLD(view: view, crumbs: crumbs, canonical: canonical, baseURL: baseURL)
        let mdAlt =
            "<link rel=\"alternate\" type=\"text/markdown\" href=\"/docs/\(escapeHTML(WebDocPath.safeKey(view.key.rawValue))).md\">"
        let isTreeListing = view.frameworkTreeSrc != nil
        var scripts: [String] = []
        if isTreeListing { scripts.append("listing.js") }
        if built.hasLangToggle { scripts.append("lang-toggle.js") }
        let body = [
            breadcrumbs(crumbs),
            renderTOC(tocItems, mobile: true),
            "<article class=\"doc-article\">\n\(articleParts.joined(separator: "\n"))\n</article>",
            sidebarHTML
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
        let mainClass =
            (sidebarHTML.isEmpty ? "main-content" : "main-content has-sidebar") + (isTreeListing ? " listing" : "")
        return page(
            title: "\(view.title) — \(siteName)",
            description: MarkdownSanitizer.extractPlainAbstract(view.detail?.document.abstract),
            canonical: canonical,
            alternate: view.sourceURL,
            ogType: isTreeListing ? "website" : "article",
            headExtra: jsonLD.isEmpty ? mdAlt : "\(jsonLD)\n  \(mdAlt)",
            mainClass: mainClass,
            scripts: scripts,
            provenance: provenance,
            body: body
        )
    }

    private static func appendRelatedAndChildren(
        view: WebDocumentView,
        groups: inout WebLinkGroups,
        parts: inout [String],
        toc: inout [(id: String, label: String)]
    ) {
        if let treeSrc = view.frameworkTreeSrc {
            parts.append("<div id=\"tree-container\" data-tree-src=\"\(escapeHTML(treeSrc))\"></div>")
        }
        for category in WebLinkGroups.Category.allCases where category != .relationships {
            let html = linkSection(
                id: slugify(category.defaultHeading),
                heading: category.defaultHeading,
                groups.take(category)
            )
            if !html.isEmpty {
                parts.append(html)
                toc.append((slugify(category.defaultHeading), category.defaultHeading))
            }
        }
        if !view.children.isEmpty {
            let heading = view.detail == nil ? "Contents" : "In This Section"
            let id = slugify(heading)
            let listHTML =
                "<section id=\"\(id)\"><h2>\(heading)</h2>\(linkList(view.children.map { ($0.path, $0.title) }))</section>"
            if view.frameworkTreeSrc != nil {
                parts.append("<noscript>\(listHTML)</noscript>")
            } else {
                parts.append(listHTML)
                toc.append((id, heading))
            }
        }
    }

    private static func buildArticleParts(
        view: WebDocumentView,
        groups: inout WebLinkGroups
    ) -> (parts: [String], toc: [(id: String, label: String)], hasLangToggle: Bool) {
        var parts: [String] = []
        var toc: [(id: String, label: String)] = []
        var hasLangToggle = false
        guard let detail = view.detail else {
            parts.append("<h1>\(escapeHTML(view.frameworkName))</h1>")
            if let count = view.framework?.pageCount, count > 0 {
                parts.append("<p class=\"meta\">\(count) pages</p>")
            }
            return (parts, toc, false)
        }
        parts.append("<h1>\(escapeHTML(detail.document.title))</h1>")
        let extractedRefDefs = WebMarkdownBlockRenderer.extractReferenceDefinitions(
            from: view.sections.map {
                $0.contentJSON.flatMap(StoredSectionContent.markdown(contentJSON:)) ?? $0.content
            } + (detail.document.abstract.map { [$0] } ?? [])
        )
        let extraRefDefs = [extractedRefDefs, view.resolvedReferenceDefinitions]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let mdContext = WebMarkdownBlockRenderer.Context(
            documentKey: view.key.rawValue,
            sourceURL: view.sourceURL,
            referenceDefinitions: extraRefDefs,
            rewrittenLinks: view.rewrittenLinks
        )
        if let abstract = detail.document.abstract, !abstract.isEmpty {
            let trimmedAbs = abstract.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedAbs.hasPrefix("* ") || trimmedAbs.hasPrefix("- ") || trimmedAbs.hasPrefix("1. ")
                || trimmedAbs.contains("\n")
            {
                parts.append(WebMarkdownBlockRenderer.render(abstract, context: mdContext))
            } else {
                parts.append("<p>\(WebMarkdownBlockRenderer.renderInline(abstract, context: mdContext))</p>")
            }
        }
        let decl = renderDeclarationSection(view)
        if !decl.html.isEmpty {
            parts.append(decl.html)
            toc.append(("declaration", "Declaration"))
            hasLangToggle = decl.hasMultipleLanguages
        }
        for section in view.sections {
            let rendered = renderSection(section, context: mdContext, groups: &groups)
            if !rendered.html.isEmpty {
                parts.append(rendered.html)
                if let entry = rendered.toc { toc.append(entry) }
            }
        }
        return (parts, toc, hasLangToggle)
    }

    private static func renderSection(
        _ section: WebDocumentSection,
        context: WebMarkdownBlockRenderer.Context,
        groups: inout WebLinkGroups
    ) -> (html: String, toc: (id: String, label: String)?) {
        let heading = section.heading.flatMap { $0.isEmpty ? nil : $0 }
        if let category = WebLinkGroups.Category(sectionKind: section.kind), category != .relationships,
            groups.has(category)
        {
            let label = heading ?? category.defaultHeading
            let id = slugify(label)
            return (linkSection(id: id, heading: label, groups.take(category)), (id, label))
        }
        if section.kind == "relationships" { return ("", nil) }
        if let json = section.contentJSON,
            let structured = WebDocCRenderer.renderStructuredSection(
                kind: section.kind,
                heading: heading,
                contentJSON: json,
                rewrittenLinks: context.rewrittenLinks
            )
        {
            let label = heading ?? defaultSectionHeading(for: section.kind)
            return (structured, label.map { (slugify($0), $0) })
        }
        var body = ""
        if section.kind == "mentioned_in", let json = section.contentJSON {
            let links = StoredSectionContent.links(contentJSON: json)
            body = links.isEmpty ? "" : linkList(links.map { ($0.key, $0.title) })
        }
        if body.isEmpty {
            let markdown = section.contentJSON.flatMap(StoredSectionContent.markdown(contentJSON:)) ?? section.content
            body = WebMarkdownBlockRenderer.render(markdown, context: context)
        }
        guard !body.isEmpty else { return ("", nil) }
        let label = heading ?? defaultSectionHeading(for: section.kind)
        let id = label.map(slugify)
        let title = label.map { "<h2>\(escapeHTML($0))</h2>" } ?? ""
        let idAttr = id.map { " id=\"\($0)\"" } ?? ""
        return ("<section\(idAttr)>\(title)\(body)</section>", id.flatMap { idVal in label.map { (idVal, $0) } })
    }

    private static func defaultSectionHeading(for kind: String) -> String? {
        switch kind {
            case "discussion": "Overview"
            case "parameters": "Parameters"
            case "mentioned_in": "Mentioned in"
            case "see_also": "See Also"
            case "topics": "Topics"
            default: nil
        }
    }

    private static func linkSection(
        id: String,
        heading: String,
        // @dl:disable -- document sidebar link section and breadcrumbs
        _ groups: [(title: String?, items: [PublicRelatedDocument])]
    ) -> String {
        guard !groups.isEmpty else { return "" }
        let blocks = groups.map { group in
            let title = group.title.map { "<h3>\(escapeHTML($0))</h3>" } ?? ""
            let items = group.items.map { item in
                item.isAvailable
                    ? "<li><a href=\"\(escapeHTML(WebDocPath.href(item.path)))\">\(escapeHTML(item.title))</a></li>"
                    : "<li>\(escapeHTML(item.title))</li>"
            }
            return "\(title)<ul class=\"link-list\">\(items.joined())</ul>"
        }
        return "<section id=\"\(id)\"><h2>\(escapeHTML(heading))</h2>\(blocks.joined())</section>"
    }

    private static func trail(for view: WebDocumentView) -> [(label: String, href: String?)] {
        let segments = view.key.rawValue.split(separator: "/").map(String.init)
        var crumbs: [(label: String, href: String?)] = [("Home", "/")]
        guard segments.count > 1 else {
            crumbs.append((view.frameworkName, nil))
            return crumbs
        }
        crumbs.append((view.frameworkName, WebDocPath.href(segments[0])))
        for index in 1 ..< (segments.count - 1) {
            crumbs.append((segments[index], WebDocPath.href(segments[0 ... index].joined(separator: "/"))))
        }
        crumbs.append((view.title, nil))
        return crumbs
    }
    // @dl:enable
}
