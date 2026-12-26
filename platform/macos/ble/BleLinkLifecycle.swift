import Foundation

// BLE TRANSPORT (Phase B1) - pure lifecycle state of the Mac's BLE side, ported from the
// hardware-tested POC (experiments/ble-transport-poc: BleReconnectController, BleConnectionBook;
// Phase A1, sleep/wake fix, test 6). No CoreBluetooth here (unit tests); BleCentral owns the radio.

/// Finds and links every trusted phone in range, one attempt (scan + connect + subscribe + handshake)
/// at a time. Delays come from the existing `reconnectDelay(attempt:)` (1, 2, 4 ... 30 s) - no second
/// backoff policy. Every attempt has a generation: callbacks of an older attempt are ignored, so a
/// late callback can never replace or tear down newer state.
///
/// Bluetooth off cancels any pending retry and waits; on resumes with one attempt. Mac sleep
/// suspends the same way and NOTHING (dark-wake Bluetooth toggles, late callbacks) starts an attempt
/// until wake (measured overnight: without this, >4,400 reconnect cycles; with it, 0).
final class BleLinkAcquisition {
    enum State: Equatable {
        case stopped
        case waitingForBluetooth
        case suspended
        case backoff(failures: Int)
        case attempting(generation: Int)
        /// Every trusted phone that should have a link has one.
        case idle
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
    /// How long one attempt may take before it counts as failed.
    let attemptTimeout: TimeInterval
    /// A phone that is away (out of range, BLE off, a stale trust entry) must not keep the Mac
    /// scanning ~40 % of the time forever: after this many failures in a row the wait between
    /// attempts becomes `slowRetryDelay`. Wake, Bluetooth on and a trust change look again at once.
    let slowAfterFailures: Int
    let slowRetryDelay: TimeInterval

    /// Whether some trusted phone still has no link (read when an attempt succeeds or trust changes).
    var needsLink: () -> Bool = { true }
    /// Starts a CoreBluetooth attempt for this generation.
    var onAttempt: (Int) -> Void = { _ in }
    /// The attempt of this generation timed out: the central cancels its scan / connection.
    var onAbort: (Int) -> Void = { _ in }
    /// Diagnostics (bounded: one event per state change).
    var onEvent: (String, [String: Any]) -> Void = { _, _ in }

    init(attemptTimeout: TimeInterval = 20,
         slowAfterFailures: Int = 10,
         slowRetryDelay: TimeInterval = 120,
         delay: @escaping (Int) -> TimeInterval = { reconnectDelay(attempt: $0) },
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> () -> Void) {
        self.attemptTimeout = attemptTimeout
        self.slowAfterFailures = slowAfterFailures
        self.slowRetryDelay = slowRetryDelay
        self.delay = delay
        self.schedule = schedule
    }

    func start() {
        guard state == .stopped else { return }
        failures = 0
        resume()
    }

    func stop() {
        guard state != .stopped else { return }
        cancelPending()
        generation += 1 // late callbacks of the running attempt become stale
        state = .stopped
        onEvent("reconnect_stopped", [:])
    }

    func bluetoothAvailable(_ on: Bool) {
        bluetoothOn = on
        switch (on, state) {
        case (_, .stopped), (_, .suspended):
            return // remembered; asleep, nothing ever starts an attempt
        case (false, .waitingForBluetooth):
            return
        case (false, _):
            cancelPending()
            generation += 1
            state = .waitingForBluetooth
        case (true, .waitingForBluetooth):
            failures = min(failures, slowAfterFailures - 1) // Bluetooth back: the normal backoff again
            attemptIfNeeded()
        default:
            return
        }
    }

    /// The Mac goes to sleep. True when an attempt was running: the central stops its scan.
    @discardableResult
    func systemWillSleep() -> Bool {
        asleep = true
        guard state != .stopped, state != .suspended else { return false }
        let wasAttempting: Bool
        if case .attempting = state { wasAttempting = true } else { wasAttempting = false }
        cancelPending()
        generation += 1
        state = .suspended
        onEvent("sleep_suspended", ["failures": failures])
        return wasAttempting
    }

