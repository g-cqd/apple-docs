/// Errors raised when reading or mutating ``AppleDocsUserConfig``.
public enum ConfigError: Error, Sendable, Equatable, CustomStringConvertible {
    case unknownKey(String)
    case invalidValue(key: String, value: String, reason: String)
    case ioFailed(String)

    public var description: String {
        switch self {
            case .unknownKey(let key):
                return
                    "Unknown config key '\(key)'. Supported keys: \(AppleDocsUserConfig.supportedKeys.joined(separator: ", "))."
            case .invalidValue(let key, let value, let reason):
                return "Invalid value '\(value)' for '\(key)': \(reason)."
            case .ioFailed(let detail):
                return detail
        }
    }
}
