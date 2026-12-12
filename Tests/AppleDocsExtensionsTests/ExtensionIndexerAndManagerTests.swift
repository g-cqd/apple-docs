import AppleDocsCore
import AppleDocsExtensions
import AppleDocsStorage
import Foundation
import Testing

@Suite("AppleDocsExtensions Indexer, DocC Import & Registry")
struct ExtensionIndexerAndManagerTests {
    @Test func `indexes Swift symbols, Markdown, dependencies, incremental updates, and deletes`() throws {
        let root = try makeTempDir(prefix: "ad-ext-proj-")
        defer { try? FileManager.default.removeItem(atPath: root) }

        let depRoot = try makeTempDir(prefix: "ad-ext-dep-")
        defer { try? FileManager.default.removeItem(atPath: depRoot) }

        let serviceFile = try seedDemoProject(root: root, depRoot: depRoot)

        // 1. Initial sync (with dependencies, without internal)
        let first = try ExtensionManager.syncProject(
            at: root,
            explicitID: try ExtensionID("demo-app"),
            includeDependencies: true,
            includeInternal: false,
            writeConfig: true
        )
        #expect(first.filesScanned == 3)
        #expect(first.filesUpdated == 3)
        #expect(first.filesUnchanged == 0)
        #expect(first.totalDocuments >= 4)  // README + VaultService + fetch + DepWidget

        // Verify .apple-docs/.gitignore and .apple-docs.json were created
        let gitignore = try String(contentsOfFile: "\(root)/.apple-docs/.gitignore", encoding: .utf8)
        #expect(gitignore.contains("*"))
        #expect(FileManager.default.fileExists(atPath: "\(root)/.apple-docs.json"))

        // Verify internal helper was excluded
        let store1 = try CorpusStore(path: first.databasePath, options: .readOnly)
        defer { store1.close() }
        let vaultDoc = try store1.document(forKey: DocumentKey("democore/vaultservice"))
        #expect(vaultDoc?.title == "VaultService")
        #expect(vaultDoc?.abstractText?.contains("encrypted tokens") == true)
        let hiddenDoc = try store1.document(forKey: DocumentKey("democore/vaultservice/hiddenhelper"))
        #expect(hiddenDoc == nil)
        let depDoc = try store1.document(forKey: DocumentKey("depkit/depwidget"))
        #expect(depDoc?.title == "DepWidget")

        // 2. Second sync with no edits -> 0 updated, 3 unchanged
        let second = try ExtensionManager.syncProject(at: root)
        #expect(second.filesUpdated == 0)
        #expect(second.filesUnchanged == 3)
        #expect(second.filesRemoved == 0)

        // 3. Edit VaultService.swift -> only 1 file updated, new symbol indexed
        try writeFile(
            at: serviceFile,
            content: """
                /// Updated vault service documentation.
                public struct VaultService: Sendable {
                    /// Rotates all keys.
                    public func rotateKeys() {}
                }
                """
        )
        let third = try ExtensionManager.syncProject(at: root)
        #expect(third.filesUpdated == 1)
        #expect(third.filesUnchanged == 2)

        // 4. Delete README.md -> 1 file removed & purged from DB
        try FileManager.default.removeItem(atPath: "\(root)/README.md")
        let fourth = try ExtensionManager.syncProject(at: root)
        #expect(fourth.filesRemoved == 1)
        let store4 = try CorpusStore(path: fourth.databasePath, options: .readOnly)
        defer { store4.close() }
        #expect(try store4.document(forKey: DocumentKey("demo-app/readme")) == nil)
    }

    @Test func `imports .doccarchive bundle and manages global extension lifecycle`() throws {
        let dataDir = try makeTempDir(prefix: "ad-ext-data-")
        defer { try? FileManager.default.removeItem(atPath: dataDir) }

        let archive = try makeTempDir(prefix: "ad-sdk-") + ".doccarchive"
        defer { try? FileManager.default.removeItem(atPath: archive) }

        let docJSON = """
            {
              "metadata": {
                "title": "PulseClient",
                "role": "symbol",
                "roleHeading": "Structure",
                "symbolKind": "struct",
                "modules": [{ "name": "PulseSDK" }]
              },
              "abstract": [{ "type": "text", "text": "Low-latency telemetry client." }],
              "primaryContentSections": []
            }
            """
        try writeFile(at: "\(archive)/data/documentation/pulsesdk/pulseclient.json", content: docJSON)

        let installed = try ExtensionManager.installGlobal(
            sourcePath: archive,
            name: "pulse-sdk",
            dataDirectory: dataDir
        )
        #expect(installed.id.rawValue == "pulse-sdk")
        #expect(installed.documentCount == 1)
        #expect(installed.enabled)

        let disabled = try ExtensionManager.setEnabled(
            id: try ExtensionID("pulse-sdk"),
            enabled: false,
            dataDirectory: dataDir
        )
        #expect(!disabled.enabled)
        #expect(ExtensionManager.activeExtensions(dataDirectory: dataDir, projectDirectory: dataDir).isEmpty)

        _ = try ExtensionManager.setEnabled(id: try ExtensionID("pulse-sdk"), enabled: true, dataDirectory: dataDir)
        let active = ExtensionManager.activeExtensions(dataDirectory: dataDir, projectDirectory: dataDir)
        #expect(active.map(\.id.rawValue) == ["pulse-sdk"])

        try ExtensionManager.removeGlobal(id: try ExtensionID("pulse-sdk"), dataDirectory: dataDir)
        #expect(ExtensionManager.loadRegistry(dataDirectory: dataDir).extensions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: installed.databasePath))
    }

    private func makeTempDir(prefix: String) throws -> String {
        let path = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(prefix + UUID().uuidString)
            .path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    private func writeFile(at path: String, content: String) throws {
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try content.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func seedDemoProject(root: String, depRoot: String) throws -> String {
        try writeFile(
            at: "\(depRoot)/Sources/DepKit/DepWidget.swift",
            content:
                "/// A shared widget from a local dependency package.\npublic struct DepWidget: Sendable { public let name: String }\n"
        )
        try writeFile(
            at: "\(root)/Package.swift",
            content:
                "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"DemoApp\", dependencies: [.package(path: \"\(depRoot)\")], targets: [.target(name: \"DemoCore\")])\n"
        )
        try writeFile(at: "\(root)/README.md", content: "# DemoApp\n\nHigh-throughput networking toolkit.\n")
        let serviceFile = "\(root)/Sources/DemoCore/VaultService.swift"
        try writeFile(
            at: serviceFile,
            content:
                "/// Stores encrypted tokens with zero-copy access.\npublic struct VaultService: Sendable {\n    /// Retrieves a token by identifier.\n    public func fetch(id: String) -> String? { nil }\n    internal func hiddenHelper() {}\n}\n"
        )
        return serviceFile
    }
}
