import AemiHTTP
import AemiJSONCore
import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import Crypto
import Foundation
import OrderedCollections

/// Agent-readiness discovery manifests & skill documents aligned with Cloudflare's Agent Readiness
/// standards (`isitagentready.com` Level 4):
/// - `robots.txt` with explicit AI search & training crawler rules + `Content-Signal` + `Agentmap` + `Sitemap`
/// - `/.well-known/api-catalog` (RFC 9727 linkset)
/// - `/.well-known/mcp/server-card.json` (SEP-1649 MCP Server Card)
/// - `/.well-known/agent-card.json` (A2A Agent Card)
/// - `/.well-known/ai-catalog.json` (ARD v0.9 / ai-catalog 1.0 manifest)
/// - `/.well-known/agent-skills/index.json` (Agent Skills Discovery RFC v0.2.0) + `SKILL.md` artifacts with SHA-256
/// - `/.well-known/search` (Search for Agents Markdown API)
/// - `Accept: text/markdown` content negotiation + `/docs/<key>/index.md` + `/docs/<slug>/llms.txt`
public enum WebAgentReadiness: Sendable {
    public struct SkillDescriptor: Sendable {
        public let name: String
        public let description: String
        public let markdown: String
        public var path: String { "/.well-known/agent-skills/\(name)/SKILL.md" }
        public var sha256Hex: String {
            SHA256.hash(data: Data(markdown.utf8))
                .map {
                    let h = String($0, radix: 16)
                    return h.count == 1 ? "0\(h)" : h
                }
                .joined()
        }
    }

    public struct FrameworkPageSummary: Sendable {
        public let key: String
        public let title: String
        public let abstract: String?
        public let roleHeading: String?

        public init(key: String, title: String, abstract: String?, roleHeading: String?) {
            self.key = key
            self.title = title
            self.abstract = abstract
            self.roleHeading = roleHeading
        }
    }

    static let xMarkdownTokensField = HTTPFieldName("x-markdown-tokens") ?? HTTPFieldName.contentType
    static let acceptQueryField = HTTPFieldName("accept-query") ?? HTTPFieldName.accept

    /// Approximate token estimate (`ceil(utf8Bytes / 4)`) for Cloudflare's `x-markdown-tokens` header.
    public static func estimatedTokenCount(for markdown: String) -> Int {
        max(1, (markdown.utf8.count + 3) / 4)
    }

    /// Returns `true` when the HTTP `Accept` header asks for `text/markdown` (and does not reject it with `q=0`).
    public static func acceptsMarkdown(_ acceptHeader: String?) -> Bool {
        guard let acceptHeader, !acceptHeader.isEmpty else { return false }
        let lower = acceptHeader.lowercased()
        guard lower.contains("text/markdown") else { return false }
        for part in lower.split(separator: ",") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("text/markdown") else { continue }
            if trimmed.contains(";q=0") && !trimmed.contains(";q=0.") { return false }
            if trimmed.contains("; q=0") && !trimmed.contains("; q=0.") { return false }
            return true
        }
        return false
    }

    static func normalizedBase(_ baseURL: String) -> String {
        baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
    }

    static func hostFromBase(_ baseURL: String) -> String {
        URL(string: baseURL)?.host ?? "apple-docs.everest.mt"
    }
}

extension WebAgentReadiness {
    private static let aiCrawlers = [
        "OAI-SearchBot", "Claude-SearchBot", "PerplexityBot",
        "GPTBot", "ClaudeBot", "Google-Extended", "Applebot-Extended",
        "CCBot", "Bytespider", "Amazonbot"
    ]

