/// Typed errors raised by `AppleDocsExtensions` during extension discovery, installation, or indexing.
public enum ExtensionError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidExtensionID(String)
    case sourceNotFound(String)
    case invalidDatabase(String)
    case ioFailed(String)
    case databaseError(String)
    case notFound(String)

    public var description: String {
        switch self {
            case .invalidExtensionID(let raw):
                return "Invalid extension identifier '\(raw)' (use lowercase letters, digits, hyphens, or underscores)."
            case .sourceNotFound(let path):
                return "Extension source path not found: \(path)"
            case .invalidDatabase(let detail):
                return "Invalid extension database: \(detail)"
            case .ioFailed(let detail):
                return "Extension filesystem error: \(detail)"
            case .databaseError(let detail):
                return "Extension database error: \(detail)"
            case .notFound(let id):
                return "Extension '\(id)' is not installed."
        }
    }
}
