import AppleDocsCore
import AppleDocsSetup
public import AppleDocsStorage
import Foundation

/// Synchronizes the native macOS `CoreGlyphs.bundle` (public) and `CoreGlyphsPrivate.bundle` (private)
/// SF Symbols catalogs (`name_availability.plist`, `symbol_categories.plist`, `symbol_search.plist`,
/// `name_aliases.strings`, `symbol_order.plist`) directly into a Swift v1 ``CorpusStore``
/// (`sf_symbols` + `sf_symbols_fts`).
///
/// Compiles cleanly on Linux and fails with ``SetupError/unsupportedOnPlatform(feature:)`` when invoked
/// on non-macOS hosts.
public enum DarwinCoreGlyphsSync: Sendable {
    /// Summary of SF Symbols imported from one CoreGlyphs bundle.
    public struct SyncReport: Hashable, Sendable {
        public let bundlePath: String
        public let scope: String
        public let symbolsSynced: Int
    }

    /// Combined summary across both public and private CoreGlyphs bundles.
    public struct FullSyncReport: Hashable, Sendable {
        public let reports: [SyncReport]
        public var totalSynced: Int { reports.reduce(0) { $0 + $1.symbolsSynced } }
    }

    /// Catalog meta-keys present in Apple plists that are not renderable symbols (Bun parity).
    private static let catalogMetaNames: Set<String> = ["symbols", "year_to_release"]

    /// Reads CoreGlyphs metadata plists from `bundlePath` (or auto-discovered system CoreGlyphs for `scope`)
    /// and atomically upserts them into `store` under `scope` (`public` or `private`).
    public static func sync(
        into store: CorpusStore,
        bundlePath: String? = nil,
        scope: String = "public"
    ) throws -> SyncReport {
        #if os(macOS)
            let validScope = (scope == "private") ? "private" : "public"
            let resolvedBundle =
                try bundlePath
                ?? (validScope == "private"
                    ? DarwinAssetLocator.requireCoreGlyphsPrivateBundle()
                    : DarwinAssetLocator.requireCoreGlyphsBundle())
            let catalog = try loadCatalog(fromBundle: resolvedBundle)
            try writeCatalog(catalog, scope: validScope, into: store)
            return SyncReport(
                bundlePath: resolvedBundle,
                scope: validScope,
                symbolsSynced: catalog.sortedNames.count
            )
        #else
            _ = (store, bundlePath, scope)
            throw SetupError.unsupportedOnPlatform(feature: "CoreGlyphs SF Symbols catalog sync")
        #endif
    }

    /// Synchronizes both `CoreGlyphs.bundle` (public) and, when present on the host, `CoreGlyphsPrivate.bundle`
    /// (private) into `store`.
    public static func syncAll(
        into store: CorpusStore,
        publicBundlePath: String? = nil,
        privateBundlePath: String? = nil
    ) throws -> FullSyncReport {
        #if os(macOS)
            var reports: [SyncReport] = []
            reports.append(try sync(into: store, bundlePath: publicBundlePath, scope: "public"))
            if let resolvedPrivate = privateBundlePath ?? DarwinAssetLocator.discover().coreGlyphsPrivateBundlePath {
                reports.append(try sync(into: store, bundlePath: resolvedPrivate, scope: "private"))
            }
            return FullSyncReport(reports: reports)
        #else
            _ = (store, publicBundlePath, privateBundlePath)
            throw SetupError.unsupportedOnPlatform(feature: "CoreGlyphs SF Symbols catalog sync")
        #endif
    }
}

