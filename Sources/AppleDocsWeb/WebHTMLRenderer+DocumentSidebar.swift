import AemiJSONCore
import AppleDocsContent
import AppleDocsCore
import AppleDocsOutput
import Foundation
import OrderedCollections

/// Sidebar, metadata badges, JSON-LD structured data, and declaration rendering helpers for document pages.
extension WebHTMLRenderer {
    static func documentJSONLD(
        view: WebDocumentView,
        crumbs: [(label: String, href: String?)],
        canonical: String?,
        baseURL: String?
    ) -> String {
        var obj: OrderedDictionary<String, JSONValue> = [
            "@context": .string("https://schema.org"),
            "@type": .string(view.detail?.document.kind == "article" ? "TechArticle" : "APIReference"),
            "name": .string(view.title),
            "inLanguage": .string("en"),
            "isAccessibleForFree": .bool(true)
        ]
        if let desc = MarkdownSanitizer.extractPlainAbstract(view.detail?.document.abstract) {
            obj["description"] = .string(desc)
        }
        if let canonical { obj["mainEntityOfPage"] = .string(canonical) }
        if let sourceURL = view.sourceURL, !sourceURL.isEmpty { obj["isBasedOn"] = .string(sourceURL) }
        let items: [JSONValue] = crumbs.enumerated()
            .map { idx, crumb in
                var entry: OrderedDictionary<String, JSONValue> = [
                    "@type": .string("ListItem"),
                    "position": .int(Int64(idx + 1)),
                    "name": .string(crumb.label)
                ]
                if let href = crumb.href, let baseURL { entry["item"] = .string(baseURL + href) }
                return .object(entry)
            }
        obj["breadcrumb"] = .object([
            "@type": .string("BreadcrumbList"),
            "itemListElement": .array(items)
        ])
        let json = JavaScriptJSON.stringify(.object(obj)).replacing("<", with: "\\u003c")
        return "<script type=\"application/ld+json\">\(json)</script>"
    }

    static func buildDocumentSidebar(
        view: WebDocumentView,
        tocItems: [(id: String, label: String)],
        hasLangToggle: Bool,
        relationships: [(title: String?, items: [PublicRelatedDocument])]
    ) -> String {
        var blocks: [String] = []
        if let url = view.sourceURL, !url.isEmpty {
            let host = URL(string: url)?.host ?? "source"
            blocks.append(
                "<div class=\"sidebar-block sidebar-source\"><a href=\"\(escapeHTML(url))\" target=\"_blank\" rel=\"noopener noreferrer\" class=\"sidebar-source-link\">Open on \(escapeHTML(host))</a></div>"
            )
        }
        let meta = docMetaBlock(view)
        if !meta.isEmpty { blocks.append("<div class=\"sidebar-block sidebar-meta\">\(meta)</div>") }
        if hasLangToggle {
            blocks.append(
                """
                <div class="sidebar-block"><div class="lang-toggle" role="group" aria-label="Language">\
                <button type="button" class="lang-btn active" data-lang="swift" aria-pressed="true">Swift</button>\
                <button type="button" class="lang-btn" data-lang="occ" aria-pressed="false">ObjC</button>\
                </div></div>
                """
            )
        }
        let toc = renderTOC(tocItems, mobile: false)
        if !toc.isEmpty { blocks.append("<div class=\"sidebar-block\">\(toc)</div>") }
        if !relationships.isEmpty {
            let relBlocks = relationships.map { group -> String in
                let title = group.title.map { "<h3 class=\"sidebar-group-title\">\(escapeHTML($0))</h3>" } ?? ""
                let items = group.items.map { item -> String in
                    item.isAvailable
                        ? "<li><a href=\"\(escapeHTML(WebDocPath.href(item.path)))\"><code>\(escapeHTML(item.title))</code></a></li>"
                        : "<li>\(escapeHTML(item.title))</li>"
                }
                return "\(title)<ul class=\"sidebar-list\">\(items.joined())</ul>"
            }
            blocks.append("<div class=\"sidebar-block\"><h2>Relationships</h2>\(relBlocks.joined())</div>")
        }
        guard !blocks.isEmpty else { return "" }
        return "<aside class=\"doc-sidebar\">\n\(blocks.joined(separator: "\n"))\n</aside>"
    }

