/// Request pacing shared by every request of a client: up to `burst` requests at once, then `requestsPerSecond` on
/// average (Bun's `lib/rate-limiter.js` token bucket, implemented as the equivalent generic cell rate algorithm).
/// Callers are served in arrival order.
public actor RequestRateLimiter {
    /// Clock and wait hooks used for pacing; defaults to `ContinuousClock`, injectable for deterministic tests.
    public struct PacerClock: Sendable {
        public let now: @Sendable () -> ContinuousClock.Instant
        public let sleepUntil: @Sendable (ContinuousClock.Instant) async -> Void

        public init(
            now: @escaping @Sendable () -> ContinuousClock.Instant,
            sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async -> Void
        ) {
            self.now = now
            self.sleepUntil = sleepUntil
        }

        public static let continuous = Self(
            now: { ContinuousClock.now },
            sleepUntil: { deadline in
                try? await Task.sleep(until: deadline, clock: ContinuousClock())
            }
        )
    }

    private let interval: Duration
    private let tolerance: Duration
    /// Theoretical arrival time of the next request.
    private var theoreticalArrival: ContinuousClock.Instant
    private let clock: PacerClock

    public init(requestsPerSecond: Double, burst: Int, clock: PacerClock = .continuous) {
        let nanoseconds = Int64((1e9 / max(0.001, requestsPerSecond)).rounded(.up))
        self.interval = .nanoseconds(nanoseconds)
        self.tolerance = .nanoseconds(nanoseconds * Int64(max(1, burst) - 1))
        self.clock = clock
        self.theoreticalArrival = clock.now()
    }

    /// Waits until a request may start.
    public func acquire() async {
        let now = clock.now()
        let base = max(theoreticalArrival, now)
        let allowedAt = base - tolerance
        theoreticalArrival = base + interval
        if allowedAt > now {
            await clock.sleepUntil(allowedAt)
        }
    }
}
