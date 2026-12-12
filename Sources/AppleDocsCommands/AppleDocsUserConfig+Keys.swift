import Foundation

extension AppleDocsUserConfig {
    /// All canonical CLI key names supported by `apple-docs config get|set|unset`.
    public static let supportedKeys: [String] = [
        "remote", "offline", "prefer-local-db", "remote-timeout", "cache-ttl",
        "default-scope", "default-limit", "local-boost", "auto-sync-project",
        "include-dependencies", "include-internal"
    ]

    /// Reads one configuration key as a display string.
    public func value(forKey key: String) throws(ConfigError) -> String? {
        switch key {
            case "remote": remote
            case "offline": offline ? "true" : "false"
            case "prefer-local-db", "preferLocalDatabase": preferLocalDatabase ? "true" : "false"
            case "remote-timeout", "remoteTimeoutSeconds": String(remoteTimeoutSeconds)
            case "cache-ttl", "cacheTTLSeconds": String(cacheTTLSeconds)
            case "default-scope", "defaultScope": defaultScope
            case "default-limit", "defaultLimit": String(defaultLimit)
            case "local-boost", "localBoost": String(localBoost)
            case "auto-sync-project", "autoSyncProject": autoSyncProject ? "true" : "false"
            case "include-dependencies", "includeDependencies": includeDependencies ? "true" : "false"
            case "include-internal", "includeInternal": includeInternal ? "true" : "false"
            default: throw .unknownKey(key)
        }
    }

    /// Updates one configuration key from a CLI string value.
    public mutating func setValue(_ value: String, forKey key: String) throws(ConfigError) {
        switch key {
            case "remote":
                remote = try Self.parseURL(value, key: key)
            case "offline":
                offline = try Self.parseBool(value, key: key)
            case "prefer-local-db", "preferLocalDatabase":
                preferLocalDatabase = try Self.parseBool(value, key: key)
            case "remote-timeout", "remoteTimeoutSeconds":
                remoteTimeoutSeconds = try Self.parseDouble(value, key: key, min: 0.1, max: 120)
            case "cache-ttl", "cacheTTLSeconds":
                cacheTTLSeconds = try Self.parseDouble(value, key: key, min: 0, max: 86_400)
            case "default-scope", "defaultScope":
                defaultScope = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "default-limit", "defaultLimit":
                defaultLimit = try Self.parseInt(value, key: key, min: 1, max: 200)
            case "local-boost", "localBoost":
                localBoost = try Self.parseDouble(value, key: key, min: 0.1, max: 10.0)
            case "auto-sync-project", "autoSyncProject":
                autoSyncProject = try Self.parseBool(value, key: key)
            case "include-dependencies", "includeDependencies":
                includeDependencies = try Self.parseBool(value, key: key)
            case "include-internal", "includeInternal":
                includeInternal = try Self.parseBool(value, key: key)
            default:
                throw .unknownKey(key)
        }
    }

    /// Resets one configuration key back to its default value.
    public mutating func unset(key: String) throws(ConfigError) {
        let d = Self()
        switch key {
            case "remote": remote = d.remote
            case "offline": offline = d.offline
            case "prefer-local-db", "preferLocalDatabase": preferLocalDatabase = d.preferLocalDatabase
            case "remote-timeout", "remoteTimeoutSeconds": remoteTimeoutSeconds = d.remoteTimeoutSeconds
            case "cache-ttl", "cacheTTLSeconds": cacheTTLSeconds = d.cacheTTLSeconds
            case "default-scope", "defaultScope": defaultScope = d.defaultScope
            case "default-limit", "defaultLimit": defaultLimit = d.defaultLimit
            case "local-boost", "localBoost": localBoost = d.localBoost
            case "auto-sync-project", "autoSyncProject": autoSyncProject = d.autoSyncProject
            case "include-dependencies", "includeDependencies": includeDependencies = d.includeDependencies
            case "include-internal", "includeInternal": includeInternal = d.includeInternal
            default: throw .unknownKey(key)
        }
    }

    private static func parseURL(_ value: String, key: String) throws(ConfigError) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") else {
            throw .invalidValue(key: key, value: value, reason: "must start with https:// or http://")
        }
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    private static func parseBool(_ value: String, key: String) throws(ConfigError) -> Bool {
        switch value.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: throw .invalidValue(key: key, value: value, reason: "expected true or false")
        }
    }

    private static func parseDouble(
        _ value: String,
        key: String,
        min: Double,
        max: Double
    ) throws(ConfigError) -> Double {
        guard let parsed = Double(value), parsed >= min, parsed <= max else {
            throw .invalidValue(key: key, value: value, reason: "expected number in [\(min), \(max)]")
        }
        return parsed
    }

    private static func parseInt(_ value: String, key: String, min: Int, max: Int) throws(ConfigError) -> Int {
        guard let parsed = Int(value), parsed >= min, parsed <= max else {
            throw .invalidValue(key: key, value: value, reason: "expected integer in [\(min), \(max)]")
        }
        return parsed
    }
}
