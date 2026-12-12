import AppleDocsCore
import AppleDocsStorage
import Foundation
import ProjectModel
import SourceCorpus

/// Manages global (`~/.apple-docs/extensions/`) and project-local (`.apple-docs/project.db`)
/// documentation extensions, including `.gitignore` hygiene and discovery.
public enum ExtensionManager: Sendable {
    public static func extensionsDirectory(dataDirectory: String) -> String {
        URL(fileURLWithPath: dataDirectory, isDirectory: true)
            .appendingPathComponent("extensions", isDirectory: true)
            .path
    }

    public static func registryPath(dataDirectory: String) -> String {
        URL(fileURLWithPath: extensionsDirectory(dataDirectory: dataDirectory), isDirectory: true)
            .appendingPathComponent("registry.json")
            .path
    }

    public static func loadRegistry(dataDirectory: String) -> ExtensionRegistry {
        let path = registryPath(dataDirectory: dataDirectory)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let decoded = try? JSONDecoder().decode(ExtensionRegistry.self, from: data)
        else { return ExtensionRegistry() }
        return decoded
    }

    public static func saveRegistry(_ registry: ExtensionRegistry, dataDirectory: String) throws(ExtensionError) {
        let dir = extensionsDirectory(dataDirectory: dataDirectory)
        let path = registryPath(dataDirectory: dataDirectory)
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(registry).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw .ioFailed("Failed to save extension registry: \(error)")
        }
    }

    public static func ensureProjectGitIgnore(projectRoot: String) throws(ExtensionError) {
        let cacheDir = URL(fileURLWithPath: projectRoot, isDirectory: true)
            .appendingPathComponent(ProjectExtensionConfig.cacheDirectoryName, isDirectory: true)
        let ignoreFile = cacheDir.appendingPathComponent(".gitignore")
        do {
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: ignoreFile.path) {
                try "*\n!.gitignore\n".write(to: ignoreFile, atomically: true, encoding: .utf8)
            }
        } catch {
            throw .ioFailed("Failed to create \(ignoreFile.path): \(error)")
        }
    }

    public static func discoverProjectExtension(from startDirectory: String) -> (
        root: String, config: ProjectExtensionConfig, descriptor: ExtensionDescriptor
    )? {
        let canonical = SourcePath.canonical(startDirectory)
        let candidateRoot = ProjectLayout.discover(paths: [canonical])?.root ?? canonical
        let configPath = URL(fileURLWithPath: candidateRoot, isDirectory: true)
            .appendingPathComponent(ProjectExtensionConfig.fileName)
            .path
        let config = loadProjectConfig(at: configPath)
        let dbRel =
            config.databasePath
            ?? "\(ProjectExtensionConfig.cacheDirectoryName)/\(ProjectExtensionConfig.defaultDatabaseFileName)"
        let dbPath = URL(fileURLWithPath: dbRel, relativeTo: URL(fileURLWithPath: candidateRoot, isDirectory: true))
            .path
        let fm = FileManager.default
        guard fm.fileExists(atPath: configPath) || fm.fileExists(atPath: dbPath) else { return nil }

        let dirName = URL(fileURLWithPath: candidateRoot).lastPathComponent
        let metaID = readSnapshotMeta(key: "extension_id", databasePath: dbPath).flatMap { try? ExtensionID($0) }
        let id = (config.id.flatMap { try? ExtensionID($0) }) ?? metaID ?? ExtensionID.sanitize(dirName)
        let doccPath = config.doccArchive.map {
            URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: candidateRoot, isDirectory: true)).path
        }
        let descriptor = ExtensionDescriptor(
            id: id,
            displayName: config.displayName ?? dirName,
            databasePath: dbPath,
            sourcePath: candidateRoot,
            scope: .project,
            enabled: true,
            includeDependencies: config.includeDependencies,
            includeInternal: config.includeInternal,
            doccArchivePath: doccPath,
            documentCount: countDocuments(databasePath: dbPath)
        )
        return (candidateRoot, config, descriptor)
    }

    /// Re-syncs a project-scoped extension in place if any tracked file changed since last sync.
    @discardableResult
    public static func refreshIfStale(_ descriptor: ExtensionDescriptor) -> Int? {
        guard descriptor.scope == .project, let src = descriptor.sourcePath else { return nil }
        let opts = ProjectExtensionIndexer.Options(
            id: descriptor.id,
            displayName: descriptor.displayName,
            includeDependencies: descriptor.includeDependencies,
            includeInternal: descriptor.includeInternal,
            doccArchivePath: descriptor.doccArchivePath
        )
        guard ProjectExtensionIndexer.isStale(projectRoot: src, databasePath: descriptor.databasePath, options: opts)
        else { return nil }
        return
            (try? ProjectExtensionIndexer.sync(projectRoot: src, databasePath: descriptor.databasePath, options: opts))?
            .totalDocuments
    }

    public static func activeExtensions(
        dataDirectory: String,
        projectDirectory: String? = nil,
        explicitDatabasePaths: [String] = [],
        autoSyncStaleProject: Bool = false
    ) -> [ExtensionDescriptor] {
        var result: [ExtensionDescriptor] = []
        var seenIDs: Set<String> = []

        if let projectDesc = resolveProjectDescriptor(
            projectDirectory: projectDirectory,
            autoSync: autoSyncStaleProject
        ) {
            result.append(projectDesc)
            seenIDs.insert(projectDesc.id.rawValue)
        }
        for desc in resolveExplicitDescriptors(explicitDatabasePaths) where seenIDs.insert(desc.id.rawValue).inserted {
            result.append(desc)
        }
        for ext in loadRegistry(dataDirectory: dataDirectory).extensions where ext.enabled {
            guard FileManager.default.fileExists(atPath: ext.databasePath), seenIDs.insert(ext.id.rawValue).inserted
            else { continue }
            result.append(ext)
        }
        return result
    }

    static func loadProjectConfig(at path: String) -> ProjectExtensionConfig {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let decoded = try? JSONDecoder().decode(ProjectExtensionConfig.self, from: data)
        else { return ProjectExtensionConfig() }
        return decoded
    }

    private static func resolveProjectDescriptor(
        projectDirectory: String?,
        autoSync: Bool
    ) -> ExtensionDescriptor? {
        let searchDir = projectDirectory ?? FileManager.default.currentDirectoryPath
        guard let discovered = discoverProjectExtension(from: searchDir) else { return nil }
        var desc = discovered.descriptor
        if autoSync, let updatedCount = refreshIfStale(desc) {
            desc.documentCount = updatedCount
        }
        return FileManager.default.fileExists(atPath: desc.databasePath) ? desc : nil
    }

    private static func resolveExplicitDescriptors(_ paths: [String]) -> [ExtensionDescriptor] {
        paths.compactMap { path -> ExtensionDescriptor? in
            let canonical = SourcePath.canonical(path)
            guard FileManager.default.fileExists(atPath: canonical) else { return nil }
            let base = URL(fileURLWithPath: canonical).deletingPathExtension().lastPathComponent
            return ExtensionDescriptor(
                id: ExtensionID.sanitize(base),
                displayName: base,
                databasePath: canonical,
                scope: .explicit,
                enabled: true,
                documentCount: countDocuments(databasePath: canonical)
            )
        }
    }

    static func validateDatabase(at path: String) -> Int {
        guard let store = try? CorpusStore(path: path, options: .readOnly) else { return -1 }
        defer { store.close() }
        guard (try? store.connection.userVersion()) == CorpusSchemaV1.userVersion else { return -1 }
        return (try? store.connection.queryOne("SELECT COUNT(*) FROM documents").map { try $0.integer(at: 0) })
            .flatMap { Int($0) } ?? 0
    }

    static func countDocuments(databasePath: String) -> Int {
        max(0, validateDatabase(at: databasePath))
    }

    static func readSnapshotMeta(key: String, databasePath: String) -> String? {
        guard let store = try? CorpusStore(path: databasePath, options: .readOnly) else { return nil }
        defer { store.close() }
        return try? store.connection.queryOne(
            "SELECT value FROM snapshot_meta WHERE key = ?",
            bindings: [.text(key)]
        )?
        .text(at: 0)
    }
}
