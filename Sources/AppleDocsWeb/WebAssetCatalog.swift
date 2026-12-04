/// Embedded static web assets served at `/assets/<name>` and `/worker/search-worker.js` and copied during `web build`.
enum WebAssetCatalog {
    struct Asset: Sendable {
        let contentType: String
        let bytes: [UInt8]
    }

    static let assets: [String: Asset] = [
        "style.css": Asset(contentType: "text/css; charset=utf-8", bytes: Array(EmbeddedStylesheet.text.utf8)),
        "app.js": Asset(contentType: "text/javascript; charset=utf-8", bytes: Array(EmbeddedScript.text.utf8)),
        "core.js": Asset(contentType: "text/javascript; charset=utf-8", bytes: Array(EmbeddedCoreScript.text.utf8)),
        "listing.js": Asset(
            contentType: "text/javascript; charset=utf-8",
            bytes: Array(EmbeddedListingScript.text.utf8)
        ),
        "lang-toggle.js": Asset(
            contentType: "text/javascript; charset=utf-8",
            bytes: Array(EmbeddedLangToggleScript.text.utf8)
        ),
        "search-page.js": Asset(
            contentType: "text/javascript; charset=utf-8",
            bytes: Array(EmbeddedSearchPageScript.text.utf8)
        ),
        "symbols-page.js": Asset(
            contentType: "text/javascript; charset=utf-8",
            bytes: Array(EmbeddedSymbolsPageScript.text.utf8)
        ),
        "fonts-page.js": Asset(
            contentType: "text/javascript; charset=utf-8",
            bytes: Array(EmbeddedFontsPageScript.text.utf8)
        )
    ]

    /// Short content hash (8 hex chars) for `/assets/style.css?v=…` cache-busting across server upgrades.
    static let styleVersion: String = {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in EmbeddedStylesheet.text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return String(hash & 0xFFFF_FFFF, radix: 16)
    }()

    static let searchWorker = Asset(
        contentType: "text/javascript; charset=utf-8",
        bytes: Array(EmbeddedSearchWorkerScript.text.utf8)
    )

    static func asset(named name: String) -> Asset? {
        guard !name.contains("/"), !name.contains("..") else { return nil }
        return assets[name]
    }
}