#if os(macOS)
    extension DarwinCoreGlyphsSync {
        private struct CatalogData {
            let sortedNames: [String]
            let obsoleteAliases: [String]
            let availability: [String: String]
            let categories: [String: [String]]
            let keywords: [String: [String]]
            let aliases: [String: [String]]
            let orderByName: [String: Int]
            let bundleVersion: String?
        }

        private static func loadCatalog(fromBundle bundlePath: String) throws -> CatalogData {
            let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
            let resourcesURL = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            let infoPlist = readPlistDictionary(at: bundleURL.appendingPathComponent("Contents/Info.plist"))
            let bundleVersion =
                (infoPlist["CFBundleShortVersionString"] as? String)
                ?? (infoPlist["CFBundleVersion"] as? String)

            let availabilityRoot = readPlistDictionary(
                at: resourcesURL.appendingPathComponent("name_availability.plist")
            )
            let symbolsAvailability = availabilityRoot["symbols"] as? [String: String] ?? [:]
            let categories =
                readPlistDictionary(at: resourcesURL.appendingPathComponent("symbol_categories.plist"))
                as? [String: [String]] ?? [:]
            let keywords =
                readPlistDictionary(at: resourcesURL.appendingPathComponent("symbol_search.plist"))
                as? [String: [String]] ?? [:]
            let orderList =
                readPlistArray(at: resourcesURL.appendingPathComponent("symbol_order.plist"))
                as? [String] ?? []
            let aliasesRaw =
                readPlistDictionary(at: resourcesURL.appendingPathComponent("name_aliases.strings"))
                as? [String: String] ?? [:]

            var names = Set(orderList)
            names.formUnion(symbolsAvailability.keys)
            names.formUnion(categories.keys)
            names.formUnion(keywords.keys)
            names.subtract(catalogMetaNames)

            // Renamed/deprecated alias keys (e.g. `123.rectangle` -> `numbers.rectangle`) appear in
            // `name_availability.plist` but do not have standalone glyphs in `Assets.car`. Keep them in
            // `aliases_json` on their canonical row and exclude them as standalone rows.
            var aliasKeysToDrop = Set<String>()
            var aliasesByCanonical: [String: [String]] = [:]
            for (alias, canonical) in aliasesRaw {
                guard !canonical.isEmpty, alias != canonical else { continue }
                aliasesByCanonical[canonical, default: []].append(alias)
                if names.contains(canonical) {
                    aliasKeysToDrop.insert(alias)
                }
            }
            names.subtract(aliasKeysToDrop)
            guard !names.isEmpty else {
                throw SetupError.ioFailure("No symbols found in \(resourcesURL.path)")
            }

            var orderByName: [String: Int] = [:]
            orderByName.reserveCapacity(orderList.count)
            for (idx, name) in orderList.enumerated() { orderByName[name] = idx }

            let sortedNames = names.sorted { lhs, rhs in
                let lo = orderByName[lhs] ?? Int.max
                let ro = orderByName[rhs] ?? Int.max
                return lo != ro ? lo < ro : lhs < rhs
            }
            return CatalogData(
                sortedNames: sortedNames,
                obsoleteAliases: aliasKeysToDrop.sorted(),
                availability: symbolsAvailability,
                categories: categories,
                keywords: keywords,
                aliases: aliasesByCanonical,
                orderByName: orderByName,
                bundleVersion: bundleVersion
            )
        }

        private static func writeCatalog(_ catalog: CatalogData, scope: String, into store: CorpusStore) throws {
            try store.connection.transaction {
                try purgeObsoleteAliases(catalog.obsoleteAliases, scope: scope, on: store.connection)
                for name in catalog.sortedNames {
                    try upsertSymbol(name, from: catalog, scope: scope, on: store.connection)
                }
            }
        }

        private static func purgeObsoleteAliases(
            _ aliases: [String],
            scope: String,
            on connection: SQLiteConnection
        ) throws {
            let ftsDelete =
                "DELETE FROM sf_symbols_fts WHERE rowid = (SELECT rowid FROM sf_symbols WHERE scope = ? AND name = ?)"
            let rowDelete = "DELETE FROM sf_symbols WHERE scope = ? AND name = ?"
            for alias in aliases {
                let b: [SQLiteValue] = [.text(scope), .text(alias)]
                try connection.execute(ftsDelete, bindings: b)
                try connection.execute(rowDelete, bindings: b)
            }
        }

        private static func upsertSymbol(
            _ name: String,
            from catalog: CatalogData,
            scope: String,
            on connection: SQLiteConnection
        ) throws {
            let categories = catalog.categories[name] ?? []
            let keywords = catalog.keywords[name] ?? []
            let aliases = (catalog.aliases[name] ?? []).sorted()
            let avail = catalog.availability[name].map { ["release": $0] } ?? [:]
            try connection.execute(
                """
                INSERT INTO sf_symbols (
                    name, scope, categories_json, keywords_json, aliases_json,
                    availability_json, order_index, bundle_version, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, datetime('now'))
                ON CONFLICT(scope, name) DO UPDATE SET
                    categories_json = excluded.categories_json, keywords_json = excluded.keywords_json,
                    aliases_json = excluded.aliases_json, availability_json = excluded.availability_json,
                    order_index = excluded.order_index,
                    bundle_version = COALESCE(excluded.bundle_version, sf_symbols.bundle_version),
                    updated_at = datetime('now')
                """,
                bindings: [
                    .text(name), .text(scope),
                    .text(encodeJSON(categories, fallback: "[]")), .text(encodeJSON(keywords, fallback: "[]")),
                    .text(encodeJSON(aliases, fallback: "[]")), .text(encodeJSON(avail, fallback: "{}")),
                    catalog.orderByName[name].map { .integer(Int64($0)) } ?? .null,
                    .optionalText(catalog.bundleVersion)
                ]
            )
            let pair: [SQLiteValue] = [.text(scope), .text(name)]
            try connection.execute(
                "DELETE FROM sf_symbols_fts WHERE rowid = (SELECT rowid FROM sf_symbols WHERE scope = ? AND name = ?)",
                bindings: pair
            )
            try connection.execute(
                """
                INSERT INTO sf_symbols_fts (rowid, name, keywords, categories, aliases)
                VALUES ((SELECT rowid FROM sf_symbols WHERE scope = ? AND name = ?), ?, ?, ?, ?)
                """,
                bindings: pair + [
                    .text(name), .text(keywords.joined(separator: " ")),
                    .text(categories.joined(separator: " ")), .text(aliases.joined(separator: " "))
                ]
            )
        }

        private static func readPlist<T>(at url: URL) -> T? {
            guard let data = try? BoundedFileReader.readData(at: url, maxBytes: 32 * 1_048_576),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
                let typed = plist as? T
            else { return nil }
            return typed
        }

        private static func readPlistDictionary(at url: URL) -> [String: Any] { readPlist(at: url) ?? [:] }
        private static func readPlistArray(at url: URL) -> [Any] { readPlist(at: url) ?? [] }

        private static func encodeJSON<T: Encodable>(_ value: T, fallback: String) -> String {
            guard let data = try? JSONEncoder().encode(value) else { return fallback }
            return String(decoding: data, as: UTF8.self)
        }
    }
#endif
