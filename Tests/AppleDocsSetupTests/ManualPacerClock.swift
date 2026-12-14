import AppleDocsSources
import Foundation

/// Deterministic virtual clock for rate-limiter tests: records every scheduled sleep and advances virtual time
/// directly to the requested deadline without wall-clock waiting.
///
/// Uses `NSLock` rather than `Synchronization.Mutex` for Linux Swift 6.4 ThreadSanitizer compatibility.
final class ManualPacerClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ContinuousClock.Instant
    private var recordedSleeps: [Duration] = []

    init(start: ContinuousClock.Instant = ContinuousClock.now) {
        self.current = start
    }

    var now: ContinuousClock.Instant { lock.withLock { current } }
    var sleeps: [Duration] { lock.withLock { recordedSleeps } }
    var totalSlept: Duration { lock.withLock { recordedSleeps.reduce(.zero, +) } }

    var pacerClock: RequestRateLimiter.PacerClock {
        RequestRateLimiter.PacerClock(
            now: { [self] in now },
            sleepUntil: { [self] deadline in
                sleep(until: deadline)
            }
        )
    }

    private func sleep(until deadline: ContinuousClock.Instant) {
        lock.withLock {
            let delta = deadline - current
            if delta > .zero {
                recordedSleeps.append(delta)
                current = deadline
            }
        }
    }
}
