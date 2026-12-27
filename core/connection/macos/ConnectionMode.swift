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

    static func resolve(local: ConnectionModeState, remote: ConnectionModeState) -> Outcome {
        if remote.changedAt > local.changedAt { return remote.mode == local.mode ? .keep : .adopt }
        if remote.changedAt < local.changedAt, remote.mode != local.mode { return .reply }
        return .keep
    }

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
