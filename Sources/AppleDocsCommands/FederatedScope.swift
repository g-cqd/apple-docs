import Foundation

/// Query scope selector for federated search and browse operations.
public enum FederatedScope: Hashable, Sendable {
    case all
    case official
    case local
    case `extension`(String)

    public static func parse(_ raw: String?) -> Self {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return .all }
        let lower = raw.lowercased()
        switch lower {
            case "all": return .all
            case "official": return .official
            case "local", "extensions": return .local
            default:
                return .extension(lower.hasPrefix("ext:") ? String(lower.dropFirst(4)) : lower)
        }
    }

    var includesOfficial: Bool {
        switch self {
            case .all, .official: true
            case .local, .extension: false
        }
    }

    func includesExtension(id: String) -> Bool {
        switch self {
            case .all, .local: true
            case .official: false
            case .extension(let target): target == id.lowercased()
        }
    }
}
