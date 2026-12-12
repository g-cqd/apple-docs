/// Scope of an extension database.
public enum ExtensionScope: String, Hashable, Sendable, Codable {
    case global
    case project
    case explicit
}
