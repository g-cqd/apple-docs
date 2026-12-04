# CI

`.github/workflows/ci.yml` calls the family's pinned [`swift-ci`](https://github.com/g-cqd/swift-ci) workflow,
configured by `action.json`. Run the same checks locally with `.ci/swift-ci local` (quality, layering guards,
declared-dependency audit, and this machine's debug tests).

## What runs when

- **Push / PR / merge queue:** quality (`swift-format`, SwiftLint, discipline rules, `deadwood`, `dolly`, `arcleak`,
  `arcleak obligations`, `fcheck`, `THIRD_PARTY_LICENSES.md`, `.github/dependabot.yml`, `THREAT_MODEL.md`),
  `Scripts/check-layers.py` + `Scripts/test-layers.py`, `Scripts/dependency-audit.sh`, Linux + macOS Debug and Release
  tests, Linux AddressSanitizer, Code Scanning (CodeQL + Semgrep), and benchmarks on pushes touching `Sources/**` or
  `Benchmarks/**`.
- **Nightly (`36 1 * * *`) & manual dispatch:** adds `litmus` mutation testing over `AppleDocsCore`, `AppleDocsOutput`,
  `AppleDocsStorage`, and `AppleDocsSearch`, plus the `Fuzz/` libFuzzer + ASan sweep on Linux.
- **`v*` tags:** builds signed/notarized macOS and portable Linux release archives, CycloneDX 1.5 SBOM, SHA-256
  checksums, and SLSA build provenance attestations via `swift-ci/publish.yml`.
- **Weekly (`0 6 * * 0` UTC):** `.github/workflows/snapshot-swift.yml` extracts CoreGlyphs SF Symbols + Apple Fonts on
  `xcode-27`, crawls all 12 documentation sources + embeds chunks on `ubuntu-24.04` (`swift:6.4.2-noble`), trains the
  shared Zstd section dictionary, and publishes the corpus snapshot + 4 release binaries.
