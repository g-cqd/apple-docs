# MCP Server

`apple-docs` implements the Model Context Protocol (JSON-RPC 2.0) on top of [`g-cqd/AemiMCP`](https://github.com/g-cqd/AemiMCP) over both **stdio** and **Streamable HTTP (`POST /mcp`)**.

## Transports

```sh
# Local stdio (default)
apple-docs mcp
apple-docs mcp stdio --db ~/.apple-docs/apple-docs-v1.db

# Streamable HTTP (loopback by default; default-deny Origin check)
apple-docs mcp serve --host 127.0.0.1 --port 3133 --db ~/.apple-docs/apple-docs-v1.db

# Print a ready-to-paste client configuration snippet
apple-docs mcp install --client claude
apple-docs mcp install --client cursor
apple-docs mcp install --client codex
apple-docs mcp install --client http
```

### Hosted Public Endpoint

A read-only hosted Streamable HTTP endpoint runs at **`https://apple-docs-mcp.everest.mt/mcp`** (and on the main origin at **`https://apple-docs.everest.mt/mcp`**), advertised via `/.well-known/mcp/server-card.json`.

## Tools (9 Read-Only)

| Tool | Description |
|---|---|
| `search_docs` | Hybrid lexical (FTS5 BM25F) + semantic (4×1-bit BBQ/RaBitQ + `M2VQ8`) search with `framework`, `source`, `kind`, `language`, `platform`, `minVersion`, `deprecated`, `year`, `track`, and `read=true` inline top-hit support |
| `read_doc` | Read a documentation page as Markdown by `path` or `symbol`, with `section`, `match` excerpt windows, or `maxChars`/`page` pagination |
| `list_frameworks` | List indexed documentation roots (frameworks, HIG, guidelines, WWDC, Swift Evolution, tooling) with page counts |
| `browse` | Walk a root's topic tree or drill into a page's children (`year` filters WWDC sessions) |
| `list_taxonomy` | Distinct taxonomy value distributions (`kind`, `role`, `roleHeading`, `docKind`, `sourceType`) |
| `search_sf_symbols` | Search public or private SF Symbols by name, category, alias, or keyword |
| `list_apple_fonts` | List indexed Apple font families and file IDs |
| `render_sf_symbol` | Render an SF Symbol as inline SVG or PNG (returned as an `apple-docs://sf-symbol/...` resource URI) with weight/scale/size/color/background |
| `render_font_text` | Render a text preview as SVG using any indexed Apple font (CoreText on macOS, `hb-view` on Linux) |

## Resource Templates (4)

- `apple-docs://doc/{path}` — Markdown documentation page
- `apple-docs://framework/{slug}` — framework overview and topic index
- `apple-docs://sf-symbol/{scope}/{name}.{format}` — rendered SF Symbol SVG or PNG
- `apple-docs://font/{id}` — raw Apple font file bytes

## Security & Resource Bounds

- **Public projection allowlist (`AppleDocsOutput`)**: no internal filesystem paths or private database metadata are exposed in tool responses.
- **Bounded concurrency**: heavy rendering (`render_sf_symbol`, `render_font_text`) is gated by `AsyncPermitPool`; hot Markdown/tool responses use `BoundedLRUCache` / `MCPToolCache` invalidated automatically via `CorpusStamp`.
- **HTTP hardening**: `POST /mcp` only, JSON-RPC batch requests rejected, 1 MiB body limit, strict `Host` validation, and default-deny `Origin` checking (loopback + explicit `--allow-origin`).

## Federated MCP Mirroring (Remote + Local Extensions)

`apple-docs mcp stdio` can run as a local federated MCP server that mirrors a remote `apple-docs` instance (all 9 tools + `resources/read`), falls back automatically to a local whole database if present when offline, and merges global + project-local extensions in parallel:

```sh
# Mirror https://apple-docs.everest.mt while merging the current Swift project's extension
apple-docs mcp stdio --remote https://apple-docs.everest.mt --project .

# Print a client config snippet pre-wired with remote + project federation
apple-docs mcp install --client claude --remote https://apple-docs.everest.mt --project .
```
