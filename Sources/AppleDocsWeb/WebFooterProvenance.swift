import AppleDocsCore
import AppleDocsStorage
import Foundation

/// Build and corpus provenance rendered in the site footer (`Built on … · Snapshot … · Commit …`).
public struct WebFooterProvenance: Hashable, Sendable {
    /// ISO build date (`YYYY-MM-DD`, UTC).
    public let buildDate: String?
    /// Release snapshot tag (e.g. `snapshot-20261206`), linking to GitHub Releases.
    public let snapshotTag: String?
    /// macOS version that extracted the snapshot (e.g. `26.4` or `27.0.1`).
    public let buildMacos: String?
    /// Short git commit SHA (7 hex chars) of the serving `apple-docs` binary.
    public let commitHash: String?

    public init(
        buildDate: String? = nil,
        snapshotTag: String? = nil,
        buildMacos: String? = nil,
        commitHash: String? = nil
    ) {
        self.buildDate = Self.cleanToken(buildDate, maxLength: 32)
        self.snapshotTag = Self.cleanToken(snapshotTag, maxLength: 64)
        self.buildMacos = Self.cleanToken(buildMacos, maxLength: 32)
        self.commitHash = Self.shortSHA(commitHash)
    }

    /// Resolves provenance from explicit overrides, environment variables (`APPLE_DOCS_SNAPSHOT`,
    /// `APPLE_DOCS_COMMIT`, `APPLE_DOCS_BUILD_DATE`, `APPLE_DOCS_BUILD_MACOS`), SQLite
    /// `snapshot_meta`, sibling `<dbDir>/state/{applied-snapshot,apple-docs-sha}` files (used by
    /// `autoroll-swift.sh`), DB mtime, and host OS version.
    public static func resolve(
        databasePath: String,
        overrides: WebFooterProvenance = WebFooterProvenance(),
        environment: [String: String]? = nil
    ) -> Self {
        let env = environment ?? ProcessInfo.processInfo.environment
        let meta = readSnapshotMeta(databasePath: databasePath)
        let dbURL = URL(fileURLWithPath: databasePath)
        let stateDir = dbURL.deletingLastPathComponent().appendingPathComponent("state", isDirectory: true)

        let snapshotTag =
            overrides.snapshotTag
            ?? cleanToken(env["APPLE_DOCS_SNAPSHOT"], maxLength: 64)
            ?? cleanToken(meta["snapshot_tag"] ?? meta["tag"] ?? meta["release_tag"], maxLength: 64)
            ?? readStateFile(stateDir.appendingPathComponent("applied-snapshot"), maxLength: 64)

        let commitHash =
            overrides.commitHash
            ?? shortSHA(env["APPLE_DOCS_COMMIT"])
            ?? shortSHA(meta["commit_hash"] ?? meta["commit"])
            ?? shortSHA(readStateFile(stateDir.appendingPathComponent("apple-docs-sha"), maxLength: 64))

        let buildDate =
            overrides.buildDate
            ?? cleanToken(env["APPLE_DOCS_BUILD_DATE"], maxLength: 32)
            ?? cleanDatePrefix(meta["built_at"] ?? meta["build_date"] ?? meta["created_at"])
            ?? dateFromSnapshotTag(snapshotTag)
            ?? fileModificationDateUTC(atPath: databasePath)
            ?? todayUTC()

        let buildMacos =
            overrides.buildMacos
            ?? cleanToken(env["APPLE_DOCS_BUILD_MACOS"], maxLength: 32)
            ?? cleanToken(meta["build_macos"] ?? meta["macos_version"], maxLength: 32)
            ?? currentMacOSVersion()

        return WebFooterProvenance(
            buildDate: buildDate,
            snapshotTag: snapshotTag,
            buildMacos: buildMacos,
            commitHash: commitHash
        )
    }

