# Changelog

All notable changes to `apple-docs` are documented here.

The archived Bun/JavaScript implementation remains preserved on the read-only `archive/bun` branch and `archive-bun-final` tag.

## [Unreleased]

### Added
- Native cross-platform Swift 6.4 implementation (`AppleDocsCore`, `AppleDocsKernels`, `AppleDocsStorage`, `AppleDocsSearch`, `AppleDocsContent`, `AppleDocsOutput`, `AppleDocsSources`, `AppleDocsPipeline`, `AppleDocsSetup`, `AppleDocsSetupDarwin`, `AppleDocsCommands`, `AppleDocsMCP`, `AppleDocsWeb`, `apple-docs` CLI) targeting macOS 15.6+ and Linux (arm64 / x86_64).
- Hybrid search engine combining FTS5 BM25F lexical search, asymmetric 4×1-bit BBQ/RaBitQ binary-quantized shortlist, compact `M2VQ8` Model2Vec embeddings, Contextual Retrieval headers, and SIMD kernels (`CAppleDocsKernels`: NEON / AVX2+FMA / SSE4.2 / Myers 64-bit Levenshtein).
- Trained Zstandard dictionary compression for `document_sections` (`apple-docs setup optimize-sections --vacuum`), reducing snapshot database size by up to ~75% on imported corpora.
- Native Darwin SF Symbols CoreGlyphs synchronizer, 9×3 weight×scale vector SVG pre-renderer (using `Abysm` + `#Obfuscated` selectors), Unicode PUA codepoint stamper, and Apple Fonts DMG synchronizer.
- Level 5 (Agent-Native) web and MCP discovery surface: `Accept: text/markdown` content negotiation with `x-markdown-tokens`, `/docs/<key>/index.md`, `/llms.txt`, `/.well-known/{search,ai-catalog.json,agent-card.json,agent-skills/index.json,mcp/server-card.json,api-catalog,security.txt}`, WebMCP tool registration, and Modern Web Guidance CWV/a11y/security hardening.
- Relocatable font path resolution in `AssetRenderService` so snapshots indexed on CI runners serve fonts and render SVGs on any host without post-install SQL rewrites.
- Full documentation suite (`docs/README.md`, `docs/architecture.md` with `fcheck`-generated class diagrams and TLA+ concurrency models, `docs/cli.md`, `docs/mcp.md`, `docs/web.md`, `docs/deployment.md`), root `THREAT_MODEL.md`, `PRIVACY.md`, `THIRD_PARTY_LICENSES.md`, and `.github/dependabot.yml`.
- Updated `swift-ci` pin (`e8ccbc3`) with `publish.yml` + `code-scanning.yml`, and weekly hybrid macOS+Linux snapshot workflow with `GITHUB_TOKEN` auth and SHA-256-pinned `minishlab/potion-retrieval-32M` staging.
