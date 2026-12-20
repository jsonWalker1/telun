import Foundation

/// How many dropped messages one session may produce before it is ended. A message that fails its checks is dropped
/// and the session stays (docs/protocol.md, "A message that fails its checks"); a peer that keeps sending such
/// messages is broken or hostile, so a burst inside `window` ends the session after all.
struct InvalidMessageBudget {
    static let limit = 16
    static let window: TimeInterval = 60

    private var times: [TimeInterval] = []

    /// Counts one dropped message; true when the budget is spent and the session should end.
    /// `now` is monotonic (system uptime), so a wall-clock jump cannot skew the window.
    mutating func spend(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        times.append(now)
        times.removeAll { now - $0 > Self.window }
        return times.count > Self.limit
    }
}
