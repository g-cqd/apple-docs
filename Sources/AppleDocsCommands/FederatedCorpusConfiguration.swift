import AppleDocsExtensions
import Foundation

/// Configuration describing how ``FederatedCorpusService`` resolves its primary official backend
/// (remote instance with automatic fallback to local whole DB if present) and local extensions.
public struct FederatedCorpusConfiguration: Sendable {
    public var databasePath: String?
    public var remoteURL: String?
    public var offline: Bool
    public var remoteTimeoutSeconds: Double
    public var localBoost: Double
    public var dataDirectory: String
    public var projectDirectory: String?
    public var explicitExtensions: [String]
    public var autoSyncProject: Bool
    public var maxReaders: Int
    public var highMemory: Bool

    public init(
        databasePath: String? = nil,
        remoteURL: String? = nil,
        offline: Bool = false,
        remoteTimeoutSeconds: Double = 3.0,
        localBoost: Double = 1.15,
        dataDirectory: String = CorpusPaths.defaultDataDirectory(),
        projectDirectory: String? = nil,
        explicitExtensions: [String] = [],
        autoSyncProject: Bool = false,
        maxReaders: Int = 4,
        highMemory: Bool = false
    ) {
        self.databasePath = databasePath
        self.remoteURL = remoteURL
        self.offline = offline
        self.remoteTimeoutSeconds = remoteTimeoutSeconds
        self.localBoost = localBoost
        self.dataDirectory = dataDirectory
        self.projectDirectory = projectDirectory
        self.explicitExtensions = explicitExtensions
        self.autoSyncProject = autoSyncProject
        self.maxReaders = maxReaders
        self.highMemory = highMemory
    }

    public static func resolve(
        databasePath: String? = nil,
        remoteURL: String? = nil,
        offline: Bool = false,
        localBoost: Double? = nil,
        projectDirectory: String? = nil,
        explicitExtensions: [String] = [],
        autoSyncProject: Bool = false,
        dataDirectory: String = CorpusPaths.defaultDataDirectory(),
        environment: [String: String]? = nil
    ) -> Self {
        let env = environment ?? ProcessInfo.processInfo.environment
        let userConfig = AppleDocsUserConfig.load(dataDirectory: dataDirectory)
        let projectRoot = projectDirectory ?? FileManager.default.currentDirectoryPath
        let projectConfig = ExtensionManager.discoverProjectExtension(from: projectRoot)?.config

        let envOffline = env["APPLE_DOCS_OFFLINE"] == "1" || env["APPLE_DOCS_OFFLINE"]?.lowercased() == "true"
        let resolvedOffline = offline || envOffline || userConfig.offline
        let resolvedRemote = resolveRemoteURL(
            offline: resolvedOffline,
            explicitRemote: remoteURL,
            explicitDB: databasePath,
            envRemote: env["APPLE_DOCS_REMOTE"],
            projectRemote: projectConfig?.remote,
            userRemote: userConfig.remote
        )

        let defaultDB = CorpusPaths.defaultDatabasePath(dataDirectory: dataDirectory)
        let resolvedDB = databasePath ?? (FileManager.default.fileExists(atPath: defaultDB) ? defaultDB : nil)

        return Self(
            databasePath: resolvedDB,
            remoteURL: resolvedRemote,
            offline: resolvedOffline,
            remoteTimeoutSeconds: userConfig.remoteTimeoutSeconds,
            localBoost: localBoost ?? userConfig.localBoost,
            dataDirectory: dataDirectory,
            projectDirectory: projectDirectory,
            explicitExtensions: explicitExtensions,
            autoSyncProject: autoSyncProject
        )
    }

    private static func resolveRemoteURL(
        offline: Bool,
        explicitRemote: String?,
        explicitDB: String?,
        envRemote: String?,
        projectRemote: String?,
        userRemote: String?
    ) -> String? {
        if offline { return nil }
        if let explicitRemote, !explicitRemote.isEmpty { return explicitRemote }
        if explicitDB != nil { return nil }
        for candidate in [envRemote, projectRemote, userRemote] {
            if let value = candidate, !value.isEmpty { return value }
        }
        return nil
    }
}
