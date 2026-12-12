# Command-Line Reference

All subcommands accept `--help` for exact flags and defaults. By default `apple-docs` reads and writes under `APPLE_DOCS_HOME` (default `~/.apple-docs` / platform data directory), overridable per command via `--db` and `--resources`.

## Querying Documentation & Assets

| Command | Purpose | Key Options |
|---|---|---|
| `apple-docs search <query>` | Hybrid keyword + semantic search across frameworks, HIG, WWDC, Swift docs | `-f/--framework`, `-k/--kind`, `--language swift\|objc`, `--min-ios`, `--min-macos`, `--exclude-deprecated`, `-l/--limit`, `--json` |
| `apple-docs read <key-or-symbol>` | Read a page as Markdown, one section, or match excerpts | `--section <heading>`, `--match <substring>`, `--json` |
| `apple-docs list` | List indexed roots or browse a framework's topic tree | `--kind`, `--framework <slug>`, `--limit`, `--json` |
| `apple-docs taxonomy` | Distinct counts for `kind`, `role`, `role_heading`, `source_type`, `framework` | `-f/--field`, `--all`, `--json` |
| `apple-docs links <key>` | Incoming and outgoing documentation graph edges | `-d/--direction outgoing\|incoming\|both`, `-l/--limit`, `--json` |
| `apple-docs symbols [query]` | Search indexed SF Symbols by name, keyword, category, or alias | `-s/--scope public\|private`, `-l/--limit`, `--json` |
| `apple-docs fonts` | List indexed Apple font families and file IDs | `--json` |
| `apple-docs status` | Show `apple-docs` version and host authoring capabilities | — |

## Synchronization & Maintenance

| Command | Purpose | Key Options |
|---|---|---|
| `apple-docs sync` | Crawl and index up to 12 upstream sources (DocC, HIG, WWDC, Swift Evolution, Swift Book, Guidelines, Sample Code, Swift.org, Apple Archive, Packages, External DocC, Swift DocC) | `-s/--source`, `--root`, `--seed`, `--full`, `--no-discover`, `--no-enrich`, `--no-embeddings`, `--concurrency`, `--rate`, `--list-sources`, `--db` |
| `apple-docs consolidate` | Repair failed crawl entries, drop false positives, sweep orphan edges, retry failures | `--dry-run`, `--concurrency`, `--db` |
| `apple-docs import-v31 <legacy.db>` | Migrate a legacy Bun v31 SQLite database into a Swift v1 corpus | `-o/--output`, `--skip-raw`, `--skip-fts` |

## Setup, Snapshots & Optimization

| Command | Purpose | Platform |
|---|---|---|
| `apple-docs setup doctor` | Report cross-platform and macOS CoreGlyphs/Xcode asset availability | macOS + Linux |
| `apple-docs setup optimize-sections` | Train a shared Zstandard dictionary and recompress `document_sections` (`--vacuum` to reclaim pages) | macOS + Linux |
| `apple-docs setup sync-symbols` | Index public & private SF Symbols metadata from `CoreGlyphs.bundle` / `CoreGlyphsPrivate.bundle` | macOS |
| `apple-docs setup stamp-codepoints` | Stamp monolithic PUA Unicode codepoints from `SF Symbols.app` onto `sf_symbols` | macOS |
| `apple-docs setup prerender-symbols` | Pre-render the 9×3 weight×scale SF Symbols matrix to theme-neutral SVGs | macOS |
| `apple-docs setup sync-fonts` | Download, extract (`hdiutil` + `pkgutil`), and index the 8 official Apple typography DMGs (`--no-download` indexes existing files) | macOS (download/extract), macOS + Linux (`--no-download`) |
| `apple-docs snapshot create <out>` | `VACUUM INTO` + pack `apple-docs-v1.db`, `manifest.json`, and `resources/` + `.sha256` (`--compression zstd\|gzip`) | macOS + Linux |
| `apple-docs snapshot verify <archive>` | Verify a snapshot archive against its `.sha256` sidecar | macOS + Linux |
| `apple-docs snapshot install <archive>` | Verify SHA-256, validate tar safety, and atomically install into `APPLE_DOCS_HOME` | macOS + Linux |

## Servers & Static Site

| Command | Purpose |
|---|---|
| `apple-docs mcp [stdio]` | Run the MCP JSON-RPC 2.0 server over stdio |
| `apple-docs mcp serve` | Run the MCP Streamable HTTP server (`POST /mcp`) via `g-cqd/AemiHTTP` |
| `apple-docs mcp install` | Print or write client config (`--client claude\|cursor\|codex\|http`) |
| `apple-docs web serve` | Run the local SSR website, JSON API, and Level 5 Agent Readiness server |
| `apple-docs web build <dir>` | Export a self-contained static HTML documentation site (atomic swap, optional `--precompress`) |

## Remote CLI & Local Extensions

`apple-docs` works without downloading the full multi-GB archive locally by pointing at a public or self-hosted `apple-docs` instance (via `--remote`, `APPLE_DOCS_REMOTE`, or `apple-docs config set remote <url>`). If a local whole database is also present and the remote instance is unreachable, `apple-docs` automatically falls back to the local database.

| Command | Purpose | Key flags |
| --- | --- | --- |
| `apple-docs config [show\|get\|set\|unset]` | Inspect or update `~/.apple-docs/config.json` (`remote`, `offline`, `remote-timeout`, `local-boost`) | `--json` |
| `apple-docs ext sync [path]` | Incrementally index a Swift project (Swift symbols + doc comments via `AnalyzerKit`, Markdown/DocC articles, optional `.doccarchive` & SwiftPM deps) into `.apple-docs/project.db` (auto-gitignored) or `-o <file.db>` | `--id`, `-o/--output`, `--docc-archive`, `--include-deps`, `--include-internal`, `--json` |
| `apple-docs ext init [path]` | Create `.apple-docs.json` + `.apple-docs/.gitignore` and run initial sync | `--id`, `--include-deps`, `--include-internal`, `--json` |
| `apple-docs ext install <source>` | Install a global extension into `~/.apple-docs/extensions/` from a Swift project directory, `.doccarchive`, or prebuilt `.db` | `--name`, `--include-deps`, `--include-internal`, `--json` |
| `apple-docs ext list` | List global and auto-discovered project extensions | `--project`, `--json` |
| `apple-docs ext enable\|disable\|remove <id>` | Toggle or remove a globally installed extension | — |

### Shared Federation Flags (Query & MCP Subcommands)

`search`, `read`, `list`, `taxonomy`, `symbols`, `fonts`, `status`, and `mcp stdio` accept:

- `--remote <url>` — remote `apple-docs` instance URL (Streamable HTTP `POST /mcp` with `/api/*` fallback).
- `--offline` — disable remote calls and use local whole DB + local extensions only.
- `--project <dir>` — Swift project directory for auto-discovered `.apple-docs/project.db`.
- `--ext <path>` — additional extension SQLite database path (repeatable).
- `--scope all|official|local|ext:<id>` — restrict search/read/list scope.
- `--local-boost <multiplier>` — relative Reciprocal Rank Fusion weight for local extension hits (default `1.15`).
- `--no-auto-sync` — skip automatic incremental refresh of stale project extensions.
