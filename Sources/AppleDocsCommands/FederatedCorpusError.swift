/// Errors raised when neither a remote instance, local official DB, nor extension can answer a request.
public enum FederatedCorpusError: Error, Sendable, CustomStringConvertible {
    case noBackendAvailable(String)
    case remoteError(RemoteClientError)
    case localError(String)

    public var description: String {
        switch self {
            case .noBackendAvailable(let detail): detail
            case .remoteError(let err): err.description
            case .localError(let detail): detail
        }
    }
}
