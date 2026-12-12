import AppleDocsCore
import AppleDocsStorage
import Foundation
import ProjectModel
import SourceCorpus

extension ExtensionManager {
    public static func syncProject(
        at path: String,
        explicitOutputDatabase: String? = nil,
        explicitID: ExtensionID? = nil,
        includeDependencies: Bool? = nil,
        includeInternal: Bool? = nil,
        doccArchivePath: String? = nil,
        writeConfig: Bool = false
    ) throws(ExtensionError) -> ExtensionSyncReport {
        let canonical = SourcePath.canonical(path)
        let root = ProjectLayout.discover(paths: [canonical])?.root ?? canonical
        let configPath = URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(ProjectExtensionConfig.fileName)
            .path

        var config = loadProjectConfig(at: configPath)
        let dirName = URL(fileURLWithPath: root).lastPathComponent
        let resolvedID = explicitID ?? (config.id.flatMap { try? ExtensionID($0) }) ?? ExtensionID.sanitize(dirName)
        let resolvedDeps = includeDependencies ?? config.includeDependencies
        let resolvedInternal = includeInternal ?? config.includeInternal
        let resolvedDocC =
            doccArchivePath
            ?? config.doccArchive.map {
                URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: root, isDirectory: true)).path
            }

        let dbPath: String
        if let explicitOutputDatabase {
            dbPath = explicitOutputDatabase
        } else {
            try ensureProjectGitIgnore(projectRoot: root)
            let dbRel =
                config.databasePath
                ?? "\(ProjectExtensionConfig.cacheDirectoryName)/\(ProjectExtensionConfig.defaultDatabaseFileName)"
            dbPath = URL(fileURLWithPath: dbRel, relativeTo: URL(fileURLWithPath: root, isDirectory: true)).path
        }

        if writeConfig {
            config.id = resolvedID.rawValue
            config.displayName = config.displayName ?? dirName
            config.includeDependencies = resolvedDeps
            config.includeInternal = resolvedInternal
            try writeProjectConfig(config, to: configPath)
        }

        return try ProjectExtensionIndexer.sync(
            projectRoot: root,
            databasePath: dbPath,
            options: .init(
                id: resolvedID,
                displayName: config.displayName ?? dirName,
                includeDependencies: resolvedDeps,
                includeInternal: resolvedInternal,
                doccArchivePath: resolvedDocC
            )
        )
    }

    public static func installGlobal(
        sourcePath: String,
        name: String? = nil,
        dataDirectory: String,
        includeDependencies: Bool = false,
        includeInternal: Bool = false
    ) throws(ExtensionError) -> ExtensionDescriptor {
        let canonical = SourcePath.canonical(sourcePath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir) else {
            throw .sourceNotFound(canonical)
        }

        let stem = URL(fileURLWithPath: canonical).deletingPathExtension().lastPathComponent
        let id = try name.map(ExtensionID.init) ?? ExtensionID.sanitize(stem)
        let displayName = name ?? stem
        let extDir = extensionsDirectory(dataDirectory: dataDirectory)
        let targetDB = URL(fileURLWithPath: extDir, isDirectory: true).appendingPathComponent("\(id.rawValue).db").path
        do {
            try FileManager.default.createDirectory(atPath: extDir, withIntermediateDirectories: true)
        } catch {
            throw .ioFailed("Failed to create \(extDir): \(error)")
        }

        let syncOpts = ProjectExtensionIndexer.Options(
            id: id,
            displayName: displayName,
            includeDependencies: includeDependencies,
            includeInternal: includeInternal
        )
        let docCount = try materializeExtensionDatabase(
            source: canonical,
            isDirectory: isDir.boolValue,
            targetDB: targetDB,
            options: syncOpts
        )

        var registry = loadRegistry(dataDirectory: dataDirectory)
        let descriptor = ExtensionDescriptor(
            id: id,
            displayName: displayName,
            databasePath: targetDB,
            sourcePath: canonical,
            scope: .global,
            enabled: true,
            includeDependencies: includeDependencies,
            includeInternal: includeInternal,
            documentCount: docCount
        )
        registry.extensions.removeAll { $0.id == id }
        registry.extensions.append(descriptor)
        registry.extensions.sort { $0.id.rawValue < $1.id.rawValue }
        try saveRegistry(registry, dataDirectory: dataDirectory)
        return descriptor
    }

    public static func setEnabled(
        id: ExtensionID,
        enabled: Bool,
        dataDirectory: String
    ) throws(ExtensionError) -> ExtensionDescriptor {
        var registry = loadRegistry(dataDirectory: dataDirectory)
        guard let idx = registry.extensions.firstIndex(where: { $0.id == id }) else {
            throw .notFound(id.rawValue)
        }
        registry.extensions[idx].enabled = enabled
        let updated = registry.extensions[idx]
        try saveRegistry(registry, dataDirectory: dataDirectory)
        return updated
    }

    public static func removeGlobal(id: ExtensionID, dataDirectory: String) throws(ExtensionError) {
        var registry = loadRegistry(dataDirectory: dataDirectory)
        guard let idx = registry.extensions.firstIndex(where: { $0.id == id }) else {
            throw .notFound(id.rawValue)
        }
        let target = registry.extensions.remove(at: idx)
        try? FileManager.default.removeItem(atPath: target.databasePath)
        try saveRegistry(registry, dataDirectory: dataDirectory)
    }

    private static func materializeExtensionDatabase(
        source: String,
        isDirectory: Bool,
        targetDB: String,
        options: ProjectExtensionIndexer.Options
    ) throws(ExtensionError) -> Int {
        if !isDirectory, source.hasSuffix(".db") {
            return try installPrebuiltDB(from: source, to: targetDB)
        }
        if isDirectory, source.hasSuffix(".doccarchive") {
            return try installDocCArchive(from: source, to: targetDB)
        }
        if isDirectory {
            let report = try ProjectExtensionIndexer.sync(
                projectRoot: source,
                databasePath: targetDB,
                options: options
            )
            return report.totalDocuments
        }
        throw .invalidDatabase("Unsupported extension source '\(source)' (expected directory, .doccarchive, or .db).")
    }

    private static func installPrebuiltDB(from source: String, to targetDB: String) throws(ExtensionError) -> Int {
        let count = validateDatabase(at: source)
        guard count >= 0 else { throw .invalidDatabase("\(source) is not a valid apple-docs v1 database") }
        do {
            if FileManager.default.fileExists(atPath: targetDB) {
                try FileManager.default.removeItem(atPath: targetDB)
            }
            try FileManager.default.copyItem(atPath: source, toPath: targetDB)
            return count
        } catch {
            throw .ioFailed("Failed to copy \(source) to \(targetDB): \(error)")
        }
    }

    private static func installDocCArchive(from source: String, to targetDB: String) throws(ExtensionError) -> Int {
        let store: CorpusStore
        do {
            try? FileManager.default.removeItem(atPath: targetDB)
            store = try CorpusStore(path: targetDB, options: .readWrite)
        } catch {
            throw .databaseError("\(error)")
        }
        defer { store.close() }
        let imported = try DocCArchiveImporter.importArchive(at: source, into: store)
        for slug in imported.rootSlugs {
            do {
                let row = try store.connection.queryOne(
                    "SELECT COUNT(*) FROM crawl_state WHERE root_slug = ? AND status = 'done'",
                    bindings: [.text(slug)]
                )
                let cnt = Int((try row?.integer(at: 0)) ?? 0)
                try store.upsertRoot(
                    CorpusRootRecord(
                        slug: slug,
                        displayName: slug,
                        kind: "package",
                        sourceType: .externalDocC,
                        seedPath: slug,
                        pageCount: cnt,
                        status: "active"
                    )
                )
            } catch {
                throw .databaseError("\(error)")
            }
        }
        return imported.documents
    }

    private static func writeProjectConfig(_ config: ProjectExtensionConfig, to path: String) throws(ExtensionError) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw .ioFailed("Failed to write \(path): \(error)")
        }
    }
}
