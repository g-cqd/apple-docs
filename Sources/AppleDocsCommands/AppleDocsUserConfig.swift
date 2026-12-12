import Foundation

/// User-level configuration persisted at `~/.config/apple-docs/config.json`
/// (honoring `$XDG_CONFIG_HOME/apple-docs/config.json`, with read-only fallback to legacy
/// `~/.apple-docs/config.json` when the XDG file does not yet exist).
public struct AppleDocsUserConfig: Hashable, Sendable, Codable {
    /// Default public remote instance suggested by `apple-docs config init`.
    public static let defaultPublicRemote = "https://apple-docs.everest.mt"

    /// Default remote `apple-docs` instance base URL (e.g. `https://apple-docs.everest.mt`).
    public var remote: String?
    /// When `true`, disables remote calls and uses local database + local extensions only.
    public var offline: Bool
    /// When `true`, prefers a local whole `corpus.db` over `remote` when both are available.
    public var preferLocalDatabase: Bool
    /// Request timeout in seconds for remote calls before falling back to local DB/extensions.
    public var remoteTimeoutSeconds: Double
    /// In-memory response cache TTL in seconds for remote queries.
    public var cacheTTLSeconds: Double
    /// Default query scope (`all`, `official`, `local`, or `ext:<id>`).
    public var defaultScope: String
    /// Default maximum result count for `apple-docs search`.
    public var defaultLimit: Int
    /// Relative Reciprocal Rank Fusion boost for local extension hits vs official docs.
    public var localBoost: Double
    /// Whether to automatically re-sync stale project extensions before queries.
    public var autoSyncProject: Bool
    /// Default `--include-deps` setting for `apple-docs ext sync` when not set in `.apple-docs.json`.
    public var includeDependencies: Bool
    /// Default `--include-internal` setting for `apple-docs ext sync` when not set in `.apple-docs.json`.
    public var includeInternal: Bool

    public init(
        remote: String? = nil,
        offline: Bool = false,
        preferLocalDatabase: Bool = false,
        remoteTimeoutSeconds: Double = 3.0,
        cacheTTLSeconds: Double = 60.0,
        defaultScope: String = "all",
        defaultLimit: Int = 25,
        localBoost: Double = 1.15,
        autoSyncProject: Bool = true,
        includeDependencies: Bool = false,
        includeInternal: Bool = false
    ) {
        self.remote = remote
        self.offline = offline
        self.preferLocalDatabase = preferLocalDatabase
        self.remoteTimeoutSeconds = remoteTimeoutSeconds
        self.cacheTTLSeconds = cacheTTLSeconds
        self.defaultScope = defaultScope
        self.defaultLimit = defaultLimit
        self.localBoost = localBoost
        self.autoSyncProject = autoSyncProject
        self.includeDependencies = includeDependencies
        self.includeInternal = includeInternal
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        self.remote = try c.decodeIfPresent(String.self, forKey: .remote)
        self.offline = try c.decodeIfPresent(Bool.self, forKey: .offline) ?? d.offline
        self.preferLocalDatabase =
            try c.decodeIfPresent(Bool.self, forKey: .preferLocalDatabase) ?? d.preferLocalDatabase
        self.remoteTimeoutSeconds =
            try c.decodeIfPresent(Double.self, forKey: .remoteTimeoutSeconds) ?? d.remoteTimeoutSeconds
        self.cacheTTLSeconds = try c.decodeIfPresent(Double.self, forKey: .cacheTTLSeconds) ?? d.cacheTTLSeconds
        self.defaultScope = try c.decodeIfPresent(String.self, forKey: .defaultScope) ?? d.defaultScope
        self.defaultLimit = try c.decodeIfPresent(Int.self, forKey: .defaultLimit) ?? d.defaultLimit
        self.localBoost = try c.decodeIfPresent(Double.self, forKey: .localBoost) ?? d.localBoost
        self.autoSyncProject = try c.decodeIfPresent(Bool.self, forKey: .autoSyncProject) ?? d.autoSyncProject
        self.includeDependencies =
            try c.decodeIfPresent(Bool.self, forKey: .includeDependencies) ?? d.includeDependencies
        self.includeInternal = try c.decodeIfPresent(Bool.self, forKey: .includeInternal) ?? d.includeInternal
    }

    /// Primary XDG configuration directory: `$XDG_CONFIG_HOME/apple-docs` or `~/.config/apple-docs`.
    public static func defaultConfigDirectory(
        environment: [String: String]? = nil
    ) -> String {
        let env = environment ?? ProcessInfo.processInfo.environment
        if let explicit = env["APPLE_DOCS_CONFIG_DIR"], !explicit.isEmpty {
            return explicit
        }
        if let xdg = env["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("apple-docs", isDirectory: true)
                .path
        }
        let home = env["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".config/apple-docs", isDirectory: true)
            .path
    }

    /// Canonical user config file path (`~/.config/apple-docs/config.json`).
    public static func configPath(
        configDirectory: String? = nil,
        environment: [String: String]? = nil
    ) -> String {
        let dir = configDirectory ?? defaultConfigDirectory(environment: environment)
        return URL(fileURLWithPath: dir, isDirectory: true)
            .appendingPathComponent("config.json")
            .path
    }

    /// Loads config from `~/.config/apple-docs/config.json` (falling back to legacy
    /// `<dataDirectory>/config.json` when the XDG config file does not exist).
    public static func load(
        configDirectory: String? = nil,
        dataDirectory: String = CorpusPaths.defaultDataDirectory(),
        environment: [String: String]? = nil
    ) -> Self {
        let primary = configPath(configDirectory: configDirectory, environment: environment)
        if let decoded = decodeFile(at: primary) {
            return decoded
        }
        let legacy = URL(fileURLWithPath: dataDirectory, isDirectory: true)
            .appendingPathComponent("config.json")
            .path
        if legacy != primary, let decoded = decodeFile(at: legacy) {
            return decoded
        }
        return Self()
    }

    /// Writes this configuration atomically to `~/.config/apple-docs/config.json`.
    public func save(
        configDirectory: String? = nil,
        environment: [String: String]? = nil
    ) throws(ConfigError) {
        let dir = configDirectory ?? Self.defaultConfigDirectory(environment: environment)
        let path = Self.configPath(configDirectory: dir, environment: environment)
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw .ioFailed("Failed to save \(path): \(error)")
        }
    }

    private static func decodeFile(at path: String) -> Self? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
