import Foundation

/// Carries out at most `limit` commands from links in any `window` seconds (ADR 0016), so a page or script that fires
/// links in a loop can't bury the screen in shelves. Services, which any app can call, are limited the same way, with
/// a limiter of their own (ADR 0017). Pure: timestamps are inputs, in seconds on a monotonic clock.
public struct LinkRateLimiter: Sendable {
    public let limit: Int
    public let window: TimeInterval
    /// When the commands still inside the window were admitted, oldest first. Refused ones aren't kept, so a flood
    /// that goes on doesn't push the next admission further away.
    private var admitted: [TimeInterval] = []

    public init(limit: Int = 5, window: TimeInterval = 10) {
        self.limit = limit
        self.window = window
    }

    /// Whether a command arriving at `time` may be carried out; if so, it counts against the limit.
    public mutating func admit(at time: TimeInterval) -> Bool {
        admitted.removeAll { time - $0 >= window }
        guard admitted.count < limit else { return false }
        admitted.append(time)
        return true
    }
}
