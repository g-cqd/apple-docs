import AppleDocsCommands
import AppleDocsCore
import AppleDocsSearch
import AppleDocsStorage
import ArgumentParser
import Foundation

/// Builds a CRC32C-verified `AemiVector.TurboQuantIndex` (`.atq`) sidecar next to the SQLite corpus
/// (`<db>.atq`) by streaming `document_chunks.vec_i8` in two O(dim)-RAM passes, and optionally benchmarks
/// live semantic retrieval latency & overlap against 1-bit BBQ + SQLite int8 rescore.
struct SidecarSubcommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sidecar",
        abstract: "Build and optionally benchmark an AemiVector TurboQuant (.atq) vector sidecar."
    )

    @Option(name: .long, help: "Override corpus database path.")
    var db: String?

    @Option(name: .shortAndLong, help: "Override output .atq path (defaults to <db>.atq).")
    var output: String?

    @Option(name: .long, help: "Quantization bit width (4 or 2).")
    var bits = 4

    @Flag(name: .long, help: "Omit the 1-bit sign plane (smaller file, slower full scan).")
    var noSignPlane = false

    @Flag(name: .long, help: "Skip building if the sidecar already exists and only run --benchmark.")
    var benchmarkOnly = false

    @Flag(name: .long, help: "Benchmark live semantic retrieval (1-bit BBQ+int8 vs .atq TurboQuant).")
    var benchmark = false

    func run() throws {
        let dbPath = db ?? CorpusPaths.defaultDatabasePath()
        let sidecarPath = output ?? (dbPath + ".atq")
        let conn = try SQLiteConnection(path: dbPath, options: .readOnly)
        defer { conn.close() }

        let clock = ContinuousClock()
        if !benchmarkOnly || !FileManager.default.fileExists(atPath: sidecarPath) {
            var count = 0
            let elapsed = try clock.measure {
                count = try ChunkVectorStore.buildTurboQuantSidecar(
                    from: conn,
                    toPath: sidecarPath,
                    bitWidth: bits,
                    centered: true,
                    includeSignPlane: !noSignPlane
                )
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: sidecarPath)
            let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let mib = Double(bytes) / (1024.0 * 1024.0)
            let sec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
            print(
                "Built \(sidecarPath): \(count) chunks, \(bits)-bit centered TurboQuant, "
                    + String(format: "%.1f MiB in %.2f s", mib, sec)
            )
        }

        guard benchmark else { return }
        try runLiveBenchmark(connection: conn, sidecarPath: sidecarPath)
    }

    private func runLiveBenchmark(connection: SQLiteConnection, sidecarPath: String) throws {
        let embedder = try Model2VecEmbedder(modelDirectory: CorpusPaths.defaultModelDirectory())
        let clock = ContinuousClock()
        var baseStore: ChunkVectorStore?
        var tqStore: ChunkVectorStore?
        let baseLoad = try clock.measure { baseStore = try ChunkVectorStore.load(from: connection) }
        let tqLoad = try clock.measure {
            tqStore = try ChunkVectorStore.load(from: connection, turboQuantSidecarPath: sidecarPath)
        }
        guard let base = baseStore, let tq = tqStore, tq.turboQuant != nil else {
            throw ValidationError("Failed to load ChunkVectorStore or sidecar at \(sidecarPath)")
        }
        print(
            "Loaded \(base.count) chunks (\(base.dimensions)d): base=\(formatMs(baseLoad)), "
                + "base+atq=\(formatMs(tqLoad))"
        )
        let queries = [
            "NavigationStack path state restoration",
            "MTLSharedEvent GPU synchronization compute encoder",
            "Keychain SecItemAdd accessibility WhenUnlockedThisDeviceOnly",
            "SwiftUI Observable macro view updates",
            "WKWebView content rule list JSON blocking",
            "CoreAudio AVAudioEngine real-time tap buffer",
            "NSFileCoordinator atomic file write bookmark",
            "URLSession WebSocket ping pong disconnect"
        ]
        let summary = measureQueries(
            queries,
            embedder: embedder,
            base: base,
            tq: tq,
            connection: connection
        )
        print(
            String(
                format: "Live %d-chunk semantic benchmark (%d queries, top-20): BBQ+SQLite-i8 p50=%.2f ms | "
                    + "TQ%d .atq p50=%.2f ms (%.2fx) | top-10 overlap=%.0f%%",
                base.count,
                queries.count,
                summary.bbqP50,
                bits,
                summary.tqP50,
                summary.bbqP50 / max(summary.tqP50, 1e-6),
                summary.meanOverlap * 100
            )
        )
    }

    private func measureQueries(
        _ queries: [String],
        embedder: Model2VecEmbedder,
        base: ChunkVectorStore,
        tq: ChunkVectorStore,
        connection: SQLiteConnection
    ) -> (bbqP50: Double, tqP50: Double, meanOverlap: Double) {
        let clock = ContinuousClock()
        let warmVec = embedder.embed(queries[0])
        _ = SemanticCandidates.candidates(query: warmVec, store: base, topK: 20, on: connection)
        _ = SemanticCandidates.candidates(query: warmVec, store: tq, topK: 20, on: connection)

        var bbqTimes: [Double] = []
        var tqTimes: [Double] = []
        var overlaps: [Double] = []
        for q in queries {
            let vec = embedder.embed(q)
            var hBBQ: [SemanticCandidates.Candidate] = []
            var hTQ: [SemanticCandidates.Candidate] = []
            let dtBBQ = clock.measure {
                hBBQ = SemanticCandidates.candidates(query: vec, store: base, topK: 20, on: connection)
            }
            let dtTQ = clock.measure {
                hTQ = SemanticCandidates.candidates(query: vec, store: tq, topK: 20, on: connection)
            }
            bbqTimes.append(ms(dtBBQ))
            tqTimes.append(ms(dtTQ))
            let setA = Set(hBBQ.prefix(10).map(\.documentID))
            let setB = Set(hTQ.prefix(10).map(\.documentID))
            overlaps.append(Double(setA.intersection(setB).count) / 10.0)
        }
        let meanOverlap = overlaps.reduce(0, +) / Double(overlaps.count)
        return (bbqTimes.sorted()[bbqTimes.count / 2], tqTimes.sorted()[tqTimes.count / 2], meanOverlap)
    }

    private func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) * 1e-15
    }

    private func formatMs(_ d: Duration) -> String {
        String(format: "%.0f ms", ms(d))
    }
}
