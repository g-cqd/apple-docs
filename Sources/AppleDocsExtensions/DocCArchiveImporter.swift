import AppleDocsContent
import AppleDocsCore
public import AppleDocsStorage
import Foundation
import SourceCorpus

/// Imports pre-built `.doccarchive` bundles (`data/documentation/**/*.json` & `data/tutorials/**/*.json`)
/// into an extension ``CorpusStore`` using ``DocCJSONConverter``.
public enum DocCArchiveImporter: Sendable {
    /// Imports all DocC JSON render nodes under `archivePath` into `store`, returning the number of
    /// documents written and the root slugs discovered.
    public static func importArchive(
        at archivePath: String,
        into store: CorpusStore
    ) throws(ExtensionError) -> (documents: Int, rootSlugs: Set<String>) {
        let dataRoot = URL(fileURLWithPath: archivePath, isDirectory: true)
            .appendingPathComponent("data", isDirectory: true)
            .path
        let fm = FileManager.default
        guard fm.fileExists(atPath: dataRoot) else {
            throw .sourceNotFound(dataRoot)
        }

        let jsonFiles = SourceDiscovery.files(under: dataRoot) { $0.hasSuffix(".json") }
        var written = 0
        var roots: Set<String> = []
        let prefix = dataRoot.hasSuffix("/") ? dataRoot : dataRoot + "/"

        for file in jsonFiles where file.hasPrefix(prefix) {
            var relative = String(file.dropFirst(prefix.count))
            guard relative.hasSuffix(".json") else { continue }
            relative.removeLast(5)
            if relative.hasPrefix("documentation/") {
                relative = String(relative.dropFirst("documentation/".count))
            } else if relative.hasPrefix("tutorials/") {
                relative = String(relative.dropFirst("tutorials/".count))
            }
            guard let key = try? DocumentKey(relative) else { continue }
            guard let bytes = try? BoundedFileReader.read(path: file, cap: 8 << 20) else { continue }
            guard let converted = try? DocCJSONConverter.convert(json: bytes, key: key, sourceType: .externalDocC)
            else {
                continue
            }
            do {
                let docID = try store.upsertDocument(converted.document)
                try store.replaceSections(
                    forDocumentID: docID,
                    sections: converted.sections,
                    document: converted.document
                )
                try store.connection.execute(
                    """
                    INSERT OR REPLACE INTO crawl_state (root_slug, path, status, depth)
                    VALUES (?, ?, 'done', ?)
                    """,
                    bindings: [
                        .text(key.rootSlug),
                        .text(key.rawValue),
                        .integer(Int64(converted.document.urlDepth))
                    ]
                )
            } catch {
                throw .databaseError("\(error)")
            }
            roots.insert(key.rootSlug)
            written += 1
        }
        return (written, roots)
    }
}
