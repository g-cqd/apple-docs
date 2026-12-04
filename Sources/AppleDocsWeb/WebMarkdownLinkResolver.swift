import AppleDocsCore
import Foundation

/// Resolves Markdown link destinations safely for web rendering:
/// - Keeps safe `https://`, `http://`, `mailto:`, `/`, and `#` targets.
/// - Rejects `javascript:`, `vbscript:`, `data:`, and other unsafe schemes.
/// - Resolves relative `.html` / `.md` / `../...` links (e.g. Apple Archive `../Articles/Drawing.html` or
///   Swift Evolution `0391-package-registry-publish.md`) against the document's `sourceURL` or canonical key.
enum WebMarkdownLinkResolver {
    static func resolve(_ raw: String, context: WebMarkdownBlockRenderer.Context) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:")
            || lower.hasPrefix("/") || lower.hasPrefix("#")
        {
            return trimmed
        }
        // Reject explicit dangerous schemes (`javascript:`, `data:`, `vbscript:`, etc.)
        if let colon = lower.firstIndex(of: ":"), !lower[..<colon].contains("/") {
            return nil
        }
        // Resolve relative URLs (`../Articles/Drawing.html`, `0391-foo.md`) against upstream sourceURL when available.
        if let sourceURL = context.sourceURL,
            let base = URL(string: sourceURL),
            let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL,
            let scheme = resolved.scheme?.lowercased(),
            scheme == "https" || scheme == "http"
        {
            return resolved.absoluteString
        }
        // Relative Swift Evolution proposal file links (`0391-package-registry-publish.md`) -> local corpus page
        if trimmed.hasSuffix(".md"), !trimmed.contains("/"),
            let docKey = context.documentKey, docKey.hasPrefix("swift-evolution/")
        {
            let stem = String(trimmed.dropLast(3)).lowercased()
            if let key = try? DocumentKey("swift-evolution/\(stem)") {
                return WebDocPath.href(key.rawValue)
            }
        }
        // Apple Archive relative paths without sourceURL fallback -> developer.apple.com/library/archive/...
        if let docKey = context.documentKey, docKey.hasPrefix("apple-archive/") {
            let tail = String(docKey.dropFirst("apple-archive/".count))
            if let base = URL(string: "https://developer.apple.com/library/archive/\(tail)/"),
                let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL
            {
                return resolved.absoluteString
            }
        }
        // Bare canonical corpus key (e.g. `swiftui/view`)
        if !trimmed.contains(".."), !trimmed.contains(".html"),
            let key = try? DocumentKey(trimmed)
        {
            return WebDocPath.href(key.rawValue)
        }
        return nil
    }
}
