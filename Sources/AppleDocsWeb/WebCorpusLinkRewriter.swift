import AppleDocsCore
import Foundation

/// Maps outbound Apple, Swift, Swift Evolution, Swift Book, HIG, WWDC, Apple Archive, DocC, and
/// indexed Swift Package URLs to candidate corpus document keys so pages inter-link cleanly inside
/// `/docs/<key>/` while leaving only explicit "Open on …" links (and unindexed third-party URLs)
/// directed outwards.
enum WebCorpusLinkRewriter {
    struct CandidateLookup {
        /// Exact lowercased keys to check in `documents` (`WHERE lower(key) IN (...)`).
        let exactKeys: [String]
        /// Optional `(framework, lowerPrefix)` for legacy numeric-ID Apple URLs like
        /// `uikit/uiview/1622418-animate` -> `uikit/uiview/animate(%`.
        let legacyNumericPrefix: (framework: String, prefix: String)?
    }

    /// Strips `#fragment` and `?query` from a URL string, returning `(base, fragmentIncludingHash)`.
    static func splitBaseAndFragment(_ raw: String) -> (base: String, fragment: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fragment: String
        let withoutFragment: Substring
        if let hash = trimmed.firstIndex(of: "#") {
            withoutFragment = trimmed[..<hash]
            fragment = String(trimmed[hash...])
        } else {
            withoutFragment = Substring(trimmed)
            fragment = ""
        }
        let base =
            withoutFragment.firstIndex(of: "?").map { String(withoutFragment[..<$0]) }
            ?? String(withoutFragment)
        return (trimTrailingSlashes(base), fragment)
    }

    /// Produces candidate corpus keys for `rawURL` (resolved against `sourceURL` / `documentKey` if
    /// relative). Returns `nil` for URLs that cannot correspond to any indexed corpus document.
    static func candidates(
        for rawURL: String,
        sourceURL: String?,
        documentKey: String?
    ) -> CandidateLookup? {
        let (base, fragment) = splitBaseAndFragment(rawURL)
        guard !base.isEmpty else { return nil }
        let lower = base.lowercased()

        if lower.hasPrefix("doc://") { return docCCandidates(lowerBase: lower) }
        if lower.hasPrefix("/documentation/") {
            return appleDocCandidates(tail: String(lower.dropFirst("/documentation/".count)))
        }
        if lower.hasPrefix("/design/human-interface-guidelines") {
            let tail = trimTrailingSlashes(String(lower.dropFirst(1)))
            return CandidateLookup(exactKeys: [tail, "design/human-interface-guidelines"], legacyNumericPrefix: nil)
        }
        if !lower.hasPrefix("https://"), !lower.hasPrefix("http://") {
            guard !lower.hasPrefix("/"), !lower.hasPrefix("#"), !lower.hasPrefix("mailto:") else { return nil }
            guard let expanded = resolveRelative(base: base, sourceURL: sourceURL, documentKey: documentKey) else {
                return nil
            }
            return candidates(for: expanded, sourceURL: nil, documentKey: documentKey)
        }

        guard let parsed = URL(string: base), let host = parsed.host?.lowercased() else { return nil }
        let path = trimTrailingSlashes(parsed.path.lowercased())

        switch host {
            case "developer.apple.com": return developerAppleCandidates(path: path, fragment: fragment)
            case "docs.swift.org": return docsSwiftCandidates(path: path)
            case "swift.org", "www.swift.org": return swiftOrgCandidates(path: path)
            case "github.com", "www.github.com": return githubCandidates(path: path)
            default: return nil
        }
    }

    static func resolveRelative(base: String, sourceURL: String?, documentKey: String?) -> String? {
        if base.hasSuffix(".md"), !base.contains("/"),
            let docKey = documentKey, docKey.hasPrefix("swift-evolution/")
        {
            return "https://github.com/swiftlang/swift-evolution/blob/main/proposals/\(base)"
        }
        if let sourceURL, let baseURL = URL(string: sourceURL),
            let resolved = URL(string: base, relativeTo: baseURL)?.absoluteURL
        {
            return resolved.absoluteString
        }
        if let docKey = documentKey, docKey.hasPrefix("apple-archive/") {
            let tail = String(docKey.dropFirst("apple-archive/".count))
            if let baseURL = URL(string: "https://developer.apple.com/library/archive/\(tail)"),
                let resolved = URL(string: base, relativeTo: baseURL)?.absoluteURL
            {
                return resolved.absoluteString
            }
        }
        return nil
    }

    static func trimTrailingSlashes(_ s: String) -> String {
        var out = Substring(s)
        while out.count > 1, out.hasSuffix("/") { out = out.dropLast() }
        return String(out)
    }

    static func unique(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0).inserted }
    }
}