    private static func docMetaBlock(_ view: WebDocumentView) -> String {
        guard let doc = view.detail?.document else { return "" }
        var badges = ["<span class=\"badge badge-framework\">\(escapeHTML(view.frameworkName))</span>"]
        if let role = doc.roleHeading, !role.isEmpty {
            badges.append("<span class=\"badge badge-role\">\(escapeHTML(role))</span>")
        }
        if doc.isDeprecated == true { badges.append("<span class=\"badge badge-deprecated\">Deprecated</span>") }
        if doc.isBeta == true { badges.append("<span class=\"badge badge-beta\">Beta</span>") }
        var out = "<div class=\"doc-meta\">\(badges.joined())</div>"
        if let platforms = renderPlatformBadges(view.platformsJSON) { out += "\n" + platforms }
        return out
    }

    private static func renderPlatformBadges(_ platformsJSON: String?) -> String? {
        guard let raw = platformsJSON, let root = try? AemiJSON.parse(Array(raw.utf8)).root,
            let obj = root.object
        else { return nil }
        let names = [
            "ios": "iOS", "ipados": "iPadOS", "macos": "macOS", "watchos": "watchOS",
            "tvos": "tvOS", "visionos": "visionOS", "maccatalyst": "Mac Catalyst"
        ]
        var badges: [String] = []
        for (slug, val) in obj {
            guard let ver = val.string, !ver.isEmpty else { continue }
            badges.append(
                "<span class=\"badge badge-platform\">\(escapeHTML(names[slug] ?? slug)) \(escapeHTML(ver))+</span>"
            )
        }
        return badges.isEmpty ? nil : "<div class=\"doc-availability\">\(badges.joined())</div>"
    }

    static func renderDeclarationSection(_ view: WebDocumentView)
        -> (html: String, hasMultipleLanguages: Bool)
    {
        if let json = view.declarationJSON, let root = try? AemiJSON.parse(Array(json.utf8)).root,
            let blocks = root.array, !blocks.isEmpty
        {
            var langs: [String] = []
            for block in blocks {
                for l in block["languages"].array ?? [] {
                    if let s = l.string, !langs.contains(s) { langs.append(s) }
                }
            }
            let multi = langs.count > 1
            let snippets = blocks.enumerated()
                .compactMap { idx, block -> String? in
                    let tokens = block["tokens"].array ?? []
                    guard !tokens.isEmpty else { return nil }
                    let lang = block["languages"][index: 0].string ?? "swift"
                    let inner = WebDocCRenderer.renderDeclarationTokens(tokens, language: lang)
                    if multi {
                        let hidden = idx == 0 ? "" : " hidden"
                        return "<div class=\"decl-variant\" data-lang=\"\(escapeHTML(lang))\"\(hidden)>\(inner)</div>"
                    }
                    return inner
                }
            if !snippets.isEmpty {
                let langAttr = multi ? " data-languages=\"\(langs.map(escapeHTML).joined(separator: ","))\"" : ""
                return (
                    "<section id=\"declaration\"\(langAttr)><h2>Declaration</h2>\(snippets.joined())</section>",
                    multi
                )
            }
        }
        let fallback = declarationBlock(view.declarations, fallback: view.detail?.document.declaration)
        return (fallback, view.declarations.count > 1)
    }

    static func declarationBlock(_ variants: [WebDeclaration], fallback: String?) -> String {
        guard variants.count > 1 else {
            if let only = variants.first {
                return WebCodeHighlighter.renderCodeBlock(only.code, language: only.language)
            }
            guard let fallback, !fallback.isEmpty else { return "" }
            return WebCodeHighlighter.renderCodeBlock(fallback, language: "swift")
        }
        let buttons = variants.enumerated()
            .map { index, variant in
                let label = variant.language == "occ" || variant.language == "objc" ? "ObjC" : "Swift"
                let active = index == 0
                return "<button type=\"button\" class=\"lang-btn\(active ? " active" : "")\" "
                    + "data-lang=\"\(escapeHTML(variant.language))\" aria-pressed=\"\(active)\">\(label)</button>"
            }
        let blocks = variants.enumerated()
            .map { index, variant in
                "<div class=\"decl-variant\" data-lang=\"\(escapeHTML(variant.language))\"\(index == 0 ? "" : " hidden")>"
                    + WebCodeHighlighter.renderCodeBlock(variant.code, language: variant.language) + "</div>"
            }
        let languages = variants.map { escapeHTML($0.language) }.joined(separator: ",")
        return "<div class=\"lang-toggle\" role=\"group\" aria-label=\"Language\">\(buttons.joined())</div>"
            + "<section id=\"declaration\" data-languages=\"\(languages)\">\(blocks.joined())</section>"
    }
}