    /// The Mac woke: one attempt now (Bluetooth permitting); the backoff continues from `failures`.
    func systemDidWake() {
        asleep = false
        guard state == .suspended else { return } // stopped while asleep stays stopped
        onEvent("wake_resumed", ["failures": failures])
        failures = min(failures, slowAfterFailures - 1) // after a wake: the normal backoff, not the slow one
        resume()
    }

    /// The attempt of `generation` produced a ready link. False when stale.
    @discardableResult
    func attemptSucceeded(generation g: Int) -> Bool {
        guard state == .attempting(generation: g) else { return false }
        cancelPending()
        failures = 0
        attemptIfNeeded()
        return true
    }

    /// The attempt of `generation` failed (no phone found, connect error, handshake refused, timeout).
    @discardableResult
    func attemptFailed(generation g: Int, reason: String) -> Bool {
        guard state == .attempting(generation: g) else { return false }
        scheduleRetry(reason: reason)
        return true
    }

    /// An established link ended: look for it again (after the first backoff step) unless already looking. Audit C-13: while
    /// another phone's link is still being looked for in the backoff (up to `slowRetryDelay`), this phone was just in range, so
    /// it is looked for now.
    func linkLost() {
        switch state {
        case .idle: scheduleRetry(reason: "link_lost")
        case .backoff: lookNow(reason: "link_lost")
        default: return
        }
    }

    /// Audit C-13: a sign that a phone may be reachable over Bluetooth now (its link ended, its TCP session ended, this Mac's
    /// network changed): a missing link is looked for at once instead of after the rest of the backoff, which after ten
    /// failures is `slowRetryDelay` (hardware 2026-12-26: the hotspot came ~100 s late because of it). The backoff goes on
    /// from below the slow step, so a phone that is really away is still looked for at the normal pace, not more often.
    func lookNow(reason: String) {
        guard case .backoff = state else {
            if state == .idle { attemptIfNeeded() }
            return
        }
        onEvent("look_now", ["reason": reason, "failures": failures])
        failures = min(failures, slowAfterFailures - 1)
        attemptIfNeeded()
    }

    /// Trust changed (a phone paired or forgotten): start looking if a link is now missing.
    func peersChanged() {
        switch state {
        case .idle:
            attemptIfNeeded()
        case .backoff where failures >= slowAfterFailures:
            failures = 0 // a newly trusted phone is looked for at once, not after the slow wait
            attemptIfNeeded()
        default:
            return
        }
    }

    private func resume() {
        if asleep { state = .suspended } else if bluetoothOn { attemptIfNeeded() } else { state = .waitingForBluetooth }
    }

    private func attemptIfNeeded() {
        cancelPending()
        guard needsLink() else {
            state = .idle
            return
        }
        generation += 1
        let g = generation
        state = .attempting(generation: g)
        onEvent("reconnect_attempt", ["generation": g, "failures": failures])
        arm(after: attemptTimeout) { [weak self] in
            guard let self, self.state == .attempting(generation: g) else { return }
            self.onAbort(g)
            self.scheduleRetry(reason: "attempt_timeout")
        }
        onAttempt(g)
    }

