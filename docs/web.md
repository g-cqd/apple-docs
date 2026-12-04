# Web Server, Static Site & Agent Readiness

`apple-docs web` serves an interactive documentation site, read-only JSON API, and Level 5 (Agent-Native) discovery surface on [`g-cqd/AemiHTTP`](https://github.com/g-cqd/AemiHTTP), or exports a pre-compressed static site.

## Running Locally & Exporting

```sh
# Local SSR server + JSON API + Agent Readiness endpoints
apple-docs web serve --host 127.0.0.1 --port 3134 --db ~/.apple-docs/apple-docs-v1.db

# Export an atomically replaced static site (with .zst and .gz sidecars)
apple-docs web build ./dist --db ~/.apple-docs/apple-docs-v1.db --precompress
```

## HTML & JSON API Routes

| Route | Response |
|---|---|
| `/`, `/index.html`, `/index.md` | Corpus home (HTML or Markdown) |
| `/docs/<key>`, `/docs/<key>/index.md` | Rendered documentation page (HTML, or Markdown via `.md` or `Accept: text/markdown`) |
| `/docs/<slug>/llms.txt`, `/llms.txt` | Per-framework and global LLM navigation indexes |
| `/search`, `/symbols`, `/fonts` | Interactive search, SF Symbols browser, and Apple Fonts previewer |
| `/api/search`, `/api/filters`, `/api/doc`, `/api/frameworks` | Read-only documentation JSON API |
| `/api/symbols`, `/api/symbols/search`, `/api/symbols/index.json`, `/api/symbols/<scope>/<name>.json`, `/api/symbols/<scope>/<name>.svg` | SF Symbols metadata & sandboxed SVG assets |
| `/api/fonts`, `/api/fonts/faces.css`, `/api/fonts/text.svg`, `/api/fonts/file/<id>`, `/api/fonts/family/<id>.zip` | Apple Fonts metadata, `@font-face` CSS, SVG previews, font files, and family ZIPs |
| `/healthz`, `/readyz`, `/metrics` | Liveness, readiness, and bounded-label Prometheus metrics (loopback-only by default) |

## Agent Readiness (Level 5 / Agent-Native)

`apple-docs web serve` implements the full Agent Readiness discovery stack (verified Level 5 on `https://apple-docs.everest.mt`):

- **Markdown content negotiation**: requests sending `Accept: text/markdown` receive clean Markdown with YAML front-matter, `Vary: Accept`, `x-markdown-tokens`, and `Content-Signal` headers.
- **Discovery manifests**:
  - `/.well-known/mcp/server-card.json` — MCP server card
  - `/.well-known/ai-catalog.json` — AI Resource Discovery (ARD v1.0)
  - `/.well-known/agent-card.json` — Agent-to-Agent (A2A) card
  - `/.well-known/agent-skills/index.json` — SHA-256-indexed `SKILL.md` artifacts
  - `/.well-known/search` — Search for Agents endpoint
  - `/.well-known/api-catalog`, `/.well-known/security.txt`, `/opensearch.xml`, `/robots.txt`
- **WebMCP**: registers 4 read-only browser tools via `navigator.modelContext` in `core.js`.

## Frontend & Security Hardening

- Content-hashed `/assets/*?v=<hash>` with `Cache-Control: public, max-age=31536000, immutable`.
- Strict `Content-Security-Policy: default-src 'self'` on pages (zero inline scripts/styles) and `default-src 'none'; sandbox` on standalone symbol SVGs.
- Respects `color-scheme: light dark`, `prefers-reduced-motion`, and `forced-colors`; keyboard shortcuts (`⌘K` / `/`) and code-block copy buttons.
