# Working in `apple-docs`

Cross-platform Swift 6.4 CLI, MCP server, and static/SSR documentation website for Apple developer documentation (`g-cqd/apple-docs`).

## Engineering Principles

- **Verify claims with executable checks.** Write a failing test before fixing a bug; check layering, declared dependencies, and strict analyzer gates before pushing.
- **Strictness.** Swift 6.4.2 language mode, `StrictMemorySafety`, `ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`, warnings as errors, zero force-unwraps (`!`, `try!`, `as!`), zero GCD (`BannedAPITests`).
- **Structure & layering.** One visible top-level type per file named after it, ≤ 250 lines per Swift file (`SourceStructureTests`), strict 15-target DAG (`Scripts/check-layers.py`), Darwin-only authoring isolated strictly to `AppleDocsSetupDarwin`.
- **Safety boundaries.** Canonicalize all keys via `DocumentKey`, project public outputs solely through `AppleDocsOutput`, verify SHA-256 and `ArchiveSafetyValidator` before unpacking or serving assets, keep `THREAT_MODEL.md` synchronized with hostile-input tests.
- **Factual documentation.** Keep `README.md`, `docs/`, `THREAT_MODEL.md`, `THIRD_PARTY_LICENSES.md`, and `.github/dependabot.yml` aligned with the current codebase.

## Commands

```sh
.ci/swift-ci local                                              # quality + layering + debug tests
python3 -B Scripts/check-layers.py && python3 -B Scripts/test-layers.py
Scripts/dependency-audit.sh
swift test
swift build -c release --product apple-docs
fcheck check --strict --no-cache --relative-to . Sources        # concurrency & lock-gap audit
swift-ci licenses --write && swift-ci dependabot --write        # refresh generated disclosures
```
