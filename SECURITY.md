# Security Policy

## Scope and Trust Model

`apple-docs` is a local, offline-first Swift 6.4 CLI, MCP server, and documentation website generator.

- **Offline serving by default:** `apple-docs mcp` and `apple-docs web serve` bind to `127.0.0.1` and serve strictly from the local corpus without making outbound network requests.
- **Input & archive containment:** document keys are canonicalized and length-capped (`DocumentKey`), archive installs require SHA-256 verification and pre-extract traversal/symlink/allowlist/size-bomb validation (`ArchiveSafetyValidator`), and external tools run via `ScrubbedSubprocess` (argv-only, secret env vars stripped).
- **HTTP & rendering hardening:** MCP HTTP enforces default-deny `Origin` allowlists, batch rejection, and a 1 MiB body cap; web HTML escapes all corpus interpolations under a strict `Content-Security-Policy` with sandboxed SVGs.
- **Machine-checked threat model:** See [`THREAT_MODEL.md`](THREAT_MODEL.md) (verified against `Tests/` in CI) and [`docs/threat-model.md`](docs/threat-model.md).

## Supported Versions

Security fixes land on `main` and the latest tagged release. Pin a specific release tag or commit SHA and verify checksums and SLSA attestations in CI:

```sh
shasum -a 256 -c apple-docs-*.sha256
gh attestation verify apple-docs-*.tar.gz --repo g-cqd/apple-docs
```

Commits and release tags are GPG-signed with key `1BF1 901A 8C67 2E9B C12E 1B31 9FE7 C7E8 522E E497`.

## Reporting a Vulnerability

Report security concerns privately through [GitHub Security Advisories](https://github.com/g-cqd/apple-docs/security/advisories/new). Do not disclose vulnerabilities or credentials in public issues.
