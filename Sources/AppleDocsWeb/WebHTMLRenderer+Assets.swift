import AemiJSONCore
public import AppleDocsOutput
import Foundation
import OrderedCollections

extension WebHTMLRenderer {
    /// Renders `/symbols` matching Bun's interactive 3-column SF Symbols browser
    /// (`symbols-page.js`: category rail, virtualized grid, color/size/weight/scale inspector,
    /// Copy SVG / Download SVG / Download PNG), with SSR fallback list for no-JS crawlers.
    public static func renderSymbolsPage(
        query: String,
        scope: String,
        symbols: [PublicSFSymbol],
        publicCount: Int? = nil,
        privateCount: Int? = nil,
        provenance: WebFooterProvenance = .init()
    ) -> String {
        let pub = publicCount ?? symbols.filter { $0.scope == "public" }.count
        let priv = privateCount ?? symbols.filter { $0.scope == "private" }.count
        let total = pub + priv
        let body = """
            <header class="symbols-page__header">
              <h1>SF Symbols</h1>
              <p class="symbols-page__lede"><span id="symbols-count">\(total)</span> symbols indexed (\(pub) public, \(priv) private). Tap a tile to open it; customize size, weight, and color in the toolbar.</p>
            </header>
            <div class="symbols-toolbar" role="search" aria-label="Symbol toolbar">
              <div class="symbols-toolbar__row symbols-toolbar__row--search">
                <input id="symbols-q" class="symbols-search" type="search" value="\(escapeHTML(query))" placeholder="Search symbols (⌘K)…" aria-label="Search symbols" autocomplete="off" enterkeyhint="search">
                <select id="symbols-scope" class="symbols-scope" aria-label="Scope">
                  <option value=""\(scope.isEmpty ? " selected" : "")>All scopes</option>
                  <option value="public"\(scope == "public" ? " selected" : "")>Public</option>
                  <option value="private"\(scope == "private" ? " selected" : "")>Private</option>
                </select>
                <select id="symbols-category-mobile" class="symbols-category-mobile" aria-label="Category"><option value="">All categories</option></select>
              </div>
              <div class="symbols-toolbar__row symbols-toolbar__row--customize">
                <label class="symbols-control symbols-control--color">
                  <span class="symbols-control__legend">Color</span>
                  <span class="symbols-color">
                    <input id="symbols-color" type="color" value="#000000" aria-label="Symbol color">
                    <input id="symbols-color-hex" type="text" value="#000000" pattern="^#[0-9a-fA-F]{6}$" maxlength="7" aria-label="Symbol color hex">
                  </span>
                </label>
                <label class="symbols-control symbols-control--size">
                  <span class="symbols-control__legend">Tile size <span id="symbols-size-value">48</span>px</span>
                  <input id="symbols-size" type="range" min="24" max="120" value="48" aria-label="Tile size in pixels">
                </label>
                <span id="symbols-status" class="symbols-status" role="status" aria-live="polite"></span>
              </div>
            </div>
            <div class="symbols-layout" id="symbols-layout">
              <aside class="symbols-categories" id="symbols-categories" aria-label="Categories">
                <h2 class="symbols-categories__title">Categories</h2>
                <ul class="symbols-categories__list" id="symbols-categories-list" role="listbox" aria-label="Filter by category"></ul>
              </aside>
              <div id="symbols-scroller" class="symbols-scroller" tabindex="0" aria-label="Symbol grid">
                <p id="symbols-typing-hint" class="symbols-typing-hint" hidden></p>
                <div id="symbols-grid" class="symbols-grid" role="grid">\(ssrSymbolFallback(symbols))</div>
              </div>
              \(symbolsDetailAside)
            </div>
            <div class="symbols-mobile-bar" id="symbols-mobile-bar" hidden>
              <button id="symbols-mobile-back" type="button" class="symbols-mobile-bar__back" aria-label="Back to grid">&larr;</button>
              <span id="symbols-mobile-name" class="symbols-mobile-bar__name"></span>
              <button id="symbols-mobile-copy" type="button" class="symbols-mobile-bar__cta">Copy SVG</button>
            </div>
            """
        return page(
            title: "Symbols — \(siteName)",
            description:
                "Browse, search, and download SF Symbols. Customize size and colors before exporting SVG or PNG.",
            mainClass: "main-content symbols-page",
            scripts: ["symbols-page.js"],
            provenance: provenance,
            body: body
        )
    }

