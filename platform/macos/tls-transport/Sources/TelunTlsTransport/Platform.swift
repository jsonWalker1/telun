import Foundation
import TelunTlsAuth

/// Monotonic seconds, never the wall clock (the core uses it for windows and deadlines).
@available(macOS 15.0, *)
public final class SystemMonotonicClock: MonotonicClock {
    public init() {}
    public func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// Timers on one serial queue; the core's deadlines never block a thread.
@available(macOS 15.0, *)
public final class DispatchTimerPort: TimerPort {
    private final class Handle: TimerHandle {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }
    private let queue: DispatchQueue
    public init(queue: DispatchQueue) { self.queue = queue }
    public func schedule(after: TimeInterval, _ fire: @escaping () -> Void) -> TimerHandle {
        let item = DispatchWorkItem(block: fire)
        queue.asyncAfter(deadline: .now() + after, execute: item)
        return Handle(item)
    }
}