    /// Renders the inner `<p>` content of `<footer class="site-footer">` matching the original
    /// `templates.js` markup (`Built on … · Snapshot … · Commit … · by @g-cqd · …`).
    func renderFooterParagraphHTML() -> String {
        var parts: [String] = []
        if let buildDate {
            parts.append("Built on \(WebHTMLRenderer.escapeHTML(buildDate))")
        }
        if let snapshotTag {
            let escapedTag = WebHTMLRenderer.escapeHTML(snapshotTag)
            let macosSuffix = buildMacos.map { " (macOS \(WebHTMLRenderer.escapeHTML($0)))" } ?? ""
            parts.append(
                "<span class=\"footer-snapshot\">Snapshot <a href=\"https://github.com/g-cqd/apple-docs/releases/tag/\(escapedTag)\" rel=\"noopener noreferrer\"><code>\(escapedTag)</code></a>\(macosSuffix)</span>"
            )
        }
        if let commitHash {
            let escapedSHA = WebHTMLRenderer.escapeHTML(commitHash)
            parts.append(
                "<span class=\"footer-commit\">Commit <a href=\"https://github.com/g-cqd/apple-docs/commit/\(escapedSHA)\" rel=\"noopener noreferrer\"><code>\(escapedSHA)</code></a></span>"
            )
        }
        let author =
            parts.isEmpty
            ? "Built by <a href=\"https://github.com/g-cqd\" rel=\"noopener noreferrer\">@g-cqd</a>"
            : "by <a href=\"https://github.com/g-cqd\" rel=\"noopener noreferrer\">@g-cqd</a>"
        parts.append(author)
        parts.append(
            "based on <a href=\"https://developer.apple.com\" rel=\"noopener noreferrer\">Apple Developer Documentation</a>"
        )
        parts.append("<a href=\"/orphans\">Unlinked Pages</a>")
        parts.append("<a href=\"/llms.txt\">llms.txt</a>")
        parts.append("<a href=\"/.well-known/mcp/server-card.json\">MCP</a>")
        parts.append("<a href=\"/.well-known/agent-skills/index.json\">Agent Skills</a>")
        return parts.joined(separator: " &middot; ")
    }

    private static func readSnapshotMeta(databasePath: String) -> [String: String] {
        guard let conn = try? SQLiteConnection(path: databasePath, options: .readOnly) else { return [:] }
        defer { conn.close() }
        let rows = (try? conn.query("SELECT key, value FROM snapshot_meta WHERE typeof(value) = 'text'")) ?? []
        var out: [String: String] = [:]
        for row in rows {
            if let k = try? row.text(at: 0), let v = try? row.text(at: 1) {
                out[k] = v
            }
        }
        return out
    }

    private static func readStateFile(_ url: URL, maxLength: Int) -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return cleanToken(raw, maxLength: maxLength)
    }

    private static func cleanToken(_ raw: String?, maxLength: Int) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength else { return nil }
        guard
            trimmed.unicodeScalars.allSatisfy({
                ("a" ... "z").contains($0) || ("A" ... "Z").contains($0) || ("0" ... "9").contains($0)
                    || $0 == "-" || $0 == "_" || $0 == "."
            })
        else { return nil }
        return trimmed
    }

    private static func shortSHA(_ raw: String?) -> String? {
        guard let cleaned = cleanToken(raw, maxLength: 64) else { return nil }
        let lower = cleaned.lowercased()
        guard lower.count >= 7,
            lower.unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) || ("a" ... "f").contains($0) })
        else { return nil }
        return String(lower.prefix(7))
    }

    private static func cleanDatePrefix(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        return cleanToken(String(trimmed.prefix(10)), maxLength: 10)
    }

    private static func dateFromSnapshotTag(_ tag: String?) -> String? {
        guard let tag, tag.hasPrefix("snapshot-") else { return nil }
        let digits = String(tag.dropFirst("snapshot-".count).prefix(8))
        guard digits.count == 8, digits.allSatisfy(\.isNumber) else { return nil }
        let y = digits.prefix(4)
        let m = digits.dropFirst(4).prefix(2)
        let d = digits.dropFirst(6).prefix(2)
        return "\(y)-\(m)-\(d)"
    }

    private static func fileModificationDateUTC(atPath path: String) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
            let date = attrs[.modificationDate] as? Date
        else { return nil }
        return formatUTCDate(date)
    }

    private static func todayUTC() -> String {
        formatUTCDate(Date())
    }

    private static func formatUTCDate(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return "" }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func currentMacOSVersion() -> String? {
        #if os(macOS)
            let v = ProcessInfo.processInfo.operatingSystemVersion
            guard v.majorVersion > 0 else { return nil }
            if v.patchVersion > 0 {
                return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            }
            return "\(v.majorVersion).\(v.minorVersion)"
        #else
            return nil
        #endif
    }
}
