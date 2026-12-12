/// Optional committed project configuration stored at `<project>/.apple-docs.json`.
public struct ProjectExtensionConfig: Hashable, Sendable, Codable {
    public var id: String?
    public var displayName: String?
    public var includeDependencies: Bool
    public var includeInternal: Bool
    public var doccArchive: String?
    public var remote: String?
    public var databasePath: String?

    public init(
        id: String? = nil,
        displayName: String? = nil,
        includeDependencies: Bool = false,
        includeInternal: Bool = false,
        doccArchive: String? = nil,
        remote: String? = nil,
        databasePath: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.includeDependencies = includeDependencies
        self.includeInternal = includeInternal
        self.doccArchive = doccArchive
        self.remote = remote
        self.databasePath = databasePath
    }

    public static let fileName = ".apple-docs.json"
    public static let cacheDirectoryName = ".apple-docs"
    public static let defaultDatabaseFileName = "project.db"
}
