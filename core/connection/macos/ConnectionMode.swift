import Foundation

/// PROD-57: how this Mac is connected to one paired phone, chosen by the user on either device and kept on both.
/// Automatic: Wi-Fi (TCP) and Bluetooth. Bluetooth only: no Wi-Fi dialling, the Bluetooth link carries the control plane.
/// Disconnected: nothing is shared; the Bluetooth link stays open only as a muted control channel (link.mode, net.hotspot), so
/// Connect on either device works even without a shared network (the phone's hotspot).
enum ConnectionMode: String, Codable, CaseIterable {
    case automatic
    case bluetoothOnly = "bluetooth_only"
    case disconnected

    /// Whether Wi-Fi (TCP) is dialled or kept for this device.
    var usesWiFi: Bool { self == .automatic }
    /// Whether the Bluetooth link carries anything but the control kinds.
    var linkMuted: Bool { self == .disconnected }
    /// Review D1: on a tie the more private mode wins on both devices.
    var privacyRank: Int { switch self { case .automatic: 0; case .bluetoothOnly: 1; case .disconnected: 2 } }
}

/// A device's mode and when the user set it (ms since 1970, the setter's clock): the later change wins on both devices.
struct ConnectionModeState: Codable, Equatable {
    var mode: ConnectionMode
    var changedAt: Int64

    static let initial = ConnectionModeState(mode: .automatic, changedAt: 0)
}

enum ConnectionModeSync {
    /// The kinds a muted (Disconnected) Bluetooth link still carries: the mode itself and where the phone's hotspot is.
    static let linkControlKinds: Set<String> = ["link.mode", "net.hotspot"]

    /// What to do with a peer's `link.mode`: adopt it (it is newer), or send ours back (ours is newer and differs), or nothing.
    enum Outcome: Equatable { case adopt, reply, keep }

    /// How far ahead of this device's clock a peer's change may be (review L-1/F1: a far-future stamp would pin a mode).
    static let maxClockSkewMs: Int64 = 5 * 60 * 1000

    static func resolve(local: ConnectionModeState, remote: ConnectionModeState) -> Outcome {
        if remote.mode == local.mode { return .keep }
        if remote.changedAt != local.changedAt { return remote.changedAt > local.changedAt ? .adopt : .reply }
        return remote.mode.privacyRank > local.mode.privacyRank ? .adopt : .reply // review D1: a tie converges
    }

    /// The stamp of the user's own change: never older than what this device holds, so the user's change always wins (review F1).
    static func stamp(after local: ConnectionModeState, now: Int64) -> Int64 {
        max(now, local.changedAt < Int64.max ? local.changedAt + 1 : Int64.max)
    }

    /// A peer's change with its stamp at most `maxClockSkewMs` ahead of this device's clock (review L-1).
    static func bounded(_ remote: ConnectionModeState, now: Int64) -> ConnectionModeState {
        ConnectionModeState(mode: remote.mode, changedAt: min(remote.changedAt, now > Int64.max - maxClockSkewMs ? Int64.max : now + maxClockSkewMs))
    }

    static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// Whether a message of `kind` may travel over the Bluetooth link of a device in `mode`.
    static func linkAllows(kind: String, mode: ConnectionMode) -> Bool { !mode.linkMuted || linkControlKinds.contains(kind) }
}

/// The modes of all paired phones, kept across restarts (UserDefaults). Main thread.
@MainActor
final class ConnectionModeStore {
    private let defaults: UserDefaults
    private let key = "connectionModes"
    private(set) var states: [String: ConnectionModeState]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        states = (defaults.data(forKey: key)).flatMap { try? JSONDecoder().decode([String: ConnectionModeState].self, from: $0) } ?? [:]
    }

    func state(of deviceID: String) -> ConnectionModeState { states[deviceID] ?? .initial }
    func mode(of deviceID: String) -> ConnectionMode { state(of: deviceID).mode }

    func set(_ state: ConnectionModeState, for deviceID: String) {
        states[deviceID] = state
        save()
    }

    func forget(_ deviceID: String) {
        guard states.removeValue(forKey: deviceID) != nil else { return }
        save()
    }

    private func save() { if let data = try? JSONEncoder().encode(states) { defaults.set(data, forKey: key) } }
}

/// The `link.mode` payload: `{"mode":"…","changedAt":…}`; nil when not valid.
func parseConnectionMode(_ data: Data) -> ConnectionModeState? {
    guard data.count <= 256, let state = try? JSONDecoder().decode(ConnectionModeState.self, from: data), state.changedAt >= 0 else { return nil }
    return state
}

func connectionModePayload(_ state: ConnectionModeState) -> Data { (try? JSONEncoder().encode(state)) ?? Data() }

/// TLN-0037 (review L-2/D5): `{"status":"off"}` over the Bluetooth link = Telun is turning off on the phone. Parsed, not searched.
func parseTurnedOff(_ data: Data) -> Bool {
    guard data.count <= 256, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
    return object["status"] as? String == "off"
}

/// PROD-63: "this Mac goes to sleep" (`link.mode` status "sleep"); the phone stops dialling it until it speaks again.
enum PeerSleepWire {
    static let status = "sleep"
    /// Over the Bluetooth link: `{"status":"sleep"}`.
    static let linkPayload = Data(#"{"status":"sleep"}"#.utf8)
}
