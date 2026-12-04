# Using `apple-docs`

`apple-docs` is a cross-platform Swift 6.4 CLI, MCP server, and local web/static-site generator for Apple developer documentation, Human Interface Guidelines, WWDC sessions, Swift Evolution, SF Symbols, and Apple Fonts.

## Guides

- [Command-line reference](cli.md): `search`, `read`, `list`, `taxonomy`, `links`, `symbols`, `fonts`, `sync`, `consolidate`, `setup`, `snapshot`, `import-v31`, `mcp`, `web`.
- [MCP server](mcp.md): stdio and Streamable HTTP (`POST /mcp`), 9 tools, 4 resource templates, client installation (`claude`, `cursor`, `codex`, `http`).
- [Web server, static site & Agent Readiness](web.md): SSR + static HTML export, JSON API, Markdown negotiation (`Accept: text/markdown`), `/.well-known/*` agent discovery, and WebMCP.
- [Architecture & formal concurrency model (`fcheck`)](architecture.md): enforced 15-target DAG, `fcheck`-extracted module inventory (364 types, 1,283 methods), Mermaid class diagrams, actor/mutex concurrency architecture, and TLA+ model checking.
- [Deployment & operations](deployment.md): macOS `launchd` + Seatbelt sandboxing, Linux `systemd`, `ah stack` reverse proxying, and weekly corpus snapshot workflows.

## Engineering & Security

- [Quality gates & engineering standards](quality.md)
- [Verification, fuzzing & benchmarks](verification.md)
- [Threat model (inputs & test matrix)](../THREAT_MODEL.md) and [detailed CWE threat register](threat-model.md)
- [Architecture Decision Records](adr/): [ADR-0001 (Swift 6 architecture & layering)](adr/0001-swift-architecture-and-layering.md), [ADR-0002 (Upstream promotions)](adr/0002-upstream-package-promotions.md)
- [CI overview](../.ci/README.md), [Privacy](../PRIVACY.md), [Security](../SECURITY.md), [Third-party licenses](../THIRD_PARTY_LICENSES.md)
