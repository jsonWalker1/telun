#if DEBUG
import Foundation

// BLE TRANSPORT POC (DEBUG builds only) - stale CoreBluetooth connections after sleep/wake.
//
// Observed (2026-10-15): after a 2-minute Mac sleep the phone was discovered on every attempt but
// no connection completed for 13 minutes; restarting the app fixed it. Likely cause: when Bluetooth
// went away the runner dropped its CBPeripheral without cancelling the pending connect; CoreBluetooth
// completed that old connection after wake, the runner ignored the callback (stale peripheral) but
// the connection stayed and blocked every new attempt. Hence: keep every peripheral we asked to
// connect until it is cancelled, cancel all of them before a new attempt, cancel a stale didConnect
// instead of ignoring it, and - as a bounded last resort - recreate the CBCentralManager.

/// Every peripheral this runner asked CoreBluetooth to connect, so none can be forgotten while
/// still connecting or connected. `Handle` is CBPeripheral in the app and a fake in tests.
final class BleConnectionBook<Handle: AnyObject> {
    enum ConnectDecision: Equatable {
        /// The peripheral of the running attempt: continue (discover services, authenticate).
        case proceed
        /// Not the running attempt's peripheral (an older attempt, or none is running): cancel it.
        case cancelStale
    }

    private(set) var current: (id: UUID, generation: Int)?
    private var handles: [UUID: Handle] = [:]
    private var attemptGeneration: Int?

    /// A new attempt starts: nothing is current until it adopts a peripheral. Retained peripherals
    /// stay retained until `takeStale()` (they can only be cancelled while Bluetooth is powered on).
    func beginAttempt(generation: Int) {
        attemptGeneration = generation
        current = nil
    }

    /// Every retained peripheral that is not the current one, removed from the book for cancellation.
    func takeStale() -> [Handle] {
        let stale = handles.filter { $0.key != current?.id }
        stale.keys.forEach { handles.removeValue(forKey: $0) }
        return Array(stale.values)
    }

    /// The attempt found its peripheral. False (cancel it) when it is not this attempt's generation
    /// or the attempt already has one - at most one peripheral per attempt.
    func adopt(id: UUID, handle: Handle, generation: Int) -> Bool {
        guard attemptGeneration == generation, current == nil else { return false }
        current = (id, generation)
        handles[id] = handle
        return true
    }

    func connectDecision(id: UUID) -> ConnectDecision {
        current?.id == id ? .proceed : .cancelStale
    }

    /// Peripherals already connected at system level with our service (`retrieveConnectedPeripherals`)
    /// that are not the current one: returned for cancellation and retained until then.
    func systemConnected(_ found: [(id: UUID, handle: Handle)]) -> [Handle] {
        found.filter { $0.id != current?.id }.map(\.handle)
    }

    /// A peripheral disconnected or was cancelled: forget it. True when it was the current one.
    @discardableResult
    func forget(id: UUID) -> Bool {
        handles.removeValue(forKey: id)
        guard current?.id == id else { return false }
        current = nil
        return true
    }

    /// The attempt ended without a link (timeout / failure): its peripheral is returned for cancellation.
    func endAttempt() -> [Handle] {
        attemptGeneration = nil
        current = nil
        let stale = Array(handles.values)
        handles.removeAll()
        return stale
    }

    var retainedCount: Int { handles.count }
}

/// When to recreate the CBCentralManager: only after `threshold` consecutive attempts in which the
/// phone WAS discovered but the connection never completed (a stalled manager, not an absent phone),
/// at most `maxResets` times per runner. The reconnect controller's backoff stays the only retry policy.
struct BleCentralResetPolicy {
    enum Outcome { case connected, stalledAfterDiscovery, notDiscovered }

    let threshold: Int
    let maxResets: Int
    private(set) var consecutiveStalls = 0
    private(set) var resets = 0

    init(threshold: Int = 3, maxResets: Int = 3) {
        self.threshold = threshold
        self.maxResets = maxResets
    }

    /// Records an attempt outcome; true when the manager should be recreated now.
    mutating func record(_ outcome: Outcome) -> Bool {
        switch outcome {
        case .connected:
            consecutiveStalls = 0
            return false
        case .notDiscovered:
            return false // an absent phone is not a stalled manager; the streak is kept, not grown
        case .stalledAfterDiscovery:
            consecutiveStalls += 1
            guard consecutiveStalls >= threshold, resets < maxResets else { return false }
            consecutiveStalls = 0
            resets += 1
            return true
        }
    }
}
#endif
