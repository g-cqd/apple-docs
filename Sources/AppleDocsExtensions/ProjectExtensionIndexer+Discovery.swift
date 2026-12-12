import AppleDocsContent
import AppleDocsCore
import Foundation
import ProjectModel
import SourceCorpus

extension ProjectExtensionIndexer {
    static func discoverCandidates(projectRoot: String, options: Options) -> [CandidateFile] {
        var out: [CandidateFile] = []
        collectPackageFiles(
            packageRoot: projectRoot,
            rootSlug: options.id.rawValue,
            displayName: options.displayName,
            relPrefix: "",
            into: &out
        )
        guard options.includeDependencies else { return out }
        for depRoot in discoverDependencyRoots(projectRoot: projectRoot) {
            let depName = URL(fileURLWithPath: depRoot).lastPathComponent
            let depSlug = ExtensionID.sanitize(depName).rawValue
            collectPackageFiles(
                packageRoot: depRoot,
                rootSlug: depSlug,
                displayName: depName,
                relPrefix: "deps/\(depSlug)/",
                into: &out
            )
        }
        return out
    }

    private static func discoverDependencyRoots(projectRoot: String) -> [String] {
        var candidates: [String] = []
        let manifestPath = URL(fileURLWithPath: projectRoot).appendingPathComponent("Package.swift").path
        if let bytes = try? BoundedFileReader.read(path: manifestPath, cap: 2 << 20),
            let locals = PackageManifestReader.localDependencies(String(decoding: bytes, as: UTF8.self))
        {
            let base = URL(fileURLWithPath: projectRoot, isDirectory: true)
            candidates.append(
                contentsOf: locals.map { SourcePath.canonical(URL(fileURLWithPath: $0, relativeTo: base).path) }
            )
        }
        let checkouts = URL(fileURLWithPath: projectRoot, isDirectory: true)
            .appendingPathComponent(".build/checkouts", isDirectory: true)
            .path
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: checkouts) {
            for entry in entries.sorted() where !entry.hasPrefix(".") {
                candidates.append(
                    SourcePath.canonical(URL(fileURLWithPath: checkouts).appendingPathComponent(entry).path)
                )
            }
        }
        var seen: Set<String> = [projectRoot]
        return candidates.filter { seen.insert($0).inserted }
    }

    private static func collectPackageFiles(
        packageRoot: String,
        rootSlug: String,
        displayName: String,
        relPrefix: String,
        into out: inout [CandidateFile]
    ) {
        let prefix = packageRoot.hasSuffix("/") ? packageRoot : packageRoot + "/"
        let excludedDirs: Set<String> = [
            ".git", ".build", ".swiftpm", ".apple-docs", "Tests", "Benchmarks", "Benchmarking",
            "Vendor", "node_modules", "DerivedData", "Pods", "Carthage"
        ]
        let files = SourceDiscovery.files(
            under: packageRoot,
            isExcluded: { path in
                guard path.hasPrefix(prefix) else { return false }
                let rel = String(path.dropFirst(prefix.count))
                return rel.split(separator: "/").contains { excludedDirs.contains(String($0)) }
            },
            where: { path in
                path.hasSuffix(".swift") || path.hasSuffix(".md")
            }
        )

        for file in files where file.hasPrefix(prefix) {
            let rel = String(file.dropFirst(prefix.count))
            if rel == "Package.swift" { continue }
            if rel.hasSuffix(".swift") {
                let info = resolveModule(relativePath: rel, fallbackSlug: rootSlug, fallbackName: displayName)
                out.append(
                    CandidateFile(
                        absolutePath: file,
                        relativeKey: relPrefix + rel,
                        kind: .swift(moduleSlug: info.slug, moduleDisplayName: info.name)
                    )
                )
            } else if rel.hasSuffix(".md") {
                let keyPath = markdownKeyPath(relativePath: rel, rootSlug: rootSlug)
                out.append(
                    CandidateFile(
                        absolutePath: file,
                        relativeKey: relPrefix + rel,
                        kind: .markdown(rootSlug: rootSlug, displayName: displayName, keyPath: keyPath)
                    )
                )
            }
        }
    }

    private static func resolveModule(
        relativePath: String,
        fallbackSlug: String,
        fallbackName: String
    ) -> (slug: String, name: String) {
        let comps = relativePath.split(separator: "/").map(String.init)
        if comps.count >= 2, comps[0] == "Sources" {
            return (ExtensionID.sanitize(comps[1]).rawValue, comps[1])
        }
        return (fallbackSlug, fallbackName)
    }

    private static func markdownKeyPath(relativePath: String, rootSlug: String) -> String {
        var stripped = relativePath
        if stripped.hasSuffix(".md") { stripped.removeLast(3) }
        let comps = stripped.split(separator: "/")
            .map { ExtensionID.sanitize(String($0)).rawValue }
            .filter { !$0.isEmpty }
        if comps.isEmpty { return "\(rootSlug)/overview" }
        if comps.count == 1, comps[0] == "readme" { return "\(rootSlug)/readme" }
        return ([rootSlug] + comps).joined(separator: "/")
    }

    static func convertCandidate(
        _ candidate: CandidateFile,
        bytes: [UInt8],
        includeInternal: Bool
    ) -> [ConvertedDocument] {
        switch candidate.kind {
            case .markdown(_, let displayName, let keyPath):
                guard let key = try? DocumentKey(keyPath) else { return [] }
                let stem = URL(fileURLWithPath: candidate.absolutePath).deletingPathExtension().lastPathComponent
                let converted = MarkdownDocumentConverter.convert(
                    markdown: bytes,
                    key: key,
                    sourceType: .packages,
                    fallbackTitle: stem == "README" ? displayName : stem
                )
                return [converted]
            case .swift(let moduleSlug, let moduleDisplayName):
                return SwiftSymbolIndexer.index(
                    source: String(decoding: bytes, as: UTF8.self),
                    relativePath: candidate.relativeKey,
                    moduleSlug: moduleSlug,
                    moduleDisplayName: moduleDisplayName,
                    includeInternal: includeInternal
                )
        }
    }
}
