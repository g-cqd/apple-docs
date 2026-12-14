import AppleDocsSources
import Foundation
import Testing

@Suite("Host-bucketed rate limiter (Bun lib/per-host-rate-limiter.js)")
struct HostRateLimiterTests {
    @Test func `throttles secondary hosts politely while leaving the primary host at full rate`() async {
        let clock = ManualPacerClock()
        let limiter = HostRateLimiter(
            primaryHosts: ["developer.apple.com"],
            primary: HostRateLimiter.BucketPolicy(rate: 500, burst: 10),
            secondary: HostRateLimiter.BucketPolicy(rate: 50, burst: 1),
            clock: clock.pacerClock
        )
        for _ in 0 ..< 8 {
            await limiter.acquire(url: "https://developer.apple.com/tutorials/data/documentation/swiftui.json")
        }
        #expect(clock.sleeps.isEmpty)

        for _ in 0 ..< 5 {
            await limiter.acquire(url: "https://raw.githubusercontent.com/swiftlang/swift-evolution/main/x.md")
        }
        #expect(clock.sleeps == Array(repeating: .milliseconds(20), count: 4))
        #expect(clock.totalSlept == .milliseconds(80))
    }

    @Test func `distinct secondary hosts have independent buckets`() async {
        let clock = ManualPacerClock()
        let limiter = HostRateLimiter(
            primaryHosts: [],
            primary: HostRateLimiter.BucketPolicy(rate: 500, burst: 10),
            secondary: HostRateLimiter.BucketPolicy(rate: 20, burst: 2),
            clock: clock.pacerClock
        )
        await limiter.acquire(url: "https://api.github.com/repos/a/b")
        await limiter.acquire(url: "https://api.github.com/repos/a/c")
        await limiter.acquire(url: "https://www.swift.org/documentation")
        await limiter.acquire(url: "https://www.swift.org/getting-started")
        #expect(clock.sleeps.isEmpty)
    }

    @Test func `UpstreamHTTPClient passes custom headers through to the transport`() async throws {
        let transport = RecordingTransport()
        transport.set("https://api.github.com/repos/swiftlang/swift-evolution/git/trees/main", body: "{}")
        let client = UpstreamHTTPClient(transport: transport)
        _ = try await client.get(
            url: "https://api.github.com/repos/swiftlang/swift-evolution/git/trees/main",
            headers: ["Authorization": "Bearer test-token", "X-GitHub-Api-Version": "2022-11-28"]
        )
        let sent = try #require(transport.requests.first)
        #expect(sent.headers["Authorization"] == "Bearer test-token")
        #expect(sent.headers["X-GitHub-Api-Version"] == "2022-11-28")
    }
}
