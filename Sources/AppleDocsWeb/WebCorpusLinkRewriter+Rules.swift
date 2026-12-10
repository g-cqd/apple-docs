import Foundation

/// Per-host and scheme candidate-key extraction rules for ``WebCorpusLinkRewriter``.
extension WebCorpusLinkRewriter {
    static func developerAppleCandidates(path: String, fragment: String) -> CandidateLookup? {
        if path.hasPrefix("/documentation/") {
            return appleDocCandidates(tail: String(path.dropFirst("/documentation/".count)))
        }
        if path == "/design/human-interface-guidelines" || path.hasPrefix("/design/human-interface-guidelines/") {
            let key = String(path.dropFirst(1))
            var keys = [key]
            if key != "design/human-interface-guidelines" { keys.append(key.replacing("_", with: "-")) }
            return CandidateLookup(exactKeys: unique(keys), legacyNumericPrefix: nil)
        }
        if path.hasPrefix("/videos/play/") {
            let segs = path.dropFirst("/videos/play/".count).split(separator: "/").map(String.init)
            guard segs.count >= 2 else { return nil }
            return CandidateLookup(
                exactKeys: unique(["wwdc/\(segs[0])-\(segs[1])", "wwdc/\(segs[0])/\(segs[1])"]),
                legacyNumericPrefix: nil
            )
        }
        if path.hasPrefix("/library/archive/") {
            return archiveCandidates(tail: String(path.dropFirst("/library/archive/".count)))
        }
        if path == "/app-store/review/guidelines" || path.hasPrefix("/app-store/review/guidelines/") {
            var keys: [String] = []
            let sec = fragment.dropFirst().lowercased()
            if !sec.isEmpty, sec.allSatisfy({ $0.isNumber || $0 == "." }) {
                keys.append("app-store-review/\(sec)")
            }
            keys.append("app-store-review")
            return CandidateLookup(exactKeys: keys, legacyNumericPrefix: nil)
        }
        return nil
    }

    static func appleDocCandidates(tail: String) -> CandidateLookup? {
        let cleaned = trimTrailingSlashes(tail)
        guard !cleaned.isEmpty else { return nil }
        var keys = [cleaned]
        if cleaned.contains("_") { keys.append(cleaned.replacing("_", with: "-")) }
        if cleaned.hasPrefix("the-swift-programming-language/") {
            keys.append(
                contentsOf: swiftBookChapterKeys(String(cleaned.dropFirst("the-swift-programming-language/".count)))
            )
        }
        var numericPrefix: (String, String)?
        let parts = cleaned.split(separator: "/").map(String.init)
        if parts.count >= 2, let last = parts.last, let dash = last.firstIndex(of: "-") {
            let num = last[..<dash]
            let sym = String(last[last.index(after: dash)...])
            if !num.isEmpty, num.allSatisfy(\.isNumber), !sym.isEmpty {
                let parent = parts.dropLast().joined(separator: "/")
                keys.append("\(parent)/\(sym)")
                if sym.contains("_") { keys.append("\(parent)/\(sym.replacing("_", with: "-"))") }
                numericPrefix = (parts[0], "\(parent)/\(sym)(")
            }
        }
        return CandidateLookup(exactKeys: unique(keys), legacyNumericPrefix: numericPrefix)
    }

    static func docCCandidates(lowerBase: String) -> CandidateLookup? {
        if let docRange = lowerBase.range(of: "/documentation/") {
            return appleDocCandidates(tail: String(lowerBase[docRange.upperBound...]))
        }
        if let tutRange = lowerBase.range(of: "/tutorials/") {
            let tail = trimTrailingSlashes(String(lowerBase[tutRange.upperBound...]))
            return tail.isEmpty ? nil : CandidateLookup(exactKeys: [tail], legacyNumericPrefix: nil)
        }
        return nil
    }

    static func archiveCandidates(tail: String) -> CandidateLookup? {
        let cleaned = trimTrailingSlashes(tail)
        guard !cleaned.isEmpty else { return nil }
        var keys = ["apple-archive/\(cleaned)"]
        if cleaned.hasSuffix(".html") {
            let stem = String(cleaned.dropLast(5))
            keys.append("apple-archive/\(stem)")
            if stem.hasSuffix("/index") { keys.append("apple-archive/\(stem.dropLast(6))") }
            let segs = stem.split(separator: "/")
            if segs.count >= 2, segs.last == segs[segs.count - 2] {
                keys.append("apple-archive/\(segs.dropLast().joined(separator: "/"))")
            }
        } else {
            keys.append("apple-archive/\(cleaned).html")
        }
        return CandidateLookup(exactKeys: unique(keys), legacyNumericPrefix: nil)
    }

    static func docsSwiftCandidates(path: String) -> CandidateLookup? {
        if path.hasPrefix("/swift-book/documentation/the-swift-programming-language/") {
            let slug = String(path.dropFirst("/swift-book/documentation/the-swift-programming-language/".count))
            return CandidateLookup(exactKeys: swiftBookChapterKeys(slug), legacyNumericPrefix: nil)
        }
        if path.hasPrefix("/swift-book/") {
            var tail = String(path.dropFirst("/swift-book/".count))
            if tail.hasSuffix(".html") { tail = String(tail.dropLast(5)) }
            return CandidateLookup(
                exactKeys: unique(["swift-book/\(tail)"] + swiftBookChapterKeys(tail)),
                legacyNumericPrefix: nil
            )
        }
        return nil
    }

    static func swiftBookChapterKeys(_ rawSlug: String) -> [String] {
        let slug = trimTrailingSlashes(rawSlug).replacing(".html", with: "")
        guard !slug.isEmpty else { return [] }
        let last = slug.split(separator: "/").last.map(String.init) ?? slug
        return unique([
            "swift-book/\(slug)",
            "swift-book/languageguide/\(last)",
            "swift-book/referencemanual/\(last)",
            "swift-book/guidedtour/\(last)"
        ])
    }

    static func swiftOrgCandidates(path: String) -> CandidateLookup? {
        let tail = trimTrailingSlashes(String(path.dropFirst(1)))
        guard !tail.isEmpty else { return nil }
        var keys = ["swift-org/\(tail)"]
        keys.append(tail.hasSuffix(".html") ? "swift-org/\(tail.dropLast(5))" : "swift-org/\(tail).html")
        return CandidateLookup(exactKeys: unique(keys), legacyNumericPrefix: nil)
    }

    static func githubCandidates(path: String) -> CandidateLookup? {
        let segs = path.split(separator: "/").map(String.init)
        guard segs.count >= 2 else { return nil }
        if segs[0] == "swiftlang" || segs[0] == "apple", segs[1] == "swift-evolution",
            segs.count >= 6, segs[2] == "blob" || segs[2] == "raw", segs[4] == "proposals"
        {
            let file = segs[5]
            let stem = file.hasSuffix(".md") ? String(file.dropLast(3)) : file
            return CandidateLookup(exactKeys: ["swift-evolution/\(stem)"], legacyNumericPrefix: nil)
        }
        if segs.count == 2 {
            return CandidateLookup(exactKeys: ["packages/\(segs[0])/\(segs[1])"], legacyNumericPrefix: nil)
        }
        return nil
    }
}
