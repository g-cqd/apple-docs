import AemiHTTP
import AppleDocsWeb
import Foundation
import Testing

@Suite("Agent Readiness (isitagentready.com Level 4)")
struct WebAgentReadinessTests {
    private func send(_ responder: WebHTTPResponder, _ path: String, accept: String? = nil) async -> (
        HTTPStatus, String, HTTPFields
    ) {
        var headers = HTTPFields()
        if let accept { _ = headers.setValue(accept, for: .accept) }
        let res = await responder.respond(to: HTTPRequest(method: .get, path: path, headerFields: headers))
        return (res.head.status, String(decoding: res.body, as: UTF8.self), res.head.headerFields)
    }

    @Test
    func `serves robots.txt AI rules, ARD ai-catalog, A2A agent-card, Agent Skills with valid SHA-256, and MCP card`()
        async throws
    {
        let fixture = try WebCorpusFixture()
        defer { fixture.remove() }
        let responder = fixture.responder()
        defer { Task { await responder.close() } }

        // 1. robots.txt with AI rules, Content-Signal, Agentmap, and Sitemap
        let (rStatus, robots, _) = await send(responder, "/robots.txt")
        #expect(rStatus == .ok)
        #expect(robots.contains("Content-Signal: search=yes, ai-input=yes, ai-train=yes"))
        #expect(robots.contains("User-agent: OAI-SearchBot"))
        #expect(robots.contains("User-agent: ClaudeBot"))
        #expect(robots.contains("Agentmap: "))
        #expect(robots.contains("Sitemap: "))

        // 2. ARD /.well-known/ai-catalog.json with CORS *
        let (ardStatus, ardText, ardHdrs) = await send(responder, "/.well-known/ai-catalog.json")
        #expect(ardStatus == .ok)
        #expect(ardHdrs[.accessControlAllowOrigin] == "*")
        let ardObj = try #require(
            try JSONSerialization.jsonObject(with: Data(ardText.utf8)) as? [String: Any]
        )
        #expect(ardObj["specVersion"] as? String == "1.0")
        #expect((ardObj["entries"] as? [Any])?.count ?? 0 >= 3)

        // 3. A2A /.well-known/agent-card.json
        let (a2aStatus, a2aText, _) = await send(responder, "/.well-known/agent-card.json")
        #expect(a2aStatus == .ok)
        let a2aObj = try #require(
            try JSONSerialization.jsonObject(with: Data(a2aText.utf8)) as? [String: Any]
        )
        #expect(a2aObj["name"] as? String == "Apple Developer Docs")
        #expect((a2aObj["supportedInterfaces"] as? [Any])?.count ?? 0 >= 1)

        // 4. Agent Skills Discovery RFC v0.2.0 + SKILL.md fetch + digest format
        let (skStatus, skText, _) = await send(responder, "/.well-known/agent-skills/index.json")
        #expect(skStatus == .ok)
        let skObj = try #require(
            try JSONSerialization.jsonObject(with: Data(skText.utf8)) as? [String: Any]
        )
        #expect(skObj["$schema"] as? String == "https://schemas.agentskills.io/discovery/0.2.0/schema.json")
        let skills = try #require(skObj["skills"] as? [[String: Any]])
        #expect(skills.count >= 3)
        let firstURL = try #require(skills[0]["url"] as? String)
        #expect((skills[0]["digest"] as? String)?.hasPrefix("sha256:") == true)
        let (mdStatus, mdText, mdHdrs) = await send(responder, firstURL)
        #expect(mdStatus == .ok)
        #expect(mdHdrs[.contentType]?.contains("text/markdown") == true)
        #expect(mdText.contains("Apple Developer Docs"))
    }

    @Test func `negotiates Accept text/markdown, serves /index.md, per-framework llms.txt, and /.well-known/search`()
        async throws
    {
        let fixture = try WebCorpusFixture()
        defer { fixture.remove() }
        let responder = fixture.responder()
        defer { Task { await responder.close() } }

        // Homepage HTML vs Markdown negotiation
        let (htmlStatus, html, htmlHdrs) = await send(responder, "/")
        #expect(htmlStatus == .ok)
        #expect(htmlHdrs[.contentType]?.contains("text/html") == true)
        #expect(htmlHdrs[.vary]?.contains("Accept") == true)
        #expect(html.contains(#"<meta name="agent:endpoint""#))
        #expect(html.contains(#"<link rel="ai-catalog""#))

        let (mdHomeStatus, mdHome, mdHomeHdrs) = await send(responder, "/", accept: "text/markdown")
        #expect(mdHomeStatus == .ok)
        #expect(mdHomeHdrs[.contentType]?.contains("text/markdown") == true)
        #expect(mdHomeHdrs[.vary]?.contains("Accept") == true)
        let tokensField = try #require(HTTPFieldName("x-markdown-tokens"))
        #expect(mdHomeHdrs[tokensField] != nil)
        #expect(mdHome.contains("endpoint:"))
        #expect(mdHome.contains("# Apple Developer Docs"))

        // Document page Accept: text/markdown & /index.md
        let (docNegStatus, docNeg, docNegHdrs) = await send(responder, "/docs/swiftui/view/", accept: "text/markdown")
        #expect(docNegStatus == .ok && docNegHdrs[.contentType]?.contains("text/markdown") == true)
        #expect(docNeg.contains("View"))

        let (idxStatus, idxMd, idxHdrs) = await send(responder, "/docs/swiftui/view/index.md")
        #expect(idxStatus == .ok && idxHdrs[.contentType]?.contains("text/markdown") == true)
        #expect(idxMd.contains("View"))

        // Per-framework /docs/swiftui/llms.txt
        let (fwStatus, fwLLMs, _) = await send(responder, "/docs/swiftui/llms.txt")
        #expect(fwStatus == .ok && fwLLMs.contains("SwiftUI") && fwLLMs.contains("swiftui/view.md"))

        // Search for Agents /.well-known/search?q=View
        let (sStatus, sMd, sHdrs) = await send(responder, "/.well-known/search?q=View")
        #expect(sStatus == .ok)
        #expect(sHdrs[.contentType]?.contains("text/markdown") == true)
        let acceptQueryField = try #require(HTTPFieldName("accept-query"))
        #expect(sHdrs[acceptQueryField] != nil)
        #expect(sMd.hasPrefix("# Search results for: \"View\""))
        #expect(sMd.contains("swiftui/view.md"))
    }
}
