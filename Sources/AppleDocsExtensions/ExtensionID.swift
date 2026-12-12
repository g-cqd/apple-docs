import Foundation

/// Validated lowercase identifier for an installed or project-local documentation extension.
public struct ExtensionID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public var description: String { rawValue }

    /// Normalizes a candidate name (such as a directory or package name) into a valid `ExtensionID`.
    public static func sanitize(_ raw: String) -> Self {
        var out = ""
        var prevDash = false
        for ch in raw.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_") {
                out.append(ch)
                prevDash = false
            } else if ch == "-" || ch == " " || ch == "." || ch == "/" {
                if !out.isEmpty && !prevDash {
                    out.append("-")
                    prevDash = true
                }
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        if out.isEmpty { out = "extension" }
        return Self(unchecked: String(out.prefix(64)))
    }

    public init(_ raw: String) throws(ExtensionError) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 64,
            trimmed != "official", trimmed != "all", trimmed != "local"
        else { throw .invalidExtensionID(raw) }
        for byte in trimmed.utf8 {
            let ok =
                (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2D
                || byte == 0x5F
            guard ok else { throw .invalidExtensionID(raw) }
        }
        guard trimmed.first != "-", trimmed.last != "-" else { throw .invalidExtensionID(raw) }
        self.rawValue = trimmed
    }

    private init(unchecked: String) {
        self.rawValue = unchecked
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self = try Self(try container.decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
