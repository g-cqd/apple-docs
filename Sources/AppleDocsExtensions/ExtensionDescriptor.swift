/// One registered global or resolved local extension database.
public struct ExtensionDescriptor: Hashable, Sendable, Codable {
    public var id: ExtensionID
    public var displayName: String
    public var databasePath: String
    public var sourcePath: String?
    public var scope: ExtensionScope
    public var enabled: Bool
    public var includeDependencies: Bool
    public var includeInternal: Bool
    public var doccArchivePath: String?
    public var documentCount: Int

    public init(
        id: ExtensionID,
        displayName: String,
        databasePath: String,
        sourcePath: String? = nil,
        scope: ExtensionScope = .global,
        enabled: Bool = true,
        includeDependencies: Bool = false,
        includeInternal: Bool = false,
        doccArchivePath: String? = nil,
        documentCount: Int = 0
    ) {
        self.id = id
        self.displayName = displayName
        self.databasePath = databasePath
        self.sourcePath = sourcePath
        self.scope = scope
        self.enabled = enabled
        self.includeDependencies = includeDependencies
        self.includeInternal = includeInternal
        self.doccArchivePath = doccArchivePath
        self.documentCount = documentCount
    }
}
