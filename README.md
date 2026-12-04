# apple-docs

Offline Apple developer documentation CLI, MCP server, and website — written in cross-platform **Swift 6.4** for **macOS 15.6+** and **Linux** (`arm64` / `x86_64`).

Live deployment: **[apple-docs.everest.mt](https://apple-docs.everest.mt)** · Public MCP endpoint: **`https://apple-docs-mcp.everest.mt/mcp`** (Level 5 Agent-Native).

```sh
# Search across frameworks, HIG, WWDC, Swift Evolution, and Swift Book
apple-docs search "NavigationStack" --framework swiftui --exclude-deprecated

# Read a page, one section, or match excerpts as Markdown
apple-docs read swiftui/navigationstack --section Overview

# Start the MCP server (stdio or Streamable HTTP) or local website
apple-docs mcp
apple-docs mcp serve --port 3133
apple-docs web serve --port 3134
```

## Capabilities

| Surface | Highlights |
|---|---|
| **Hybrid Search** | FTS5 BM25F lexical + asymmetric 4×1-bit BBQ/RaBitQ binary-quantized shortlist + compact `M2VQ8` Model2Vec embeddings + SIMD kernels (`NEON`, `AVX2+FMA`, `SSE4.2`, Myers 64-bit Levenshtein). Warm hybrid search p50 ~13 ms over ~393k docs / ~983k chunks. |
| **12 Upstream Sources** | Apple DocC frameworks, Human Interface Guidelines, WWDC sessions & transcripts, Swift Evolution proposals, The Swift Programming Language, App Store Review Guidelines, Sample Code, Swift.org, Apple Archive, Swift packages, Swift DocC, and external DocC archives. |
| **SF Symbols & Apple Fonts** | Native macOS CoreGlyphs sync (public + private), 9×3 weight×scale vector SVG pre-renderer, PUA codepoint stamper, and official Apple typography DMG sync (`SF Pro`, `SF Compact`, `SF Mono`, `New York`, `SF Arabic/Armenian/Georgian/Hebrew`). |
| **MCP Server (9 tools, 4 resources)** | Stdio and Streamable HTTP (`POST /mcp`) via [`g-cqd/AemiMCP`](https://github.com/g-cqd/AemiMCP) & [`g-cqd/AemiHTTP`](https://github.com/g-cqd/AemiHTTP) with default-deny `Origin` checks, bounded render permits, and strict public projection allowlists. |
| **Web & Agent Readiness (Level 5)** | SSR + atomic pre-compressed static site export, JSON API, `Accept: text/markdown` negotiation (`x-markdown-tokens`), `/llms.txt`, `/.well-known/{mcp/server-card.json,ai-catalog.json,agent-card.json,agent-skills/index.json,search}`, and WebMCP. |
| **Compact Zstd-Dict Storage** | SQLite v1 corpus with trained 112 KiB Zstandard section dictionary (`apple-docs setup optimize-sections --vacuum`), reducing `document_sections` storage by up to ~75%. |

## Install

Download a signed pre-built binary and weekly corpus snapshot from [Releases](https://github.com/g-cqd/apple-docs/releases), or build from source with Swift 6.4.2+ (`libsqlite3-dev` on Linux):

```sh
swift build -c release --product apple-docs
cp "$(swift build -c release --show-bin-path)/apple-docs" /usr/local/bin/

# Install a verified corpus snapshot
apple-docs snapshot install apple-docs-v1.tar.zst

# Or crawl fresh from upstream sources
apple-docs sync --full
```

To wire an AI coding client to the local stdio or remote HTTP MCP server:

```sh
apple-docs mcp install --client claude   # also: cursor, codex, http
```

## Architecture & Concurrency Model (`fcheck`)

`apple-docs` is structured into **15 targets** in a machine-enforced DAG (`Scripts/check-layers.py`, `Scripts/dependency-audit.sh`) with zero GCD (`BannedAPITests`) and strict Swift 6 concurrency + memory safety (`StrictMemorySafety`).

Modeled directly from `Sources/` with [`fcheck`](https://github.com/g-cqd/fcheck):
- **364 types / 1,283 methods** across 277 Swift files (`206` structs, `123` enums, `20` classes, `6` actors, `3` protocols).
- **6 actors** (`SQLiteReaderPool`, `AsyncPermitPool`, `BoundedLRUCache`, `SemanticStateActor`, `HostRateLimiter`, `RequestRateLimiter`) and `Mutex`-guarded caches verified with `fcheck check --strict` (**0 findings**; TLA+ specs generatable via `fcheck tla`).

See [**docs/architecture.md**](docs/architecture.md) for the full module DAG, `fcheck`-extracted class diagrams, actor suspension profiles, and TLC model-checking commands.

## Learn More

- [User & operator guide index](docs/README.md)
- [Command-line reference](docs/cli.md) · [MCP server](docs/mcp.md) · [Web & Agent Readiness](docs/web.md)
- [Architecture & `fcheck` concurrency model](docs/architecture.md) · [Deployment & operations](docs/deployment.md)
- [Quality gates](docs/quality.md) · [Verification, fuzzing & benchmarks](docs/verification.md)
- [Architecture Decision Records](docs/adr/)

The archived legacy Bun/JavaScript implementation lives on the read-only [`archive/bun`](https://github.com/g-cqd/apple-docs/tree/archive/bun) branch (`archive-bun-final` tag).

## Contributing, Privacy & Security

- [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [License](LICENSE) (MIT)
- **Privacy:** `apple-docs` collects zero telemetry and serves strictly offline by default; network calls happen only during explicit `sync` or `setup sync-fonts`. See [`PRIVACY.md`](PRIVACY.md).
- **Security & Threat Model:** See [`THREAT_MODEL.md`](THREAT_MODEL.md) (machine-checked against `Tests/`), [`docs/threat-model.md`](docs/threat-model.md), [`SECURITY.md`](SECURITY.md), and [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md). Commits and release tags are GPG-signed (`1BF1 901A 8C67 2E9B C12E 1B31 9FE7 C7E8 522E E497`), and release archives carry SHA-256 checksums, CycloneDX SBOMs, and GitHub SLSA attestations (`gh attestation verify`).
