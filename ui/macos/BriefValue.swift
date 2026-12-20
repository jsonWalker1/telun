import Foundation

/// A value the interface shows for a moment (a status line, a failure card) and then takes away. A new value replaces the old
/// one and restarts the clock; `clear()` ends it early. Pairing owns the published property: it hears every change.
@MainActor
final class BriefValue<Value> {
    /// Runs an action after a delay; the result cancels it. Injected so tests need not wait.
    typealias Schedule = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

    private(set) var value: Value? {
        didSet { onChange(value) }
    }
    private var cancelTimer: (() -> Void)?
    private let schedule: Schedule
    private let onChange: (Value?) -> Void

    init(schedule: @escaping Schedule = BriefValue.mainQueueSchedule, onChange: @escaping (Value?) -> Void) {
        self.schedule = schedule
        self.onChange = onChange
    }

    /// Shows `newValue`, and takes it away after `seconds`.
    func show(_ newValue: Value, for seconds: TimeInterval) {
        hold(newValue)
        cancelTimer = schedule(seconds) { [weak self] in
            self?.cancelTimer = nil
            self?.value = nil
        }
    }

    /// Shows `newValue` until something replaces or clears it.
    func hold(_ newValue: Value) {
        cancelTimer?()
        cancelTimer = nil
        value = newValue
    }

    func clear() {
        cancelTimer?()
        cancelTimer = nil
        value = nil
    }

    nonisolated static func mainQueueSchedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return { work.cancel() }
    }
}
