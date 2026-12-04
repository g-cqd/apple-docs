# Deployment & Operations

`apple-docs` runs identically on macOS (arm64 / x86_64) and Linux (arm64 / x86_64) as a single self-contained native binary with resources compiled in (`Scripts/embed-resources.py`).

## Service Templates (`ops/`)

| Platform | Files | Sandboxing & Hardening |
|---|---|---|
| macOS (`launchd`) | `ops/launchd/mt.everest.apple-docs.{web,mcp}.plist.tpl` + `ops/sandbox/apple-docs-serve.sb` | Loopback-only (`127.0.0.1:3134` web, `127.0.0.1:3133` MCP), kernel-enforced macOS Seatbelt profile (`deny default`, read-only `DATA_DIR`/`RESOURCES_DIR`, write-only `LOG_DIR`/`TMP_DIR`, loopback bind only) |
| Linux (`systemd`) | `ops/systemd/apple-docs-{web,mcp}.service` | `DynamicUser=yes`, `ProtectSystem=strict`, `ProtectHome=yes`, `ReadOnlyPaths=/var/lib/apple-docs`, `NoNewPrivileges=yes`, `RestrictNamespaces=yes`, `SystemCallFilter=@system-service`, `MemoryMax=1G` |

## Reverse Proxy (`ah stack`)

In production (`apple-docs.everest.mt` and `apple-docs-mcp.everest.mt`), `ah stack` (from [`g-cqd/AemiHTTP`](https://github.com/g-cqd/AemiHTTP)) fronts the Swift `web` (`:3134`) and `mcp` (`:3133`) services, serving pre-compressed static HTML directly while routing `/api/*`, `/mcp`, `/.well-known/*`, and `Accept: text/markdown` requests to the live Swift backends with zero-downtime `SIGHUP` reloads.

## Weekly Corpus Snapshot Pipeline

`.github/workflows/snapshot-swift.yml` runs every Sunday at `06:00 UTC` (and on manual `workflow_dispatch`):

1. **`Extract · Darwin Assets · macOS` (`xcode-27`)**: runs `setup sync-symbols`, `setup stamp-codepoints`, `setup prerender-symbols` (9×3 weight×scale SVG matrix), and `setup sync-fonts` (8 Apple typography DMGs, discarding raw `.dmg` installers after extraction).
2. **`Crawl & Pack · Corpus Snapshot · Linux` (`ubuntu-24.04`, `swift:6.4.2-noble`)**: restores Darwin assets, downloads and SHA-256-verifies `minishlab/potion-retrieval-32M`, runs `sync --full` (authenticated with `GITHUB_TOKEN`) + `consolidate` + `setup optimize-sections --vacuum` (trained Zstd section dictionary), packs `apple-docs-v1.tar.zst` + `.sha256`, verifies the archive, and exports the pre-compressed static site.
3. **Release Binaries (4 targets in parallel)**: `Linux-x86_64`, `Linux-arm64`, `macOS-arm64`, `macOS-x86_64` (`macos-26-intel`).
4. **Publish**: uploads the corpus snapshot, checksums, and all 4 binaries to a `snapshot-YYYYMMDD` GitHub Release.

Font paths indexed on CI runners are resolved dynamically against the active `--resources` directory at serve time (`AssetRenderService.resolveFontFilePath`), so snapshots relocate cleanly across macOS and Linux hosts with no post-install SQL rewrites.
