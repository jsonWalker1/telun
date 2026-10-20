#if DEBUG
import Foundation

// BLE TRANSPORT POC (DEBUG builds only) - Phase A1: keeps ONE BLE link to the trusted phone.
// Pure state machine; the runner owns CoreBluetooth and calls in. Delays come from the existing
// `reconnectDelay(attempt:)` (1, 2, 4, ... capped at 30 s) - no second backoff policy.
//
// Every attempt has a generation. Callbacks (connected / failed / disconnected) carry the generation
// they belong to; anything from an older attempt is ignored, so a late callback can never replace or
// tear down a newer link. Bluetooth off cancels any pending retry and waits (no retry loop while the
// radio is unavailable); Bluetooth on resumes with one immediate attempt.
//
// Mac sleep: macOS turns Bluetooth off/on every ~10 s during dark wakes (measured overnight: >4,400
// reconnect cycles). `systemWillSleep` suspends the controller like Bluetooth off does - pending
// retry cancelled, running attempt made stale - and nothing (Bluetooth changes, late callbacks)
// starts an attempt until `systemDidWake`, which resumes with one attempt and keeps the backoff.

final class BleReconnectController {
    enum State: Equatable {
        case stopped
        case waitingForBluetooth
        /// The Mac sleeps: no attempt until `systemDidWake` (or `stop`).
        case suspended
        case backoff(failures: Int)
        case connecting(generation: Int)
        case connected(generation: Int)
    }

    private(set) var state: State = .stopped
    private(set) var failures = 0
    private var generation = 0
    private var timerToken = 0
    private var bluetoothOn = false
    private var asleep = false
    private var cancelTimer: (() -> Void)?
    private let schedule: (TimeInterval, @escaping () -> Void) -> () -> Void
    private let delay: (Int) -> TimeInterval
    /// How long one attempt (scan + connect + subscribe + handshake) may take before it counts as failed.
    let attemptTimeout: TimeInterval

    /// Starts a CoreBluetooth attempt for this generation.
    var onAttempt: (Int) -> Void = { _ in }
    /// The attempt of this generation timed out: the runner cancels its scan / connection.
    var onAbort: (Int) -> Void = { _ in }
    /// Diagnostics (bounded: one event per state change).
    var onEvent: (String, [String: Any]) -> Void = { _, _ in }

    init(attemptTimeout: TimeInterval = 20,
         delay: @escaping (Int) -> TimeInterval = { reconnectDelay(attempt: $0) },
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> () -> Void) {
        self.attemptTimeout = attemptTimeout
        self.delay = delay
        self.schedule = schedule
    }

    func start() {
        guard state == .stopped else { return }
        failures = 0
        if asleep { state = .suspended } else if bluetoothOn { attempt() } else { state = .waitingForBluetooth }
    }

    func stop() {
        guard state != .stopped else { return }
        cancelPending()
        generation += 1 // late callbacks of the running attempt become stale
        state = .stopped
        onEvent("reconnect_stopped", ["reason": "explicit_stop"])
    }

    func bluetoothAvailable(_ on: Bool) {
        bluetoothOn = on
        switch (on, state) {
        case (_, .suspended):
            return // dark-wake Bluetooth toggles while asleep: remembered, never an attempt
        case (false, .stopped), (false, .waitingForBluetooth):
            return
        case (false, _):
            cancelPending()
            generation += 1
            state = .waitingForBluetooth
            onEvent("bt_unavailable", [:])
        case (true, .waitingForBluetooth):
            onEvent("bt_available", [:])
            attempt()
        default:
            return
        }
    }

    /// The Mac goes to sleep. True when an attempt or link was active: the runner then stops its
    /// scan and cancels its connections (the generation is already stale).
    @discardableResult
    func systemWillSleep() -> Bool {
        asleep = true
        guard state != .stopped, state != .suspended else { return false }
        let wasActive: Bool
        switch state {
        case .connecting, .connected: wasActive = true
        default: wasActive = false
        }
        cancelPending()
        generation += 1 // late callbacks of the running attempt / link become stale
        state = .suspended
        onEvent("sleep_suspended", ["failures": failures])
        return wasActive
    }

    /// The Mac woke: one attempt now (Bluetooth permitting); the backoff continues from `failures`.
    func systemDidWake() {
        asleep = false
        guard state == .suspended else { return } // stopped while asleep stays stopped
        onEvent("wake_resumed", ["failures": failures, "bluetoothOn": bluetoothOn])
        if bluetoothOn { attempt() } else { state = .waitingForBluetooth }
    }

    /// The link of `generation` authenticated. False for a stale generation (ignored).
    @discardableResult
    func connected(generation g: Int) -> Bool {
        guard state == .connecting(generation: g) else { return false }
        cancelPending()
        let afterFailures = failures
        failures = 0
        state = .connected(generation: g)
        onEvent(afterFailures > 0 ? "reconnect_succeeded" : "connected", ["failures": afterFailures])
        return true
    }

    /// The attempt of `generation` failed (connect error, auth failure, timeout). False when stale.
    @discardableResult
    func failed(generation g: Int, reason: String) -> Bool {
        guard state == .connecting(generation: g) else { return false }
        scheduleRetry(reason: reason)
        return true
    }

    /// The link of `generation` was lost. False when stale (an older link, or already handled).
    @discardableResult
    func disconnected(generation g: Int, reason: String) -> Bool {
        guard state == .connected(generation: g) || state == .connecting(generation: g) else { return false }
        scheduleRetry(reason: reason)
        return true
    }

    private func attempt() {
        cancelPending()
        generation += 1
        let g = generation
        state = .connecting(generation: g)
        onEvent("reconnect_attempt", ["generation": g, "failures": failures])
        arm(after: attemptTimeout) { [weak self] in
            guard let self, self.state == .connecting(generation: g) else { return }
            self.onAbort(g)
            self.scheduleRetry(reason: "attempt_timeout")
        }
        onAttempt(g)
    }

    private func scheduleRetry(reason: String) {
        cancelPending()
        let wait = delay(failures)
        failures += 1
        state = .backoff(failures: failures)
        onEvent("reconnect_scheduled", ["reason": reason, "delayMs": Int(wait * 1000), "failures": failures])
        arm(after: wait) { [weak self] in
            guard let self, case .backoff = self.state else { return }
            self.attempt()
        }
    }

    /// One pending timer at most; a cancelled or superseded timer never acts (token check).
    private func arm(after seconds: TimeInterval, _ work: @escaping () -> Void) {
        timerToken += 1
        let token = timerToken
        cancelTimer = schedule(seconds) { [weak self] in
            guard let self, self.timerToken == token else { return }
            self.cancelTimer = nil
            work()
        }
    }

    private func cancelPending() {
        timerToken += 1
        cancelTimer?()
        cancelTimer = nil
    }
}
#endif
