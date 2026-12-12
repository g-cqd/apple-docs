/// Registry persisted at `~/.apple-docs/extensions/registry.json`.
public struct ExtensionRegistry: Hashable, Sendable, Codable {
    public var version: Int
    public var extensions: [ExtensionDescriptor]

    public init(version: Int = 1, extensions: [ExtensionDescriptor] = []) {
        self.version = version
        self.extensions = extensions
    }
}
