import AemiJSONCore
import AppleDocsCore
import AppleDocsOutput
import Foundation
import OrderedCollections

/// A2A Agent Card, ARD AI Catalog, and Agent Skills Discovery RFC v0.2.0 manifests for ``WebAgentReadiness``.
extension WebAgentReadiness {
    /// Agent Skills served at `/.well-known/agent-skills/<name>/SKILL.md` and indexed by `index.json`.
    // @dl:disable -- declarative Agent Skills, ARD ai-catalog, and A2A JSON manifests
    public static func skills(baseURL: String) -> [SkillDescriptor] {
        let base = normalizedBase(baseURL)
        return [
            docsSearchSkill(base: base),
            sfSymbolsSkill(base: base),
            appleFontsSkill(base: base)
        ]
    }

    private static func docsSearchSkill(base: String) -> SkillDescriptor {
        SkillDescriptor(
            name: "apple-docs-search",
            description:
                "Search and read 398,000+ Apple developer docs (DocC, HIG, WWDC, Swift Evolution, Sample Code, Swift Book) via Markdown content negotiation, Search for Agents, or MCP.",
            markdown: """
                ---
                name: apple-docs-search
                description: Search and read Apple developer documentation in token-lean Markdown via Search for Agents, Accept: text/markdown, or MCP.
                ---

                # Apple Developer Docs Search & Read

                - Search for Agents (Markdown): `GET \(base)/.well-known/search?q=NavigationStack`
                - Direct Markdown page: send `Accept: text/markdown` to `/docs/<key>/`, or fetch `/docs/<key>.md` or `/docs/<key>/index.md`
                - Per-framework index: `\(base)/llms.txt` and `\(base)/docs/<framework-slug>/llms.txt`
                - Streamable HTTP MCP: `\(base)/mcp` (server card: `\(base)/.well-known/mcp/server-card.json`)
                """
        )
    }

    private static func sfSymbolsSkill(base: String) -> SkillDescriptor {
        SkillDescriptor(
            name: "apple-sf-symbols",
            description:
                "Search 11,551 public & private SF Symbols and fetch customizable pure-vector SVGs or raster PNGs across all 9 weights and 3 scales.",
            markdown: """
                ---
                name: apple-sf-symbols
                description: Search Apple SF Symbols and render vector SVGs or PNGs with weight, scale, size, and color parameters.
                ---

                # Apple SF Symbols API

                - Search: `GET \(base)/api/symbols/search?q=star&scope=public&limit=20`
                - Metadata (categories, keywords, availability, Unicode codepoint): `GET \(base)/api/symbols/public/star.fill.json`
                - Vector SVG: `GET \(base)/api/symbols/public/star.fill.svg?weight=semibold&scale=large&size=128&fg=%230066cc`
                - Raster PNG: `GET \(base)/api/symbols/public/star.fill.png?weight=bold&scale=medium&size=256&fg=%23000000`
                - MCP tools: `search_sf_symbols`, `render_sf_symbol`.
                """
        )
    }

    private static func appleFontsSkill(base: String) -> SkillDescriptor {
        SkillDescriptor(
            name: "apple-fonts",
            description:
                "List official Apple typography families (SF Pro, SF Compact, SF Mono, New York, SF Arabic, SF Armenian, SF Georgian, SF Hebrew) and render SVG previews.",
            markdown: """
                ---
                name: apple-fonts
                description: Inspect Apple system font families, variable axes, and render text previews via HTTP API or MCP.
                ---

                # Apple Fonts API

                - List families & files: `GET \(base)/api/fonts`
                - Render preview SVG: `GET \(base)/api/fonts/text.svg?font=<id>&text=Hello&size=48`
                - Download family ZIP: `GET \(base)/api/fonts/family/<family-id>.zip`
                - MCP tools: `list_apple_fonts`, `render_font_text`.
                """
        )
    }

    /// Agent Skills Discovery RFC v0.2.0 `/.well-known/agent-skills/index.json`.
    public static func agentSkillsIndexJSON(baseURL: String) -> String {
        let entries: [JSONValue] = skills(baseURL: baseURL)
            .map { skill in
                .object([
                    "name": .string(skill.name),
                    "type": .string("skill-md"),
                    "description": .string(skill.description),
                    "url": .string(skill.path),
                    "digest": .string("sha256:\(skill.sha256Hex)")
                ])
            }
        return JavaScriptJSON.stringify(
            .object([
                "$schema": .string("https://schemas.agentskills.io/discovery/0.2.0/schema.json"),
                "skills": .array(entries)
            ])
        )
    }

