import AemiHTTP
import AemiJSONCore
import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import AppleDocsStorage
import Foundation
import OrderedCollections

/// SF Symbols HTTP API routes (`/api/symbols/*`).
extension WebHTTPResponder {
    func handleSymbolsAPI(path: String, query: [String: String]) async throws -> ServerResponse {
        switch path {
            case "/api/symbols", "/api/symbols/search":
                return try await handleAPISymbolsSearch(query: query, bunEnvelope: path == "/api/symbols/search")
            case "/api/symbols/index.json":
                return try await handleAPISymbolsIndex()
            default:
                return await handleAPISymbolItem(path: path, query: query)
        }
    }

    private func handleAPISymbolsSearch(query: [String: String], bunEnvelope: Bool) async throws -> ServerResponse {
        let q = query["q"] ?? ""
        let scope = nonEmpty(query["scope"])
        let limit = query["limit"].flatMap(Int.init) ?? 100
        if bunEnvelope {
            let payload = try await reader.withConnection { conn in
                try Self.searchSFSymbolsDetailed(query: q, scope: scope, limit: limit, on: conn)
            }
            return .json(Array(JavaScriptJSON.stringify(payload).utf8), status: .ok)
        }
        let items = try await reader.withConnection { conn in
            try AssetQueryService.searchSFSymbols(query: q, scope: scope ?? "public", limit: limit, on: conn)
        }
        return .json(Array(try PublicProjection.encodeJSON(items).utf8), status: .ok)
    }

    private func handleAPISymbolsIndex() async throws -> ServerResponse {
        let payload = try await reader.withConnection { conn -> String in
            let rows = try conn.query(
                """
                SELECT name, scope, categories_json, keywords_json, bitmap_only, render_unsupported,
                       codepoint, bundle_version
                FROM sf_symbols
                WHERE render_unsupported = 0
                ORDER BY CASE scope WHEN 'public' THEN 0 ELSE 1 END, COALESCE(order_index, 999999), name
                """
            )
            // @dl:disable -- lightweight symbol index JSON row projection
            let symbols: [JSONValue] = try rows.map { row in
                let categories = Self.parseJSONStringArray(try row.optionalText(at: 2))
                let keywords = Self.parseJSONStringArray(try row.optionalText(at: 3))
                let bitmapOnly = (try? row.integer(at: 4)) == 1
                let renderUnsupported = (try? row.integer(at: 5)) == 1
                let codepoint = try row.optionalInteger(at: 6)
                let version = try row.optionalText(at: 7)
                return .object([
                    "name": .string(try row.text(at: 0)),
                    "scope": .string(try row.text(at: 1)),
                    "categories": .array(categories.map(JSONValue.string)),
                    "keywords": .array(keywords.map(JSONValue.string)),
                    "bitmapOnly": .bool(bitmapOnly),
                    "renderUnsupported": .bool(renderUnsupported),
                    "codepoint": codepoint.map(JSONValue.int) ?? .null,
                    "codepointVersion": version.map(JSONValue.string) ?? .null
                ])
            }
            return JavaScriptJSON.stringify(.object(["count": .int(Int64(symbols.count)), "symbols": .array(symbols)]))
            // @dl:enable
        }
        return response(
            Array(payload.utf8),
            contentType: "application/json; charset=utf-8",
            extraHeaders: [(.cacheControl, "public, max-age=3600")]
        )
    }

    private static func parseJSONStringArray(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty, raw != "[]",
            let arr = try? AemiJSON.parse(Array(raw.utf8)).root.array
        else { return [] }
        return arr.compactMap(\.string)
    }

    private static func parseAvailabilityObject(_ raw: String?) -> JSONValue {
        guard let raw, let obj = try? AemiJSON.parse(Array(raw.utf8)).root.object else { return .null }
        return .object(
            OrderedDictionary(uniqueKeysWithValues: obj.compactMap { k, v in v.string.map { (k, .string($0)) } })
        )
    }

    private func handleAPISymbolItem(path: String, query: [String: String]) async -> ServerResponse {
        let parts = String(path.dropFirst("/api/symbols/".count)).split(separator: "/", maxSplits: 1)
        guard parts.count == 2, parts[0] == "public" || parts[0] == "private" else { return .status(.notFound) }
        let scope = String(parts[0])
        let leaf = String(parts[1])
        if leaf.hasSuffix(".json") {
            let encoded = String(leaf.dropLast(".json".count))
            guard let name = encoded.removingPercentEncoding, AssetRenderService.isValidSymbolName(name) else {
                return .status(.notFound)
            }
            return await symbolMetadataJSON(scope: scope, name: name)
        }
        if leaf.hasSuffix(".svg") || leaf.hasSuffix(".png") {
            let isPNG = leaf.hasSuffix(".png")
            let encoded = String(leaf.dropLast(4))
            guard let name = encoded.removingPercentEncoding, AssetRenderService.isValidSymbolName(name) else {
                return .status(.notFound)
            }
            return await renderSymbolAsset(scope: scope, name: name, isPNG: isPNG, query: query)
        }
        return .status(.notFound)
    }

