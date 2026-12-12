import Foundation

/// User-level configuration persisted at `~/.apple-docs/config.json`.
public struct AppleDocsUserConfig: Hashable, Sendable, Codable {
    public var remote: String?
    public var offline: Bool
    public var remoteTimeoutSeconds: Double
    public var localBoost: Double

    public init(
        remote: String? = nil,
        offline: Bool = false,
        remoteTimeoutSeconds: Double = 3.0,
        localBoost: Double = 1.15
    ) {
        self.remote = remote
        self.offline = offline
        self.remoteTimeoutSeconds = remoteTimeoutSeconds
        self.localBoost = localBoost
    }

    public static func configPath(dataDirectory: String = CorpusPaths.defaultDataDirectory()) -> String {
        URL(fileURLWithPath: dataDirectory, isDirectory: true)
            .appendingPathComponent("config.json")
            .path
    }

    public static func load(dataDirectory: String = CorpusPaths.defaultDataDirectory()) -> Self {
        let path = configPath(dataDirectory: dataDirectory)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let decoded = try? JSONDecoder().decode(Self.self, from: data)
        else { return Self() }
        return decoded
    }

    public func save(dataDirectory: String = CorpusPaths.defaultDataDirectory()) throws(ConfigError) {
        let path = Self.configPath(dataDirectory: dataDirectory)
        do {
            try FileManager.default.createDirectory(atPath: dataDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw .ioFailed("Failed to save \(path): \(error)")
        }
    }

    public func value(forKey key: String) throws(ConfigError) -> String? {
        switch key {
            case "remote": remote
            case "offline": offline ? "true" : "false"
            case "remote-timeout", "remoteTimeoutSeconds": String(remoteTimeoutSeconds)
            case "local-boost", "localBoost": String(localBoost)
            default: throw .unknownKey(key)
        }
    }

    public mutating func setValue(_ value: String, forKey key: String) throws(ConfigError) {
        switch key {
            case "remote":
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") else {
                    throw .invalidValue(key: key, value: value, reason: "must start with https:// or http://")
                }
                remote = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
            case "offline":
                let lower = value.lowercased()
                guard lower == "true" || lower == "false" || lower == "1" || lower == "0" else {
                    throw .invalidValue(key: key, value: value, reason: "expected true or false")
                }
                offline = (lower == "true" || lower == "1")
            case "remote-timeout", "remoteTimeoutSeconds":
                guard let parsed = Double(value), parsed > 0, parsed <= 120 else {
                    throw .invalidValue(key: key, value: value, reason: "expected seconds in (0, 120]")
                }
                remoteTimeoutSeconds = parsed
            case "local-boost", "localBoost":
                guard let parsed = Double(value), parsed >= 0.1, parsed <= 10.0 else {
                    throw .invalidValue(key: key, value: value, reason: "expected multiplier in [0.1, 10.0]")
                }
                localBoost = parsed
            default:
                throw .unknownKey(key)
        }
    }

    public mutating func unset(key: String) throws(ConfigError) {
        switch key {
            case "remote": remote = nil
            case "offline": offline = false
            case "remote-timeout", "remoteTimeoutSeconds": remoteTimeoutSeconds = 3.0
            case "local-boost", "localBoost": localBoost = 1.15
            default: throw .unknownKey(key)
        }
    }
}
