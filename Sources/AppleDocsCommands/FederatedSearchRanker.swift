public import AemiJSONCore
import Foundation
import OrderedCollections

/// Cross-corpus ranker combining hits from an official backend (local DB or remote instance) and
/// zero or more local extension SQLite databases using Reciprocal Rank Fusion (RRF) + exact-match
/// priority + configurable local extension boost.
public enum FederatedSearchRanker: Sendable {
    /// One ranked batch of hits returned by a single backend (`origin == "official"` or `"ext:<id>"`).
    public struct SourceBatch: Sendable {
        public let origin: String
        public let isExtension: Bool
        public let results: [JSONValue]

        public init(origin: String, isExtension: Bool, results: [JSONValue]) {
            self.origin = origin
            self.isExtension = isExtension
            self.results = results
        }
    }

    /// Standard RRF damping constant (`k = 60`).
    public static let rrfK: Double = 60.0

    /// Merges multiple source batches into a single ranked list of at most `limit` results.
    public static func merge(
        batches: [SourceBatch],
        query: String,
        localBoost: Double = 1.15,
        limit: Int = 25
    ) -> [JSONValue] {
        let nonEmpty = batches.filter { !$0.results.isEmpty }
        guard !nonEmpty.isEmpty else { return [] }

        var originsByPath: [String: Set<String>] = [:]
        for batch in nonEmpty {
            for item in batch.results {
                if let path = stringField(item, "path")?.lowercased() {
                    originsByPath[path, default: []].insert(batch.origin)
                }
            }
        }

        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        struct ScoredHit {
            let score: Double
            let tieRank: Int
            let originOrder: Int
            let item: JSONValue
        }
        var scored: [ScoredHit] = []

        for (batchIndex, batch) in nonEmpty.enumerated() {
            let weight = batch.isExtension ? localBoost : 1.0
            for (rankIndex, rawItem) in batch.results.enumerated() {
                let rrf = weight / (rrfK + Double(rankIndex + 1))
                let exactBonus = exactMatchBonus(item: rawItem, lowerQuery: normalizedQuery) * weight
                let annotated = annotateHit(
                    rawItem,
                    origin: batch.origin,
                    isExtension: batch.isExtension,
                    originsByPath: originsByPath
                )
                scored.append(
                    ScoredHit(score: rrf + exactBonus, tieRank: rankIndex, originOrder: batchIndex, item: annotated)
                )
            }
        }

        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-9 { return lhs.score > rhs.score }
            if lhs.tieRank != rhs.tieRank { return lhs.tieRank < rhs.tieRank }
            return lhs.originOrder < rhs.originOrder
        }

        let cap = max(1, limit)
        return Array(scored.prefix(cap).map(\.item))
    }

    private static func exactMatchBonus(item: JSONValue, lowerQuery: String) -> Double {
        guard !lowerQuery.isEmpty else { return 0 }
        let title = (stringField(item, "title") ?? "").lowercased()
        let path = (stringField(item, "path") ?? "").lowercased()
        let leaf = path.split(separator: "/").last.map(String.init) ?? path
        if path == lowerQuery || title == lowerQuery || leaf == lowerQuery {
            return 0.05
        }
        if title.hasPrefix(lowerQuery) || leaf.hasPrefix(lowerQuery) {
            return 0.01
        }
        return 0
    }

    private static func annotateHit(
        _ item: JSONValue,
        origin: String,
        isExtension: Bool,
        originsByPath: [String: Set<String>]
    ) -> JSONValue {
        guard case .object(var dict) = item else { return item }
        dict["origin"] = .string(origin)
        if isExtension, let rawPath = stringField(item, "path"),
            (originsByPath[rawPath.lowercased()]?.count ?? 0) > 1
        {
            dict["path"] = .string("\(origin)/\(rawPath)")
        }
        return .object(dict)
    }

    private static func stringField(_ value: JSONValue, _ key: String) -> String? {
        guard case .object(let dict) = value, case .string(let text)? = dict[key] else { return nil }
        return text
    }
}
