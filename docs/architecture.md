# Architecture & Concurrency Model

This guide documents the internal structure of `apple-docs` and the concurrency models extracted directly from `Sources/` using [`fcheck`](https://github.com/g-cqd/fcheck) (`fcheck 0.7.0`). Every architectural boundary below is machine-enforced in CI (`Scripts/check-layers.py`, `Scripts/dependency-audit.sh`, `SourceStructureTests`, `BannedAPITests`, and `fcheck check --strict`).

## 1. Module Layering DAG

`Scripts/check-layers.py` enforces a strict acyclic graph across all library targets so that serving surfaces (`AppleDocsMCP`, `AppleDocsWeb`, `apple-docs` CLI) stay decoupled from each other and macOS-only authoring APIs (`AppleDocsSetupDarwin`) never leak into cross-platform runtime targets.

```mermaid
graph TD
    CLI[apple-docs CLI] --> MCP[AppleDocsMCP]
    CLI --> Web[AppleDocsWeb]
    CLI --> Commands[AppleDocsCommands]
    CLI --> Setup[AppleDocsSetup]
    CLI --> SetupDarwin[AppleDocsSetupDarwin]
    CLI --> Pipeline[AppleDocsPipeline]
    CLI --> Storage[AppleDocsStorage]

    MCP --> Commands
    MCP --> Output[AppleDocsOutput]
    MCP --> Search[AppleDocsSearch]
    MCP --> Storage
    MCP --> Core[AppleDocsCore]

    Web --> Commands
    Web --> Content[AppleDocsContent]
    Web --> Output
    Web --> Search
    Web --> Storage
    Web --> Core

    Commands --> SetupDarwin
    Commands --> Setup
    Commands --> Pipeline
    Commands --> Search
    Commands --> Output
    Commands --> Content
    Commands --> Storage
    Commands --> Core

    SetupDarwin --> Setup
    SetupDarwin --> Storage
    SetupDarwin --> Core

    Setup --> Pipeline
    Setup --> Search
    Setup --> Storage
    Setup --> Core

    Pipeline --> Sources[AppleDocsSources]
    Pipeline --> Search
    Pipeline --> Content
    Pipeline --> Storage
    Pipeline --> Core

    Sources --> Content
    Sources --> Core

    Search --> Kernels[AppleDocsKernels]
    Search --> Storage
    Search --> Core
    Kernels --> CKernels[CAppleDocsKernels]

    Storage --> CSQLite[CSQLite]
    Storage --> Core
    Content --> Core
    Output --> Core
```

## 2. Structural Inventory (`fcheck facts`)

Running `fcheck facts Sources` parses the entire Swift codebase with `swift-syntax` (277 Swift files) and extracts **364 types** and **1,283 methods**—heavily value-oriented (`206` structs and `123` stateless namespace/domain enums), with mutable shared state concentrated in **`6` actors** and **`20` reference types** (`class`):

| Target | Types | Structs | Enums | Classes | Actors | Protocols | Methods | Primary Role |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `AppleDocsCore` | 13 | 7 | 5 | 0 | 0 | 0 | 21 | Canonical `DocumentKey`, domain records, shared errors |
| `AppleDocsKernels` | 3 | 1 | 2 | 0 | 0 | 0 | 10 | Swift wrappers over `CAppleDocsKernels` (NEON / AVX2+FMA / SSE4.2 / Myers) |
| `AppleDocsStorage` | 20 | 4 | 8 | 4 | 1 | 1 | 116 | SQLite v1 schema, `CorpusStore`, `SQLiteReaderPool`, Zstd dict codec, legacy v31 importer |
| `AppleDocsContent` | 21 | 7 | 12 | 0 | 0 | 0 | 113 | DocC JSON, HTML (`AemiHTML`), Markdown (`AemiMarkdown`), and Bun-parity renderers |
| `AppleDocsOutput` | 19 | 15 | 4 | 0 | 0 | 0 | 46 | Strict public projection DTO allowlist (zero internal path/metadata leaks) |
| `AppleDocsSearch` | 42 | 19 | 21 | 2 | 0 | 0 | 130 | FTS5 BM25F, `ChunkVectorStore` (4×1-bit BBQ/RaBitQ), `Model2VecEmbedder` (`M2VQ8`), `SymbolMemoryIndex` |
| `AppleDocsSources` | 44 | 23 | 10 | 7 | 2 | 2 | 165 | 12 upstream adapters (`SourceAdapter`), `UpstreamHTTPClient`, `HostRateLimiter` |
| `AppleDocsPipeline` | 28 | 21 | 7 | 0 | 0 | 0 | 73 | `CorpusSync`, `SyncOrchestrator`, `CorpusConsolidator`, `ChunkEmbeddingIndexer` |
| `AppleDocsSetup` | 17 | 7 | 10 | 0 | 0 | 0 | 38 | `SnapshotBuilder`, `SnapshotInstaller`, `ArchiveSafetyValidator`, `ScrubbedSubprocess` |
| `AppleDocsSetupDarwin` | 34 | 21 | 13 | 0 | 0 | 0 | 92 | CoreGlyphs sync, 9×3 SVG pre-renderer (`Abysm`), PUA codepoint stamper, Apple Fonts DMG sync |
| `AppleDocsCommands` | 26 | 11 | 11 | 2 | 1 | 0 | 84 | `CorpusReaderHandle`, `AssetRenderService` (relocatable fonts/symbols), `HTTPMetricsRegistry` |
| `AppleDocsMCP` | 20 | 11 | 3 | 4 | 2 | 0 | 95 | `MCPServerDispatcher`, stdio & Streamable HTTP transports, `MCPToolCache`, `AsyncPermitPool` |
| `AppleDocsWeb` | 43 | 26 | 16 | 1 | 0 | 0 | 251 | `WebHTTPResponder`, `StaticSiteBuilder`, `WebDataCache`, Agent Readiness (`/.well-known/*`, Markdown) |
| `apple-docs` | 32 | 32 | 0 | 0 | 0 | 0 | 33 | ArgumentParser subcommand surface |
| `AppleDocsKernelsProbe` | 2 | 1 | 1 | 0 | 0 | 0 | 16 | SIMD correctness & latency microbenchmark harness |
| **Total** | **364** | **206** | **123** | **20** | **6** | **3** | **1,283** | |

## 3. Core Subsystem Class Models (`fcheck classes`)

### Storage & Serving Read Path (`AppleDocsStorage` → `AppleDocsCommands` → `AppleDocsMCP` / `AppleDocsWeb`)

All read-only serving traffic (CLI queries, MCP stdio/HTTP, SSR Web, JSON API) flows through a single `CorpusReaderHandle` backed by a bounded `SQLiteReaderPool` and a lazily warmed `SemanticStateActor`:

```mermaid
classDiagram
    class SQLiteReaderPool {
        <<actor>>
        -path: String
        -maxReaders: Int
        -idle: [ConnectionSlot]
        -createdCount: Int
        -waiters: [CheckedContinuation]
        -isClosed: Bool
        +withConnection(_:) async throws
        +close()
    }
    class CorpusStore {
        -connection: SQLiteConnection
        -ownsConnection: Bool
        +upsertDocument(_:) throws
        +replaceSections(documentID:sections:) throws
        +recompressSectionsWithTrainedDictionary(...) throws
        +registerPersistedSectionDictionary(from:)
    }
    class CorpusReaderHandle {
        +databasePath: String
        +resourcesDirectory: String
        +pool: SQLiteReaderPool
        -semanticLoader: SemanticStateActor
        +withConnection(_:) async throws
        +withStore(_:) async throws
        +semanticResources() async
        +prewarmSemantic()
        +close() async
    }
    class SemanticStateActor {
        <<actor>>
        -databasePath: String
        -resourcesDirectory: String
        -warmupTask: Task?
        -closed: Bool
        +startWarmup()
        +loadIfAvailable() async
        +shutdown()
    }
    class ChunkVectorStore {
        -mode: Mode
        -dimensions: Int
        -packed: [UInt8]
        -popcounts: [UInt16]
        -documentIDs: [Int64]
        -chunkIDs: [Int64]
        +load(from:) throws
    }
    class MCPServerDispatcher {
        -reader: CorpusReaderHandle
        -markdownCache: BoundedLRUCache
        -renderPermits: AsyncPermitPool
        -toolCache: MCPToolCache
        +invokeSearchDocs(_:) async throws
        +invokeReadDoc(_:) async throws
        +invokeRenderSFSymbol(_:) async throws
        +invokeRenderFontText(_:) async throws
    }
    class WebHTTPResponder {
        <<struct>>
        -reader: CorpusReaderHandle
        -site: WebSiteConfig
        -dataCache: WebDataCache
        +handleAPI(...) async throws
        +handleDiscovery(...) async
    }
    class WebDataCache {
        -mutex: Mutex~State~
        -maxTrees: Int
        +searchArtifacts(using:) async throws
        +frameworkTreeEntry(slug:using:) async throws
    }

    CorpusReaderHandle --> SQLiteReaderPool : borrows read connections
    CorpusReaderHandle --> SemanticStateActor : lazy semantic warmup
    SemanticStateActor --> ChunkVectorStore : loads packed BBQ vectors
    SQLiteReaderPool --> CorpusStore : wraps borrowed SQLiteConnection
    MCPServerDispatcher --> CorpusReaderHandle
    WebHTTPResponder --> CorpusReaderHandle
    WebHTTPResponder --> WebDataCache
```

### Crawl, Source Adapters & Rate Limiting (`AppleDocsSources` → `AppleDocsPipeline`)

```mermaid
classDiagram
    class SourceAdapter {
        <<protocol>>
        +discover(client:) async throws
        +fetch(key:previousETag:client:) async throws
        +dataURL(for:)
    }
    class UpstreamHTTPTransport {
        <<protocol>>
        +fetch(_:) async throws
    }
    class UpstreamHTTPClient {
        -transport: UpstreamHTTPTransport
        -policy: Policy
        +get(url:) async throws
        +conditionalGet(url:etag:) async throws
    }
    class HostRateLimiter {
        <<actor>>
        -primaryHosts: Set~String~
        -primaryBucket: RequestRateLimiter
        -secondaryRate: Double
        -maxBuckets: Int
        -buckets: [String: RequestRateLimiter]
        +acquire(for:) async
    }
    class RequestRateLimiter {
        <<actor>>
        -interval: Duration
        -tolerance: Duration
        -theoreticalArrival: Instant?
        +acquire() async
    }
    class SyncOrchestrator {
        <<enumeration>>
        +sync(adapter:seeds:client:into:options:) async throws
        +runWorkerPool(...) async throws
        +commitBatch(...) throws
    }

    UpstreamHTTPClient --> UpstreamHTTPTransport
    UpstreamHTTPClient --> HostRateLimiter : per-host GCRA pacing
    HostRateLimiter --> RequestRateLimiter
    SyncOrchestrator --> SourceAdapter
    SyncOrchestrator --> UpstreamHTTPClient
```

## 4. Concurrency & Reentrancy Verification (`fcheck check` & TLA+)

`apple-docs` bans GCD (`DispatchQueue`, `DispatchSemaphore`, `DispatchSource`) across all Swift targets (`BannedAPITests`). All concurrency relies on Swift 6 structured concurrency (`async`/`await`, `TaskGroup`), `6` actors, and `Synchronization.Mutex`.

### Actor Reentrancy & Suspension Profile

Using `fcheck check --strict Sources` and `fcheck tla`, every actor's suspension segments (`PCs`) and mutable state variables are audited:

| Actor | Module | Mutable State | Suspension Segments (`PCs`) | Reentrancy Risk & Invariant |
|---|---|---|---|---|
| `SQLiteReaderPool` | `AppleDocsStorage` | `idle`, `createdCount`, `waiters`, `isClosed` | `idle`, `withConnection_1`, `withConnection_2`, `acquire_1` | Connection checkout/checkin happens synchronously inside `acquire()`/`release()` before/after suspension; `close()` drains all waiting continuations cleanly. **0 `fcheck` findings.** |
| `AsyncPermitPool` | `AppleDocsMCP` | `available`, `waiters` | `idle`, `withPermit_1`, `withPermit_2`, `acquire_1` | Permit decrement or waiter enqueue occurs atomically before suspending; `defer { await release() }` guarantees permit return on throw/cancellation. **0 `fcheck` findings.** |
| `BoundedLRUCache` | `AppleDocsMCP` | `entries`, `order` | `idle` only (0 `await`s) | Strictly synchronous actor methods—zero reentrancy interleavings possible. |
| `SemanticStateActor` | `AppleDocsCommands` | `warmupTask`, `closed` | `idle`, `loadIfAvailable_1` | `startWarmup()` creates `warmupTask` once synchronously before `loadIfAvailable()` awaits its value; `shutdown()` sets `closed = true` and cancels `warmupTask`. **0 `fcheck` findings.** |
| `HostRateLimiter` | `AppleDocsSources` | `order`, `buckets` | `idle`, `acquire_1` | Bounded LRU of per-host `RequestRateLimiter` instances is updated synchronously before awaiting `bucket.acquire()`. **0 `fcheck` findings.** |
| `RequestRateLimiter` | `AppleDocsSources` | `theoreticalArrival` | `idle`, `acquire_1` | GCRA (`Generic Cell Rate Algorithm`) reserves the next `theoreticalArrival` timestamp synchronously *before* sleeping for the computed delay, so concurrent callers never collapse onto the same slot. **0 `fcheck` findings.** |

### Mutex-Protected Reference Types (`lock-gap` Audit)

`fcheck check --strict` also verifies every `Mutex` acquisition across reference types to prevent check-then-act races across lock releases:

- **`WebDataCache`** (`AppleDocsWeb`): caches corpus search artifacts and up to 64 framework trees under `Mutex<State>`. Re-checks `state.searchArtifacts` / `state.frameworkTrees[slug]` inside the write lock so concurrent misses commit idempotently without duplicate LRU entries.
- **`AppleArchiveAdapter`, `GuidelinesAdapter`, `WWDCAdapter`** (`AppleDocsSources`): memoize immutable upstream catalogs/year indexes under `Mutex` with double-checked writes inside the lock so concurrent crawl workers never lose an existing snapshot (`0` unaccepted `lock-gap` warnings).
- **`CorpusStamp`, `MCPToolCache`, `HTTPMetricsRegistry`, `ProtocolServerSlot`**: single-lock critical sections with no lock-gap writes.

### Regenerating Models & Running TLC Locally

Because `fcheck` is part of the `swift-ci` quality suite, you can regenerate the class diagrams, JSON facts, or TLA+ specifications at any time:

```sh
# Run strict concurrency & lock-gap analysis (same check as CI)
fcheck check --strict --no-cache --relative-to . Sources

# Emit Mermaid class diagram for a specific module
fcheck classes Sources/AppleDocsStorage
fcheck classes Sources/AppleDocsMCP

# Emit full machine-readable structural & concurrency facts
fcheck facts Sources > facts.json

# Generate TLA+ module + TLC config for any actor and explore interleavings with TLC
fcheck tla Sources/AppleDocsStorage --type SQLiteReaderPool --output /tmp/tla
fcheck tla Sources/AppleDocsMCP --type AsyncPermitPool --output /tmp/tla
tlc -config /tmp/tla/SQLiteReaderPoolModel.cfg /tmp/tla/SQLiteReaderPoolModel.tla
```
