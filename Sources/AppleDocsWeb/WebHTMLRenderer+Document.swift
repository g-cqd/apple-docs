import AppleDocsContent
import AppleDocsCore
import AppleDocsOutput

extension WebHTMLRenderer {
    /// Renders a `/docs/<key>/` (and `/doc/<key>`) page matching Bun's layout: breadcrumbs, `<article class="doc-article">`
    /// with structured DocC sections & `AemiLexers` syntax highlighting, plus `<aside class="doc-sidebar">` containing
    /// Original-resource link, framework/role/deprecated/beta + platform badges, Swift/ObjC toggle, TOC, and relationships.
    public static func renderDocumentPage(_ view: WebDocumentView) -> String {
        var groups = WebLinkGroups(view.related)
        let built = buildArticleParts(view: view, groups: &groups)
        let relationships = groups.take(.relationships)
        var articleParts = built.parts
        var tocItems = built.toc
        for category in WebLinkGroups.Category.allCases where category != .relationships {
            let html = linkSection(
                id: slugify(category.defaultHeading),
                heading: category.defaultHeading,
                groups.take(category)
            )
            if !html.isEmpty {
                articleParts.append(html)
                tocItems.append((slugify(category.defaultHeading), category.defaultHeading))
            }
        }
        if !view.children.isEmpty {
            let heading = view.detail == nil ? "Contents" : "In This Section"
            let id = slugify(heading)
            articleParts.append(
                "<section id=\"\(id)\"><h2>\(heading)</h2>\(linkList(view.children.map { ($0.path, $0.title) }))</section>"
            )
            tocItems.append((id, heading))
        }
        let sidebarHTML = buildDocumentSidebar(
            view: view,
            tocItems: tocItems,
            hasLangToggle: built.hasLangToggle,
            relationships: relationships
        )
        let mdAlt =
            "<link rel=\"alternate\" type=\"text/markdown\" href=\"/docs/\(escapeHTML(WebDocPath.safeKey(view.key.rawValue))).md\">"
        let body = [
            breadcrumbs(trail(for: view)),
            renderTOC(tocItems, mobile: true),
            "<article class=\"doc-article\">\n\(articleParts.joined(separator: "\n"))\n</article>",
            sidebarHTML
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
        return page(
            title: "\(view.title) — \(siteName)",
            description: view.detail?.document.abstract,
            alternate: view.sourceURL,
            ogType: "article",
            headExtra: mdAlt,
            mainClass: sidebarHTML.isEmpty ? "main-content" : "main-content has-sidebar",
            scripts: built.hasLangToggle ? ["lang-toggle.js"] : [],
            body: body
        )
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
        if let abstract = detail.document.abstract, !abstract.isEmpty {
            parts.append("<p>\(WebMarkdownBlockRenderer.renderInline(abstract))</p>")
        }
        let decl = renderDeclarationSection(view)
        if !decl.html.isEmpty {
            parts.append(decl.html)
            toc.append(("declaration", "Declaration"))
            hasLangToggle = decl.hasMultipleLanguages
        }
        for section in view.sections {
            let rendered = renderSection(section, groups: &groups)
            if !rendered.html.isEmpty {
                parts.append(rendered.html)
                if let entry = rendered.toc { toc.append(entry) }
            }
        }
        return (parts, toc, hasLangToggle)
    }

    private static func renderSection(
        _ section: WebDocumentSection,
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
                contentJSON: json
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
            body = WebMarkdownBlockRenderer.render(markdown)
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
}
