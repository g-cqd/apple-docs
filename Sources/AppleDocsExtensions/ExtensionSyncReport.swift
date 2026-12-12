/// Summary returned after syncing a Swift project or `.doccarchive` into an extension SQLite database.
public struct ExtensionSyncReport: Hashable, Sendable, Codable {
    public let id: String
    public let databasePath: String
    public let filesScanned: Int
    public let filesUpdated: Int
    public let filesUnchanged: Int
    public let filesRemoved: Int
    public let documentsWritten: Int
    public let totalDocuments: Int

    public init(
        id: String,
        databasePath: String,
        filesScanned: Int,
        filesUpdated: Int,
        filesUnchanged: Int,
        filesRemoved: Int,
        documentsWritten: Int,
        totalDocuments: Int
    ) {
        self.id = id
        self.databasePath = databasePath
        self.filesScanned = filesScanned
        self.filesUpdated = filesUpdated
        self.filesUnchanged = filesUnchanged
        self.filesRemoved = filesRemoved
        self.documentsWritten = documentsWritten
        self.totalDocuments = totalDocuments
    }
}
