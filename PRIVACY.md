# Privacy Policy

`apple-docs` is a local, offline-first Apple developer documentation CLI, MCP server, and website generator.

## Data Collection & Telemetry

- **Zero telemetry:** `apple-docs` sends no analytics, crash reports, usage counters, or tracking beacons.
- **Zero personal data collection:** no account, email, API key, or machine identifier is collected or transmitted by the tool.
- **Local-only serving by default:** `apple-docs mcp stdio`, `apple-docs mcp serve`, and `apple-docs web serve` bind to `127.0.0.1` and serve strictly from the local SQLite corpus and `resources/` directory without making outbound network requests.

## When Network Access Occurs

Outbound HTTPS requests occur only when you explicitly invoke commands that fetch upstream documentation or assets:

- `apple-docs sync` — fetches public documentation from Apple (`developer.apple.com`, `docs.swift.org`, `swift.org`), Swift Evolution / Swift Book / Swift packages (`github.com` / `api.github.com`), and configured external DocC archives. Optional `GITHUB_TOKEN` / `GH_TOKEN` is sent only to GitHub hosts to lift API rate limits and is redacted from logs and scrubbed from child processes.
- `apple-docs setup sync-fonts` — downloads Apple's public typography DMGs from `devimages-cdn.apple.com`.
- `apple-docs snapshot install` — operates on local verified archives; release downloads happen only when you fetch a release archive explicitly.

## Hosted Deployment (`apple-docs.everest.mt`)

The public demo/mirror at `https://apple-docs.everest.mt` and `https://apple-docs-mcp.everest.mt` serves the read-only documentation corpus with no cookies, no user accounts, no third-party scripts, and no analytics.