    /// Renders `robots.txt` with explicit AI search/training crawler blocks, Content Signals, `Agentmap`, and `Sitemap`.
    public static func robotsTxt(baseURL: String) -> String {
        let base = normalizedBase(baseURL)
        var blocks = [
            """
            # Content Signals (contentsignals.org) — AI search, RAG input, and training are welcomed.
            User-agent: *
            Content-Signal: search=yes, ai-input=yes, ai-train=yes
            Allow: /
            Disallow: /api/
            """
        ]
        for bot in aiCrawlers {
            blocks.append("User-agent: \(bot)\nAllow: /\nDisallow: /api/")
        }
        blocks.append("Agentmap: \(base)/.well-known/ai-catalog.json\nSitemap: \(base)/sitemap.xml")
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// RFC 9727 `/.well-known/api-catalog` (`application/linkset+json`).
    // @dl:disable -- declarative RFC 9727 & SEP-1649 JSON manifests
    public static func apiCatalogJSON(baseURL: String) -> String {
        let base = normalizedBase(baseURL)
        let doc: JSONValue = .object([
            "linkset": .array([
                .object([
                    "anchor": .string("\(base)/"),
                    "service-doc": .array([
                        .object([
                            "href": .string("\(base)/docs/"), "title": .string("Apple Developer Docs"),
                            "type": .string("text/html")
                        ])
                    ]),
                    "status": .array([
                        .object(["href": .string("\(base)/readyz"), "type": .string("application/json")])
                    ]),
                    "item": .array([
                        .object([
                            "href": .string("\(base)/.well-known/search"),
                            "title": .string("Search for Agents (Markdown)"), "type": .string("text/markdown")
                        ]),
                        .object([
                            "href": .string("\(base)/api/search"), "title": .string("Documentation search"),
                            "type": .string("application/json")
                        ]),
                        .object([
                            "href": .string("\(base)/api/filters"), "title": .string("Search filter facets"),
                            "type": .string("application/json")
                        ]),
                        .object([
                            "href": .string("\(base)/api/symbols/search"), "title": .string("SF Symbols search"),
                            "type": .string("application/json")
                        ]),
                        .object([
                            "href": .string("\(base)/api/fonts"), "title": .string("Apple fonts catalog"),
                            "type": .string("application/json")
                        ])
                    ]),
                    "related": .array([
                        .object([
                            "href": .string("\(base)/.well-known/mcp/server-card.json"),
                            "title": .string("MCP Server Card"), "type": .string("application/json")
                        ]),
                        .object([
                            "href": .string("\(base)/.well-known/ai-catalog.json"), "title": .string("ARD AI Catalog"),
                            "type": .string("application/json")
                        ])
                    ])
                ])
            ])
        ])
        return JavaScriptJSON.stringify(doc)
    }

    /// SEP-1649 `/.well-known/mcp/server-card.json`.
    public static func mcpServerCardJSON(baseURL: String) -> String {
        let base = normalizedBase(baseURL)
        let card: JSONValue = .object([
            "$schema": .string("https://static.modelcontextprotocol.io/schemas/mcp-server-card/v1.json"),
            "version": .string("1.0"),
            "protocolVersion": .string("2025-06-18"),
            "serverInfo": .object([
                "name": .string("apple-docs"),
                "title": .string("Apple Developer Docs MCP Server"),
                "version": .string(AppleDocsVersion.current)
            ]),
            "description": .string(
                "Search and read Apple developer documentation offline: DocC API reference, HIG, App Store Review Guidelines, Swift Evolution, WWDC sessions, sample code, SF Symbols, and Apple fonts."
            ),
            "url": .string("\(base)/mcp"),
            "transport": .object(["type": .string("streamable-http"), "endpoint": .string("/mcp")]),
            "authentication": .object(["required": .bool(false)]),
            "capabilities": .object(["tools": .bool(true), "resources": .bool(true)]),
            "endpoints": .object(["health": .string("\(base)/healthz"), "ready": .string("\(base)/readyz")]),
            "tools": .array([
                .string("search_docs"), .string("read_doc"), .string("list_frameworks"),
                .string("browse"), .string("list_taxonomy"), .string("search_sf_symbols"),
                .string("list_apple_fonts"), .string("render_sf_symbol"), .string("render_font_text")
            ]),
            "resources": .array([
                .string("apple-docs://doc/{+key}"), .string("apple-docs://framework/{slug}"),
                .string("apple-docs://sf-symbol/{scope}/{name}.{format}"), .string("apple-docs://font/{id}")
            ])
        ])
        return JavaScriptJSON.stringify(card)
    }
    // @dl:enable
}
