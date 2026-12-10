import AemiHTML
public import AppleDocsCore

/// Converts Apple HTML documentation pages (WWDC transcripts, App Store Review Guidelines,
/// Apple Archive guides) into normalized ``DocumentRecord`` + ``DocumentSectionRecord`` values
/// using `g-cqd/AemiHTML`'s WHATWG HTML5 arena parser and hidden-content-stripping `HTMLExtractor`.
public enum HTMLDocumentConverter: Sendable {
    /// Result of converting an HTML page into a normalized corpus document and ordered sections.
    public struct ConvertedPage: Hashable, Sendable {
        public let document: DocumentRecord
        public let sections: [DocumentSectionRecord]
    }

    /// Parses raw UTF-8 `html` bytes and builds a ``DocumentRecord`` + section list under `key`.
    public static func convert(
        html: [UInt8],
        key: DocumentKey,
        sourceType: SourceKind,
        fallbackTitle: String,
        url: String? = nil,
        fallsBackToTextDensity: Bool = true
    ) -> ConvertedPage {
        var options = HTMLExtractOptions()
        options.format = .markdown
        options.splitsSections = true
        options.dropsHiddenContent = true
        options.fallsBackToTextDensity = fallsBackToTextDensity

        let extracted = HTMLExtractor.extract(html, options: options)
        let title = (extracted.title?.isEmpty == false) ? (extracted.title ?? fallbackTitle) : fallbackTitle
        let sections = extracted.sections.enumerated()
            .map { index, section in
                DocumentSectionRecord(
                    sectionKind: index == 0 && section.heading == nil ? "overview" : "discussion",
                    heading: section.heading,
                    contentText: section.content,
                    sortOrder: index
                )
            }
        let resolvedAbstract =
            MarkdownSanitizer.extractPlainAbstract(extracted.description)
            ?? firstSectionAbstract(from: extracted.sections.map(\.content), excludingTitle: title)
        let document = ConvertedDocument.makeRecord(
            key: key,
            sourceType: sourceType,
            title: title,
            url: url,
            abstractText: resolvedAbstract,
            headings: extracted.sections.compactMap(\.heading)
        )
        return ConvertedPage(document: document, sections: sections)
    }

    private static func firstSectionAbstract(
        from contents: [String],
        excludingTitle title: String
    ) -> String? {
        for content in contents {
            for para in content.split(separator: "\n") {
                let raw = String(para.drop(while: \.isWhitespace))
                guard !raw.isEmpty, !raw.hasPrefix("#") else { continue }
                if let clean = MarkdownSanitizer.extractPlainAbstract(raw), clean != title {
                    return clean
                }
            }
        }
        return nil
    }
}