    /// Renders `/fonts` matching Bun's interactive Apple Fonts previewer (`fonts-page.js` + `/api/fonts/faces.css`,
    /// sample text / size / weight / italic / optical style controls, family ZIP downloads, and `<script id="fonts-data">`).
    public static func renderFontsPage(families: [PublicAppleFontFamily], provenance: WebFooterProvenance = .init())
        -> String
    {
        let familiesJSON = encodeFontsJSON(families).replacing("<", with: "\\u003c")
        let cards = families.map(renderFontFamilyCard).joined(separator: "\n")
        let body = """
            \(fontsTesterHTML)
            <section class="font-family-grid" id="font-family-grid">\(cards)</section>
            <div class="fonts-bottom-bar" id="fonts-bottom-bar">
              <a class="fonts-bottom-bar__cta" href="#" id="fonts-bottom-bar-cta" download hidden>Download family</a>
              <a class="fonts-bottom-bar__cta fonts-bottom-bar__cta--all" href="#" id="fonts-bottom-bar-all">Jump to family list</a>
            </div>
            <script id="fonts-data" type="application/json">\(familiesJSON)</script>
            """
        return page(
            title: "Fonts — \(siteName)",
            description: "Browse, preview, and download Apple typography (SF Pro, SF Mono, New York, …).",
            headExtra: #"<link rel="stylesheet" href="/api/fonts/faces.css">"#,
            mainClass: "main-content fonts-page",
            scripts: ["fonts-page.js"],
            provenance: provenance,
            body: body
        )
    }

    private static func renderFontFamilyCard(_ family: PublicAppleFontFamily) -> String {
        let total = family.files.count
        let variableCount = family.files.filter { $0.isVariable == true }.count
        let staticCount = total - variableCount
        var metaParts = ["\(total) file\(total == 1 ? "" : "s")"]
        if variableCount > 0 { metaParts.append("\(variableCount) variable") }
        let meta = metaParts.joined(separator: " · ")
        let enc = family.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? family.id
        var buttons = [
            "<a class=\"font-family__download\" href=\"/api/fonts/family/\(escapeHTML(enc)).zip\" download>Download all</a>"
        ]
        if variableCount > 0 {
            buttons.append(
                "<a class=\"font-family__download font-family__download--alt\" href=\"/api/fonts/family/\(escapeHTML(enc)).zip?subset=variable\" download>Variable only</a>"
            )
        }
        if staticCount > 0 {
            buttons.append(
                "<a class=\"font-family__download font-family__download--alt\" href=\"/api/fonts/family/\(escapeHTML(enc)).zip?subset=static\" download>Static only</a>"
            )
        }
        return """
            <article class="font-family" data-family-id="\(escapeHTML(family.id))">
              <header class="font-family__header">
                <div class="font-family__title-row"><h2 class="font-family__title">\(escapeHTML(family.displayName))</h2></div>
                <p class="font-family__meta">\(escapeHTML(meta))</p>
                <div class="font-family__downloads">\(buttons.joined())</div>
              </header>
              <div class="font-family__variants" data-variants></div>
              <div class="font-family__preview" data-preview></div>
            </article>
            """
    }

    private static let fontsTesterHTML = """
        <header class="fonts-page__header">
          <h1>Apple Fonts</h1>
          <p class="fonts-page__lede">Live preview every family with its real files. Set the sample, size, weight, and italic once — every preview on the page follows. Grab a ZIP per family.</p>
        </header>
        <section class="fonts-tester" aria-label="Font preview controls">
          <label class="fonts-tester__field"><span class="fonts-tester__label">Sample text</span>
            <input id="fonts-sample" class="fonts-tester__sample" type="text" aria-label="Sample text" value="Reading Apple docs in good type." enterkeyhint="done">
          </label>
          <div class="fonts-tester__row">
            <label class="fonts-tester__field fonts-tester__field--size"><span class="fonts-tester__label">Size <span id="fonts-size-value">48</span>px</span>
              <input id="fonts-size" type="range" min="12" max="144" value="48" aria-label="Preview size in pixels">
            </label>
            <label class="fonts-tester__field fonts-tester__field--weight"><span class="fonts-tester__label">Weight <span id="fonts-weight-value">400</span></span>
              <input id="fonts-weight" type="range" min="100" max="900" step="100" value="400" aria-label="Font weight, 100 to 900">
            </label>
            <label class="fonts-tester__field fonts-tester__field--italic"><span class="fonts-tester__label">Italic</span>
              <span class="fonts-tester__switch"><input id="fonts-italic" type="checkbox" role="switch" aria-label="Italic"><span class="fonts-tester__switch-track" aria-hidden="true"></span></span>
            </label>
            <label class="fonts-tester__field fonts-tester__field--style"><span class="fonts-tester__label">Style</span>
              <select id="fonts-style" class="fonts-tester__style" aria-label="Optical-size variant">
                <option value="auto" selected>Auto (best fit)</option>
                <option value="Display">Display</option><option value="Text">Text</option><option value="Rounded">Rounded</option>
                <option value="Small">Small</option><option value="Medium">Medium</option><option value="Large">Large</option><option value="ExtraLarge">Extra Large</option>
              </select>
            </label>
          </div>
        </section>
        """

