# Contributing to `apple-docs`

## Requirements

- **Swift 6.4.2+** on macOS 15.6+ or Linux (`arm64` / `x86_64`)
- Linux build dependencies: `libsqlite3-dev` (plus `libharfbuzz-bin`, `librsvg2-bin`, `zstd` for full asset/snapshot workflows)

## Workflow

1. Branch from `main`.
2. Keep changes focused, preserve the 15-target layering DAG (`Scripts/check-layers.py`), and back every behavior change or bug fix with tests.
3. Run formatting, quality checks, layering guards, and tests before opening a pull request:

```sh
.ci/swift-ci local
python3 -B Scripts/check-layers.py && python3 -B Scripts/test-layers.py
Scripts/dependency-audit.sh
swift test
```

## Standards

- Swift 6 language mode, `StrictMemorySafety`, strict concurrency, warnings as errors.
- Zero GCD (`DispatchQueue`, `DispatchSemaphore`, `DispatchSource`); use Swift concurrency (`actor`, `TaskGroup`) and `Synchronization.Mutex`.
- At most one visible top-level type per Swift file, ≤ 250 lines per file (`SourceStructureTests`).
- Any new input surface, archive handler, parser, or HTTP/MCP route must update `THREAT_MODEL.md` and `docs/threat-model.md` with a hostile-input regression test.
- When `Package.resolved` or workflows change, refresh `THIRD_PARTY_LICENSES.md` (`swift-ci licenses --write`) and `.github/dependabot.yml` (`swift-ci dependabot --write`).