    private func scheduleRetry(reason: String) {
        cancelPending()
        let slow = failures >= slowAfterFailures
        let wait = slow ? slowRetryDelay : delay(failures)
        failures += 1
        state = .backoff(failures: failures)
        onEvent("reconnect_scheduled", ["reason": reason, "delayMs": Int(wait * 1000), "failures": failures, "slow": slow])
        arm(after: wait) { [weak self] in
            guard let self, case .backoff = self.state else { return }
            self.attemptIfNeeded()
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

/// Every peripheral the central asked CoreBluetooth to connect, so none is forgotten while still
/// connecting or connected (the POC's sleep/wake bug: a dropped, never-cancelled connect completed
/// after wake and blocked every new attempt for 13 minutes). Roles: the running attempt's
/// peripheral, established links, and stale ones (to cancel). `Handle` is CBPeripheral in the app.
final class BleLinkBook<Handle: AnyObject> {
    enum ConnectDecision: Equatable {
        /// The running attempt's peripheral: continue (discover services, authenticate).
        case proceed
        /// Not the running attempt's and not an established link: cancel it.
        case cancelStale
    }

    enum Role: Equatable { case attempt, established, unknown }

    private(set) var current: (id: UUID, generation: Int)?
    private var attemptGeneration: Int?
    private var handles: [UUID: Handle] = [:]
    private var established: Set<UUID> = []

    func beginAttempt(generation: Int) {
        attemptGeneration = generation
        current = nil
    }

    /// The attempt found its peripheral. False (cancel it) for another generation or a second one.
    func adopt(id: UUID, handle: Handle, generation: Int) -> Bool {
        guard attemptGeneration == generation, current == nil, !established.contains(id) else { return false }
        current = (id, generation)
        handles[id] = handle
        return true
    }

    func connectDecision(id: UUID) -> ConnectDecision { current?.id == id ? .proceed : .cancelStale }

    /// The attempt's peripheral became an established link; the attempt is over.
    func promote(id: UUID) {
        guard current?.id == id else { return }
        established.insert(id)
        current = nil
        attemptGeneration = nil
    }

    func isEstablished(_ id: UUID) -> Bool { established.contains(id) }

    /// Every retained peripheral that is neither the running attempt's nor an established link.
    func takeStale() -> [Handle] {
        let stale = handles.filter { $0.key != current?.id && !established.contains($0.key) }
        stale.keys.forEach { handles.removeValue(forKey: $0) }
        return Array(stale.values)
    }

    /// System-level connections with our service that are neither ours now nor established links.
    func systemConnected(_ found: [(id: UUID, handle: Handle)]) -> [Handle] {
        found.filter { $0.id != current?.id && !established.contains($0.id) }.map(\.handle)
    }

    /// A peripheral disconnected or was cancelled: forget it, and say what it was.
    @discardableResult
    func forget(id: UUID) -> Role {
        handles.removeValue(forKey: id)
        if established.remove(id) != nil { return .established }
        if current?.id == id {
            current = nil
            return .attempt
        }
        return .unknown
    }

    /// The attempt ended without a link: its peripheral (if any) is returned for cancellation.
    func endAttempt() -> [Handle] {
        attemptGeneration = nil
        guard let id = current?.id else { return [] }
        current = nil
        return handles.removeValue(forKey: id).map { [$0] } ?? []
    }

    /// Everything (stop, sleep, Bluetooth gone): every handle for cancellation, the book empty.
    func takeAll() -> [Handle] {
        attemptGeneration = nil
        current = nil
        established.removeAll()
        let all = Array(handles.values)
        handles.removeAll()
        return all
    }

    /// Bluetooth went away: nothing is current or established any more, but the handles stay (they
    /// cannot be cancelled while powered off) and are cancelled by the next attempt's cleanup.
    func abandonAll() {
        attemptGeneration = nil
        current = nil
        established.removeAll()
    }

    var retainedCount: Int { handles.count }
}

/// What a GATT database change on the phone means for one of its links. Android tells every
/// connected central "Service Changed" whenever ANY app adds or removes a GATT service (measured:
/// Spotify adding one when earbuds connect, Telun re-opening its own server); macOS then
/// invalidates the affected services, and from then on drops writes to them and delivers no more
/// notifications - the link looks alive but carries nothing until the silence limit (15-20 s).
/// Only a change that touches Telun's own service ends the link; the existing acquisition then
/// looks for it again (its normal reconnect). Any other service changing is ignored.
enum BleServiceChange: Equatable {
    /// An established link: close it now (`close(reason:)`); the existing reconnect follows.
    case closeLink
    /// The link is still being set up: end the attempt; the existing retry follows.
    case failAttempt
    case ignore

    static let reason = "gatt_services_changed"

    /// `invalidatedServiceUUIDs`: the UUIDs CoreBluetooth reports invalidated (any case or form).
    static func decide(invalidatedServiceUUIDs: [String], isAttempt: Bool,
                       telunServiceUUID: String = BleWire.serviceUUID) -> BleServiceChange {
        guard invalidatedServiceUUIDs.contains(where: { $0.caseInsensitiveCompare(telunServiceUUID) == .orderedSame }) else {
            return .ignore
        }
        return isAttempt ? .failAttempt : .closeLink
    }
}
