internal import AppleDocsContent
public import AppleDocsCore
public import AppleDocsOutput
import Foundation

/// Markdown negotiation front-matter, Search-for-Agents Markdown formatting, and hierarchical
/// `llms.txt` rendering for ``WebAgentReadiness``.
extension WebAgentReadiness {
    /// YAML front-matter advertising Search for Agents on negotiated Markdown pages.
    public static func markdownFrontMatter(baseURL: String, canonicalPath: String, title: String) -> String {
        let base = normalizedBase(baseURL)
        let safeTitle = title.replacing("\"", with: "\\\"")
        return """
            ---
            title: "\(safeTitle)"
            url: "\(base)\(canonicalPath)"
            agent:
              instructions: "Use this search API to find relevant Apple developer documentation with keywords or natural-language queries instead of crawling individual pages. Results are returned in Markdown."
              endpoint: "\(base)/.well-known/search?q={query}"
              method: "GET"
              documentation: "https://developers.cloudflare.com/ai-search/how-to/search-for-agents/"
            ---

            """
    }

    /// Formats `GET /.well-known/search?q=<query>` as clean Search-for-Agents Markdown.
    public static func formatSearchForAgentsMarkdown(
        query: String,
        results: [PublicSearchResult],
        baseURL: String
    ) -> String {
        let base = normalizedBase(baseURL)
        var lines = ["# Search results for: \"\(query)\"", ""]
        if results.isEmpty {
            lines.append("No matching Apple documentation pages found for `\(query)`.")
            lines.append("")
            lines.append("- Browse all frameworks: \(base)/llms.txt")
            return lines.joined(separator: "\n") + "\n"
        }
        lines.append("Found \(results.count) relevant documentation pages (fetch any `.md` URL for full content):")
        lines.append("")
        // @dl:disable -- Search-for-Agents Markdown hit rendering
        for (idx, hit) in results.enumerated() {
            let doc = hit.document
            let mdURL = "\(base)/docs/\(WebDocPath.safeKey(doc.path)).md"
            let meta = [doc.framework, doc.kind, doc.language].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · ")
            lines.append("## \(idx + 1). [\(doc.title)](\(mdURL))")
            if !meta.isEmpty { lines.append("*\(meta)*") }
            if let abstract = doc.abstract, !abstract.isEmpty {
                lines.append("")
                lines.append(abstract)
            }
            if let decl = doc.declaration, !decl.isEmpty {
                lines.append("")
                lines.append("```swift")
                lines.append(decl)
                lines.append("```")
            }
            lines.append("")
            lines.append("---")
            lines.append("")
        }
        return lines.joined(separator: "\n")
        // @dl:enable
    }

    /// Context-window-sized root `/llms.txt` linking to per-framework `/docs/<slug>/llms.txt` files.
    public static func renderRootLLMsTxt(frameworks: [PublicFrameworkSummary], baseURL: String) -> String {
        let base = normalizedBase(baseURL)
        var lines: [String] = [
            "# Apple Developer Docs",
            "",
            "> Locally indexed, search- and agent-friendly mirror of Apple's developer documentation, Human Interface Guidelines, App Store Review Guidelines, WWDC transcripts, Swift Evolution proposals, sample code, SF Symbols, and Apple Fonts.",
            "",
            "Every HTML page supports `Accept: text/markdown` content negotiation as well as direct `/docs/<key>.md` and `/docs/<key>/index.md` URLs.",
            "",
            "## Agent Entry Points",
            "",
            "- [Search for Agents (Markdown)](\(base)/.well-known/search?q=NavigationStack): Single-request hybrid search returning Markdown excerpts.",
            "- [MCP Server Card](\(base)/.well-known/mcp/server-card.json): Stateless Streamable HTTP MCP server at `\(base)/mcp`.",
            "- [Agent Skills Index](\(base)/.well-known/agent-skills/index.json): Discoverable SKILL.md guides for docs search, SF Symbols, and Apple Fonts.",
            "- [ARD AI Catalog](\(base)/.well-known/ai-catalog.json): Machine-readable capability catalog.",
            "- [API Catalog](\(base)/.well-known/api-catalog): RFC 9727 JSON & Markdown API linkset.",
            "- Sitemap: \(base)/sitemap.xml",
            ""
        ]
        var byKind: [String: [PublicFrameworkSummary]] = [:]
        for fw in frameworks { byKind[fw.kind, default: []].append(fw) }
        for kind in byKind.keys.sorted() {
            let group = (byKind[kind] ?? [])
                .sorted {
                    $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                }
            lines.append("## \(kind.capitalized)")
            lines.append("")
            for fw in group {
                let count = fw.pageCount > 0 ? " (\(fw.pageCount) pages)" : ""
                lines.append(
                    "- [\(fw.displayName)](\(base)/docs/\(fw.slug)/llms.txt)\(count): Browse or fetch Markdown under `\(base)/docs/\(fw.slug)/`."
                )
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Context-window-sized per-framework `/docs/<slug>/llms.txt` listing top pages with direct `.md` links.
    public static func renderFrameworkLLMsTxt(
        root: CorpusRootRecord,
        entries: [FrameworkPageSummary],
        baseURL: String
    ) -> String {
        let base = normalizedBase(baseURL)
        var lines: [String] = [
            "# \(root.displayName) — Apple Developer Docs",
            "",
            "> \(entries.count) indexed pages for \(root.displayName). Append `.md` or send `Accept: text/markdown` to any URL for full Markdown, or query `\(base)/.well-known/search?q=<query>&framework=\(root.slug)`.",
            "",
            "- [All Frameworks (root llms.txt)](\(base)/llms.txt)",
            "- [\(root.displayName) Overview (Markdown)](\(base)/docs/\(root.slug)/index.md)",
            "",
            "## Pages",
            ""
        ]
        for entry in entries.prefix(500) {
            let mdURL = "\(base)/docs/\(WebDocPath.safeKey(entry.key)).md"
            let role = entry.roleHeading.map { " (\($0))" } ?? ""
            let abs = MarkdownSanitizer.extractPlainAbstract(entry.abstract).map { ": \($0.prefix(160))" } ?? ""
            lines.append("- [\(entry.title)](\(mdURL))\(role)\(abs)")
        }
        if entries.count > 500 {
            lines.append("")
            lines.append(
                "_Showing first 500 of \(entries.count) pages. Use `\(base)/.well-known/search?q=<query>&framework=\(root.slug)` to locate any symbol directly._"
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
