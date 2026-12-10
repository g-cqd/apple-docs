import AemiHTTP
import AemiJSONCore
import AppleDocsCommands
import AppleDocsContent
import AppleDocsCore
import AppleDocsOutput
import AppleDocsSearch
import AppleDocsStorage
import Foundation
import OrderedCollections

/// Read-only JSON API (`/api/search`, `/api/filters`, `/api/doc`, `/api/frameworks`, and dispatch into asset APIs).
extension WebHTTPResponder {
    func handleAPI(path: String, query: [String: String]) async -> ServerResponse {
        do {
            switch path {
                case "/api/search":
                    return try await handleAPISearch(query: query)
                case "/api/filters":
                    return try await handleAPIFilters()
                case "/api/doc":
                    return try await handleAPIDoc(query: query)
                case "/api/frameworks":
                    let kind = query["kind"]
                    let items = try await reader.withStore { try CorpusQueryService.listFrameworks(kind: kind, on: $0) }
                    return .json(Array(try PublicProjection.encodeJSON(items).utf8), status: .ok)
                case "/api/symbols", "/api/symbols/search", "/api/symbols/index.json":
                    return try await handleSymbolsAPI(path: path, query: query)
                case "/api/fonts", "/api/fonts/faces.css", "/api/fonts/text.svg", "/api/fonts/subset":
                    return try await handleFontsAPI(path: path, query: query)
                default:
                    if path.hasPrefix("/api/symbols/") {
                        return try await handleSymbolsAPI(path: path, query: query)
                    }
                    if path.hasPrefix("/api/fonts/") {
                        return try await handleFontsAPI(path: path, query: query)
                    }
                    return .status(.notFound)
            }
        } catch {
            return .json(Array("{\"error\":\"internal error\"}".utf8), status: .internalServerError)
        }
    }

    private func handleAPISearch(query: [String: String]) async throws -> ServerResponse {
        let q = (query["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return .json(Array(#"{"query":"","total":0,"results":[]}"#.utf8), status: .ok)
        }
        var opts = SearchOptions(
            query: q,
            framework: nonEmpty(query["framework"]),
            source: nonEmpty(query["source"]),
            kind: nonEmpty(query["kind"]),
            language: nonEmpty(query["language"]),
            platform: nonEmpty(query["platform"]),
            minimumVersions: parseMinVersions(query),
            limit: max(1, min(query["limit"].flatMap(Int.init) ?? 25, 100)),
            offset: max(0, query["offset"].flatMap(Int.init) ?? 0),
            year: query["year"].flatMap(Int.init),
            track: nonEmpty(query["track"]),
            deprecated: nonEmpty(query["deprecated"])
        )
        let deep = query["deep"] == "1" || query["full_text"] == "1"
        opts.fuzzy = query["fuzzy"] == "1" && query["no_fuzzy"] != "1"
        opts.noDeep = query["no_deep"] == "1" || !deep
        opts.noEager = query["no_eager"] == "1"
        opts.fast = query["exhaustive"] != "1"

        let searchOpts = opts
        let semantic = await reader.semanticResources()
        let outcome = try await reader.withConnection { conn in
            try CorpusSearch.search(searchOpts, semantic: semantic, on: conn)
        }
        var hasApproximate = false
        let results: [JSONValue] = outcome.results.map { item in
            let rec = item.record
            var obj: OrderedDictionary<String, JSONValue> = [
                "path": .string(rec.path),
                "webPath": .string(WebDocPath.safeKey(rec.path)),
                "title": .string(rec.title ?? rec.path),
                "framework": .string(rec.framework ?? ""),
                "rootSlug": .string(rec.rootSlug ?? "")
            ]
            if let kind = rec.roleHeading ?? rec.role { obj["kind"] = .string(kind) }
            if let sourceType = rec.sourceType { obj["sourceType"] = .string(sourceType) }
            if let abstract = MarkdownSanitizer.extractPlainAbstract(rec.abstract) {
                obj["abstract"] = .string(abstract)
            }
            if let snippet = MarkdownSanitizer.extractPlainAbstract(item.snippet) { obj["snippet"] = .string(snippet) }
            if rec.isDeprecated { obj["deprecated"] = .bool(true) }
            if rec.isBeta { obj["beta"] = .bool(true) }
            if item.matchQuality == "fuzzy" || item.matchQuality.hasPrefix("relaxed") {
                obj["confidence"] = .string("approximate")
                hasApproximate = true
            }
            return .object(obj)
        }
        var payload: OrderedDictionary<String, JSONValue> = [
            "query": .string(outcome.query),
            "total": .int(Int64(outcome.total)),
            "hasMore": .bool(outcome.hasMore),
            "results": .array(results)
        ]
        if hasApproximate { payload["approximate"] = .bool(true) }
        return .json(Array(JavaScriptJSON.stringify(.object(payload)).utf8), status: .ok)
    }

    private func handleAPIFilters() async throws -> ServerResponse {
        let json = try await reader.withConnection { conn -> String in
            // @dl:disable -- SQLite facet query for /api/filters
            let fwRows = try conn.query(
                """
                SELECT DISTINCT COALESCE(r.display_name, d.framework) AS label, d.framework AS value
                FROM documents d LEFT JOIN roots r ON r.slug = d.framework
                WHERE d.framework IS NOT NULL ORDER BY label
                """
            )
            let frameworks: [JSONValue] = try fwRows.map { row in
                .object(["label": .string(try row.text(at: 0)), "value": .string(try row.text(at: 1))])
            }
            let kindRows = try conn.query(
                "SELECT DISTINCT role_heading FROM documents WHERE role_heading IS NOT NULL ORDER BY role_heading"
            )
            let kinds: [JSONValue] = try kindRows.map { .string(try $0.text(at: 0)) }
            let yearRows =
                (try? conn.query(
                    """
                    SELECT CAST(json_extract(source_metadata, '$.year') AS INTEGER) AS year, COUNT(*) AS count
                    FROM documents
                    WHERE source_type = 'wwdc' AND json_extract(source_metadata, '$.year') IS NOT NULL
                    GROUP BY year ORDER BY year DESC
                    """
                )) ?? []
            // @dl:enable
            let years: [JSONValue] = yearRows.compactMap { row in
                guard let y = try? row.integer(at: 0), let c = try? row.integer(at: 1) else { return nil }
                return .object(["year": .int(y), "count": .int(c)])
            }
            return JavaScriptJSON.stringify(
                .object(["frameworks": .array(frameworks), "kinds": .array(kinds), "wwdcYears": .array(years)])
            )
        }
        return .json(Array(json.utf8), status: .ok)
    }

    private func handleAPIDoc(query: [String: String]) async throws -> ServerResponse {
        guard let rawPath = query["path"], let key = try? DocumentKey(rawPath) else {
            return .json(Array("{\"error\":\"invalid path\"}".utf8), status: .badRequest)
        }
        guard
            let detail = try await reader.withStore({
                try CorpusQueryService.readDocument(key: key, on: $0)
            })
        else {
            return .json(Array("{\"error\":\"not found\"}".utf8), status: .notFound)
        }
        return .json(Array(try PublicProjection.encodeJSON(detail).utf8), status: .ok)
    }

    private func parseMinVersions(_ query: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (param, platform) in [
            ("min_ios", "ios"), ("min_macos", "macos"), ("min_watchos", "watchos"),
            ("min_tvos", "tvos"), ("min_visionos", "visionos")
        ] {
            if let v = nonEmpty(query[param]) { out[platform] = v }
        }
        return out
    }

    func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
