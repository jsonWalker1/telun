import Foundation

/// L-1 (security review of pair-v1, 2026-12-18): the pin written at Accept is not confirmed until the phone's `pair.done` arrives. The
/// responder remembers it in memory only, so a crash, a force quit or a power loss between Accept and `pair.done` used to leave a pin that
/// nobody confirmed (pairing-tls.md §4: "a missing pair.done makes the Mac remove the pin again"). This marker survives such a stop:
/// the next start removes the pin with an ordinary Forget, the same as a missing `pair.done` while the Mac is running.
///
/// The marker holds one device id and nothing else; it is written right after the pin and cleared when `pair.done` is valid or the pin
/// is rolled back.
struct UnconfirmedTlsPin {
    static let key = "qr.unconfirmedTlsPin"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The device whose pin was written but never confirmed, if the last run ended in that window. Anything that is not a UUID
    /// (the defaults are a user-writable place) is ignored instead of being handed to Forget.
    var deviceID: String? {
        guard let id = defaults.string(forKey: Self.key), UUID(uuidString: id) != nil else { return nil }
        return id
    }

    func mark(_ deviceID: String) { defaults.set(deviceID, forKey: Self.key) }
    func clear() { defaults.removeObject(forKey: Self.key) }

    /// Clears the marker only if it still names `deviceID`.
    func clear(ifDeviceID deviceID: String) { if defaults.string(forKey: Self.key) == deviceID { clear() } }

    /// The marker is the safety net for a pin nobody confirmed. It goes only when the pin is really gone or its removal is
    /// recorded for the next start (`.incomplete`); a Forget that did not even begin (e.g. an unreadable trust state after boot)
    /// leaves the marker so the next start tries again.
    static func mayClear(after outcome: ForgetOutcome) -> Bool { outcome != .notStarted }
}
