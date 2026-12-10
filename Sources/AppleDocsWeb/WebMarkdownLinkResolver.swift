import AppleDocsCore
import Foundation

/// Resolves Markdown link destinations safely for web rendering:
/// - Rewrites corpus-verified Apple, Swift, HIG, WWDC, Swift Evolution, Swift Book, Apple Archive,
///   DocC, and Swift Package URLs to internal `/docs/<key>/[#fragment]` links.
/// - Keeps safe `https://`, `http://`, `mailto:`, `/`, and `#` targets.
/// - Rejects `javascript:`, `vbscript:`, `data:`, and other unsafe schemes.
enum WebMarkdownLinkResolver {
    static func resolve(_ raw: String, context: WebMarkdownBlockRenderer.Context) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let internalLink = rewriteIfVerified(trimmed, map: context.rewrittenLinks) {
            return internalLink
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("/documentation/") || lower.hasPrefix("/design/human-interface-guidelines") {
            return "https://developer.apple.com\(trimmed)"
        }
        if isDirectSafeScheme(lower) {
            return trimmed
        }
        if let colon = lower.firstIndex(of: ":"), !lower[..<colon].contains("/") {
            return nil
        }
        return resolveRelativeOrKey(trimmed, context: context)
    }

    private static func rewriteIfVerified(_ url: String, map: [String: String]) -> String? {
        let (base, fragment) = WebCorpusLinkRewriter.splitBaseAndFragment(url)
        guard let internalHref = map[base] else { return nil }
        return internalHref + fragment
    }

    private static func isDirectSafeScheme(_ lower: String) -> Bool {
        lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:")
            || lower.hasPrefix("/") || lower.hasPrefix("#")
    }

    private static func resolveRelativeOrKey(
        _ trimmed: String,
        context: WebMarkdownBlockRenderer.Context
    ) -> String? {
        let (base, fragment) = WebCorpusLinkRewriter.splitBaseAndFragment(trimmed)
        if let expanded = WebCorpusLinkRewriter.resolveRelative(
            base: base,
            sourceURL: context.sourceURL,
            documentKey: context.documentKey
        ) {
            if let internalLink = rewriteIfVerified(expanded, map: context.rewrittenLinks) {
                return internalLink + fragment
            }
            return expanded + fragment
        }
        if !trimmed.contains(".."), !trimmed.contains(".html"),
            let key = try? DocumentKey(trimmed)
        {
            return WebDocPath.href(key.rawValue)
        }
        return nil
    }
}