    /// ARD v0.9 / ai-catalog 1.0 manifest at `/.well-known/ai-catalog.json`.
    public static func ardCatalogJSON(baseURL: String) -> String {
        let base = normalizedBase(baseURL)
        let host = hostFromBase(base)
        let manifest: JSONValue = .object([
            "specVersion": .string("1.0"),
            "host": .object([
                "displayName": .string("Apple Developer Docs"),
                "identifier": .string("did:web:\(host)"),
                "documentationUrl": .string("\(base)/")
            ]),
            "entries": .array([
                ardEntry(
                    id: "urn:air:\(host):mcp:apple-docs",
                    name: "Apple Developer Docs MCP Server",
                    type: "application/mcp-server-card+json",
                    url: "\(base)/.well-known/mcp/server-card.json",
                    description:
                        "Stateless Streamable HTTP MCP server for Apple developer docs, SF Symbols, and Fonts.",
                    tags: ["apple", "swift", "documentation", "mcp"],
                    queries: [
                        "Search SwiftUI NavigationStack API documentation", "Read App Store Review Guideline 3.1.1"
                    ]
                ),
                ardEntry(
                    id: "urn:air:\(host):skills:index",
                    name: "Apple Docs Agent Skills",
                    type: "application/agent-skills+json",
                    url: "\(base)/.well-known/agent-skills/index.json",
                    description: "Agent skills for docs search, Markdown retrieval, SF Symbols, and Apple Fonts.",
                    tags: ["agent-skills", "apple-docs"],
                    queries: ["How do I fetch Apple developer docs as Markdown?", "How do I render an SF Symbol SVG?"]
                ),
                ardEntry(
                    id: "urn:air:\(host):search:agents",
                    name: "Search for Agents (Markdown)",
                    type: "text/markdown",
                    url: "\(base)/.well-known/search",
                    description:
                        "Hybrid BM25F + asymmetric BBQ semantic search across 398,000+ Apple docs returning Markdown.",
                    tags: ["search", "markdown", "apple"],
                    queries: ["WKWebView evaluateJavaScript completionHandler", "SwiftData ModelContainer migration"]
                ),
                ardEntry(
                    id: "urn:air:\(host):docs:llms-txt",
                    name: "Apple Developer Docs llms.txt",
                    type: "text/plain",
                    url: "\(base)/llms.txt",
                    description: "Structured root index linking per-framework llms.txt files and Markdown doc URLs.",
                    tags: ["llms.txt", "documentation"],
                    queries: ["List all Apple frameworks and collections", "Where is the SwiftUI llms.txt index?"]
                )
            ])
        ])
        return JavaScriptJSON.stringify(manifest)
    }

    // swiftlint:disable:next function_parameter_count
    private static func ardEntry(
        id: String,
        name: String,
        type: String,
        url: String,
        description: String,
        tags: [String],
        queries: [String]
    ) -> JSONValue {
        .object([
            "identifier": .string(id),
            "displayName": .string(name),
            "type": .string(type),
            "url": .string(url),
            "description": .string(description),
            "tags": .array(tags.map(JSONValue.string)),
            "representativeQueries": .array(queries.map(JSONValue.string))
        ])
    }

    /// A2A Agent Card at `/.well-known/agent-card.json`.
    public static func a2aAgentCardJSON(baseURL: String) -> String {
        let base = normalizedBase(baseURL)
        let card: JSONValue = .object([
            "name": .string("Apple Developer Docs"),
            "version": .string(AppleDocsVersion.current),
            "description": .string(
                "Offline-indexed Apple developer documentation, HIG, WWDC transcripts, Swift Evolution proposals, SF Symbols, and Apple Fonts."
            ),
            "url": .string("\(base)/"),
            "supportedInterfaces": .array([
                .object(["url": .string("\(base)/mcp"), "protocol": .string("mcp-streamable-http")]),
                .object(["url": .string("\(base)/.well-known/search"), "protocol": .string("http-markdown-search")])
            ]),
            "capabilities": .object(["streaming": .bool(false), "pushNotifications": .bool(false)]),
            "skills": .array([
                .object([
                    "id": .string("search-docs"),
                    "name": .string("Search Apple Documentation"),
                    "description": .string("Hybrid keyword and semantic search across 398,000+ Apple docs pages.")
                ]),
                .object([
                    "id": .string("read-doc"),
                    "name": .string("Read Documentation in Markdown"),
                    "description": .string("Retrieve any DocC, HIG, WWDC, or Swift Evolution page as clean Markdown.")
                ]),
                .object([
                    "id": .string("sf-symbols-and-fonts"),
                    "name": .string("SF Symbols & Apple Fonts"),
                    "description": .string("Search and render 11,551 SF Symbols and 8 Apple font families.")
                ])
            ])
        ])
        return JavaScriptJSON.stringify(card)
    }
    // @dl:enable
}