    private func symbolMetadataJSON(scope: String, name: String) async -> ServerResponse {
        do {
            let payload: String? = try await reader.withConnection { conn in
                let resolved =
                    (try? AssetQueryService.resolveCanonicalSymbolName(name: name, scope: scope, on: conn)) ?? name
                guard
                    let row = try conn.queryOne(
                        """
                        SELECT name, scope, categories_json, keywords_json, aliases_json, availability_json,
                               order_index, codepoint, bundle_version
                        FROM sf_symbols WHERE scope = ? AND name = ? LIMIT 1
                        """,
                        bindings: [.text(scope), .text(resolved)]
                    )
                else { return nil }
                return JavaScriptJSON.stringify(try Self.symbolRowObject(row))
            }
            guard let payload else { return .status(.notFound) }
            return .json(Array(payload.utf8), status: .ok)
        } catch {
            return .status(.internalServerError)
        }
    }

    private func renderSymbolAsset(
        scope: String,
        name: String,
        isPNG: Bool,
        query: [String: String]
    ) async -> ServerResponse {
        let size = query["size"].flatMap(Int.init) ?? 64
        let weight = AssetRenderService.normalizeWeight(query["weight"])
        let scale = AssetRenderService.normalizeScale(query["scale"])
        let color = query["fg"] ?? query["color"] ?? (isPNG ? "#000000" : "currentColor")
        let background = query["bg"] ?? query["background"] ?? "transparent"
        let resolvedName =
            (try? await reader.withConnection {
                try AssetQueryService.resolveCanonicalSymbolName(name: name, scope: scope, on: $0)
            }) ?? name
        do {
            if isPNG {
                let png = try await AssetRenderService.renderSFSymbolPNG(
                    name: resolvedName,
                    scope: scope,
                    size: size,
                    weight: weight,
                    scale: scale,
                    color: color,
                    background: background,
                    resourcesDirectory: reader.resourcesDirectory
                )
                return response(png, contentType: "image/png", extraHeaders: [(.cacheControl, "public, max-age=86400")])
            }
            let svg = try AssetRenderService.renderSFSymbolSVG(
                name: resolvedName,
                scope: scope,
                size: size,
                weight: weight,
                scale: scale,
                color: color,
                background: background,
                resourcesDirectory: reader.resourcesDirectory
            )
            return svgResponse(svg)
        } catch {
            return .status(.notFound)
        }
    }

    private static func searchSFSymbolsDetailed(
        query: String,
        scope: String?,
        limit: Int,
        on connection: SQLiteConnection
    ) throws(SQLiteError) -> JSONValue {
        let clamped = Int64(max(1, min(limit, 500)))
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scoped: [SQLiteValue] = [.optionalText(scope), .optionalText(scope)]
        let rows: [SQLiteRow]
        if text.isEmpty {
            rows = try connection.query(
                """
                SELECT name, scope, categories_json, keywords_json, aliases_json, availability_json,
                       order_index, codepoint, bundle_version
                FROM sf_symbols WHERE (? IS NULL OR scope = ?)
                ORDER BY scope, COALESCE(order_index, 999999), name LIMIT ?
                """,
                bindings: scoped + [.integer(clamped)]
            )
        } else {
            let like = SQLiteValue.text("%\(text.lowercased())%")
            rows = try connection.query(
                """
                SELECT name, scope, categories_json, keywords_json, aliases_json, availability_json,
                       order_index, codepoint, bundle_version
                FROM sf_symbols WHERE (? IS NULL OR scope = ?) AND (
                  LOWER(name) LIKE ? OR LOWER(COALESCE(keywords_json, '')) LIKE ?
                  OR LOWER(COALESCE(categories_json, '')) LIKE ? OR LOWER(COALESCE(aliases_json, '')) LIKE ?)
                ORDER BY scope, COALESCE(order_index, 999999), name LIMIT ?
                """,
                bindings: scoped + [like, like, like, like, .integer(clamped)]
            )
        }
        var items: [JSONValue] = []
        items.reserveCapacity(rows.count)
        for row in rows {
            items.append(try symbolRowObject(row))
        }
        return .object(["results": .array(items)])
    }

    private static func symbolRowObject(_ row: SQLiteRow) throws(SQLiteError) -> JSONValue {
        let categories = parseJSONStringArray(try row.optionalText(at: 2))
        let keywords = parseJSONStringArray(try row.optionalText(at: 3))
        let aliases = parseJSONStringArray(try row.optionalText(at: 4))
        var obj: OrderedDictionary<String, JSONValue> = [
            "name": .string(try row.text(at: 0)),
            "scope": .string(try row.text(at: 1)),
            "categories": .array(categories.map(JSONValue.string)),
            "keywords": .array(keywords.map(JSONValue.string)),
            "aliases": .array(aliases.map(JSONValue.string)),
            "availability": parseAvailabilityObject(try row.optionalText(at: 5))
        ]
        if let order = try row.optionalInteger(at: 6) { obj["order_index"] = .int(order) }
        if let cp = try row.optionalInteger(at: 7) {
            obj["codepoint"] = .int(cp)
            let hex = String(cp, radix: 16, uppercase: true)
            obj["codepoint_display"] = .string(
                "U+\(hex.count < 4 ? String(repeating: "0", count: 4 - hex.count) + hex : hex)"
            )
        }
        if let ver = try row.optionalText(at: 8) { obj["bundle_version"] = .string(ver) }
        return .object(obj)
    }
}