    private static func ssrSymbolFallback(_ symbols: [PublicSFSymbol]) -> String {
        symbols.prefix(60)
            .map { symbol in
                let name = escapeHTML(symbol.name)
                return "<span class=\"sr-only\">\(name)</span>"
            }
            .joined()
    }

    private static func encodeFontsJSON(_ families: [PublicAppleFontFamily]) -> String {
        let arr: [JSONValue] = families.map { family in
            let files: [JSONValue] = family.files.map { file in
                var obj: OrderedDictionary<String, JSONValue> = [
                    "id": .string(file.id),
                    "file_name": .string(file.fileName),
                    "format": .string(file.format ?? ""),
                    "is_variable": .bool(file.isVariable ?? false),
                    "italic": .bool(file.italic == true || file.fileName.localizedCaseInsensitiveContains("italic"))
                ]
                if let style = file.styleName { obj["style_name"] = .string(style) }
                if let weight = file.weight, let w = Int64(weight) { obj["weight"] = .int(w) }
                if let variant = deriveFontVariant(fileName: file.fileName, styleName: file.styleName) {
                    obj["variant"] = .string(variant)
                }
                return .object(obj)
            }
            return .object([
                "id": .string(family.id),
                "display_name": .string(family.displayName),
                "files": .array(files)
            ])
        }
        return JavaScriptJSON.stringify(.array(arr))
    }

    private static func deriveFontVariant(fileName: String, styleName: String?) -> String? {
        let hay = "\(fileName) \(styleName ?? "")"
        for variant in ["ExtraLarge", "Display", "Rounded", "Text", "Small", "Medium", "Large"]
        where hay.contains(variant) {
            return variant
        }
        return nil
    }

    private static let symbolsDetailAside = """
        <aside id="symbols-detail" class="symbols-detail" hidden aria-label="Symbol detail">
          <button id="symbols-detail-close" class="symbols-detail__close" type="button" aria-label="Close detail">&times;</button>
          <div class="symbols-detail__preview-wrap"><span id="symbols-detail-preview" class="symbols-detail__preview" role="img" aria-label=""></span></div>
          <h2 id="symbols-detail-name" class="symbols-detail__name"></h2>
          <p id="symbols-detail-scope" class="symbols-detail__scope"></p>
          <section class="symbols-detail__axes" aria-label="Variable axes">
            <fieldset class="symbols-control symbols-control--weight"><legend class="symbols-control__legend">Weight</legend>
              <div class="symbols-control__pills" role="radiogroup" aria-label="Weight" data-axis="weight">
                <button type="button" class="symbols-pill" role="radio" data-weight="ultralight" aria-checked="false">UL</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="thin" aria-checked="false">T</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="light" aria-checked="false">L</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="regular" aria-checked="true">R</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="medium" aria-checked="false">M</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="semibold" aria-checked="false">SB</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="bold" aria-checked="false">B</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="heavy" aria-checked="false">H</button>
                <button type="button" class="symbols-pill" role="radio" data-weight="black" aria-checked="false">Bk</button>
              </div>
            </fieldset>
            <fieldset class="symbols-control symbols-control--scale"><legend class="symbols-control__legend">Scale</legend>
              <div class="symbols-control__pills" role="radiogroup" aria-label="Scale" data-axis="scale">
                <button type="button" class="symbols-pill" role="radio" data-scale="small" aria-checked="false">S</button>
                <button type="button" class="symbols-pill" role="radio" data-scale="medium" aria-checked="true">M</button>
                <button type="button" class="symbols-pill" role="radio" data-scale="large" aria-checked="false">L</button>
              </div>
            </fieldset>
          </section>
          <section class="symbols-detail__downloads" aria-label="Downloads">
            <button id="symbols-detail-copy-svg" class="symbols-detail__download symbols-detail__download--primary" type="button">Copy SVG</button>
            <a id="symbols-detail-download-svg" class="symbols-detail__download" href="#" download>Download SVG</a>
            <a id="symbols-detail-download-png" class="symbols-detail__download" href="#" download>Download PNG</a>
          </section>
          <section class="symbols-detail__metadata" aria-label="Metadata"><dl id="symbols-detail-meta"></dl></section>
        </aside>
        """
}
