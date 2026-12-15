import Foundation

/// TLS-30: what this Mac knows about devices that forgot it. Pure and in memory only; mirrored by Android's `ForgottenThere`.
///  - `confirmed`: the device said so over its own authenticated session (`trust.forgotten`, sent just before its Forget closes the session). Such a
///    device is not dialled again; it connects itself after a new pairing.
///  - `suspected`: its dials were refused after the TLS handshake `refusalsForHint` times in a row (the Forget happened while they were apart). Anyone can
///    refuse a connection, so this is only a hint and the dials go on.
/// Both end when the device authenticates again or is forgotten (or replaced) here.
struct ForgottenThere: Equatable {
    static let refusalsForHint = 5

    private(set) var confirmed: Set<String> = []
    private(set) var suspected: Set<String> = []
    private var refusals: [String: Int] = [:]

    func mayDial(_ deviceID: String) -> Bool { !confirmed.contains(deviceID) }

    /// A dial to a paired device ended `authenticationFailed`. True when the hint appeared now.
    mutating func dialRefused(_ deviceID: String) -> Bool {
        let count = refusals[deviceID, default: 0] + 1
        refusals[deviceID] = count
        guard count >= Self.refusalsForHint, !confirmed.contains(deviceID) else { return false }
        return suspected.insert(deviceID).inserted
    }

    /// `trust.forgotten` from the device's own authenticated session. True when it is new.
    mutating func notice(_ deviceID: String) -> Bool {
        suspected.remove(deviceID)
        refusals[deviceID] = nil
        return confirmed.insert(deviceID).inserted
    }

    /// It authenticated again, or it was forgotten or replaced here.
    mutating func clear(_ deviceID: String) {
        confirmed.remove(deviceID)
        suspected.remove(deviceID)
        refusals[deviceID] = nil
    }
}

/// TLS-30: Forgets that wait for their `trust.forgotten` notice, with the device's trust generation at the click. One per device; a Forget runs only
/// while the generation is unchanged, so a new pairing in between is not removed by an old Forget. Mirrors Android's `PendingForgets`.
struct PendingForgets: Equatable {
    enum Finish: Equatable { case run, superseded, notWaiting }

    private(set) var waiting: [String: UInt64] = [:]

    /// False when a Forget of the device is already waiting.
    mutating func begin(_ deviceID: String, generation: UInt64) -> Bool {
        guard waiting[deviceID] == nil else { return false }
        waiting[deviceID] = generation
        return true
    }

    mutating func finish(_ deviceID: String, generation: UInt64) -> Finish {
        guard let atClick = waiting.removeValue(forKey: deviceID) else { return .notWaiting }
        return atClick == generation ? .run : .superseded
    }
}
