/// Typed errors raised by ``RemoteMCPClient`` when contacting a remote `apple-docs` instance.
public enum RemoteClientError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidBaseURL(String)
    case transportFailed(String)
    case httpStatus(Int, String)
    case protocolError(String)

    public var description: String {
        switch self {
            case .invalidBaseURL(let url): "Invalid remote apple-docs URL: \(url)"
            case .transportFailed(let msg): "Remote apple-docs unreachable: \(msg)"
            case .httpStatus(let code, let msg): "Remote apple-docs returned HTTP \(code): \(msg)"
            case .protocolError(let msg): "Remote apple-docs protocol error: \(msg)"
        }
    }
}
