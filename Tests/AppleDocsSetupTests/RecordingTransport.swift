import AppleDocsSources
import Foundation

/// Test transport: routes by URL (404 when unrouted), honors `If-None-Match` against each route's ETag with a 304,
/// and records every request it served.
///
/// Uses `NSLock` rather than `Synchronization.Mutex` because Linux Swift 6.4's ThreadSanitizer does not recognize
/// `Mutex.withLock`'s futex synchronization as happens-before on `[UpstreamFetchRequest]` array mutations.
final class RecordingTransport: UpstreamHTTPTransport, @unchecked Sendable {
    struct Route {
        var body: String
        var etag: String?
        var status = 200
    }

    private let lock = NSLock()
    private var routes: [String: Route]
    private var log: [UpstreamFetchRequest] = []

    init(_ routes: [String: Route] = [:]) {
        self.routes = routes
    }

    func set(_ url: String, body: String, etag: String? = nil) {
        lock.withLock { routes[url] = Route(body: body, etag: etag) }
    }

    /// Answers `url` with a bare status code (e.g. 500 to make the client exhaust its retries and throw).
    func fail(_ url: String, status: Int) {
        lock.withLock { routes[url] = Route(body: "", etag: nil, status: status) }
    }

    func remove(_ url: String) {
        _ = lock.withLock { routes.removeValue(forKey: url) }
    }

    var requests: [UpstreamFetchRequest] { lock.withLock { log } }

    func requestCount(matching fragment: String) -> Int {
        lock.withLock { log.count { $0.url.contains(fragment) } }
    }

    func resetLog() {
        lock.withLock { log.removeAll() }
    }

    func fetch(_ request: UpstreamFetchRequest) async throws(SourceError) -> UpstreamFetchResponse {
        let route: Route? = lock.withLock {
            log.append(request)
            return routes[request.url]
        }
        guard let route else { return UpstreamFetchResponse(statusCode: 404) }
        if route.status != 200 { return UpstreamFetchResponse(statusCode: route.status) }
        if let etag = route.etag, request.ifNoneMatch == etag {
            return UpstreamFetchResponse(statusCode: 304, etag: etag)
        }
        return UpstreamFetchResponse(
            statusCode: 200,
            body: Array(route.body.utf8),
            etag: route.etag,
            contentType: "application/json"
        )
    }
}
