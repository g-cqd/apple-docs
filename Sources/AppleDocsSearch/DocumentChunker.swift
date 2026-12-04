public import AppleDocsCore

/// Context-enriched document chunker combining Bun's sliding-window section layout with Anthropic's
/// **Contextual Retrieval** (2024): every chunk carries a compact document header (`Framework — Title (Kind)`)
/// so body/discussion chunks never lose their framework/symbol identity when embedded independently, while
/// keeping chunk 0 as the full anchor (`Framework — Title. Abstract. Headings`, ≤ 1,200 UTF-16 code units).
public enum DocumentChunker {
    public static let maxChunks = 8
    static let anchorMax = 1_200
    static let windowChars = 880
    static let overlapChars = 160
    private static let skippedKinds: Set<String> = [
        "declaration", "parameters", "parameter", "returnvalue", "return value", "attributes", "availability"
    ]

    /// Chunks a document with optional Contextual Retrieval metadata (`framework`, `roleHeading`, `path`).
    public static func chunks(
        title: String?,
        abstract: String?,
        headings: String?,
        sections: [DocumentSectionRecord],
        framework: String? = nil,
        roleHeading: String? = nil
    ) -> [String] {
        let hasContext = framework != nil || roleHeading != nil
        let contextPrefix =
            hasContext ? buildContextPrefix(framework: framework, title: title, roleHeading: roleHeading) : nil
        let anchorParts = [contextPrefix ?? title, abstract, headings]
            .compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
        var chunks = [prefix(Array(anchorParts.joined(separator: ". ").utf16), anchorMax)]
        let hasAbstract = !(abstract ?? "").isEmpty
        let chunkHeader = contextPrefix.map { "\($0): " } ?? ""
        for section in sections where chunks.count < maxChunks {
            let kind = section.sectionKind.lowercased()
            if skippedKinds.contains(kind) || kind.hasPrefix("rest") { continue }
            if kind == "abstract", hasAbstract { continue }
            let body = DocumentPlainText.trim(section.contentText)
            guard !body.isEmpty else { continue }
            let heading = section.heading.map { "\($0). " } ?? ""
            for piece in windows(Array((chunkHeader + heading + body).utf16)) {
                guard chunks.count < maxChunks else { break }
                chunks.append(piece)
            }
        }
        return chunks
    }

    private static func buildContextPrefix(framework: String?, title: String?, roleHeading: String?) -> String? {
        let fw = framework.map(DocumentPlainText.trim) ?? ""
        let t = title.map(DocumentPlainText.trim) ?? ""
        let role = roleHeading.map(DocumentPlainText.trim) ?? ""
        if fw.isEmpty && t.isEmpty { return nil }
        var base: String
        if !fw.isEmpty, !t.isEmpty, fw.lowercased() != t.lowercased() {
            base = "\(fw) — \(t)"
        } else {
            base = !t.isEmpty ? t : fw
        }
        if !role.isEmpty { base += " (\(role))" }
        return base
    }

    /// `slidingWindow(text, 880, 160)` over UTF-16 code units.
    private static func windows(_ units: [UInt16]) -> [String] {
        if units.count <= windowChars { return [string(units[...])] }
        let step = max(1, windowChars - overlapChars)
        var out: [String] = []
        var start = 0
        while start < units.count {
            out.append(string(units[start ..< min(start + windowChars, units.count)]))
            if start + windowChars >= units.count { break }
            start += step
        }
        return out
    }

    private static func prefix(_ units: [UInt16], _ limit: Int) -> String {
        string(units[..<min(limit, units.count)])
    }

    private static func string(_ units: ArraySlice<UInt16>) -> String {
        String(decoding: units, as: UTF16.self)
    }
}
