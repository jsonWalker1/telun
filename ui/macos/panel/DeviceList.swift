import Foundation

// DEVICE LIST (MD-4, UI layer)
//
// A read-only presentation of the device directory plus the user's selection. It never stores
// devices of its own (the directory is the source), never knows a feature, and never stands in for
// routing: `selectedDeviceID` only says which device a user action should target.

struct DeviceListItem: Equatable, Identifiable {
    let deviceID: String
    let name: String
    let platform: DevicePlatform
    let kind: DeviceKind
    /// Reachable over an authenticated path now: its TCP session, or (P5) only its BLE link.
    let isConnected: Bool
    /// P5: no TCP session, listed because an authenticated BLE link to it exists.
    var bluetoothOnly: Bool = false
    /// It proved a security key other than its pin: listed (not connected) so it does not just vanish.
    var blocked: Bool = false
    /// It may no longer have a pairing with this Mac (or, with `forgotThisMac`, said so): listed (not connected) with what to do.
    var forgottenThere: Bool = false
    /// TLS-30: it said over its authenticated session that it forgot this Mac.
    var forgotThisMac: Bool = false
    /// It says it lost its own security key: listed (not connected); it shows its user what to do.
    var identityLostThere: Bool = false
    /// PROD-57: the connection mode chosen on either device, and whether the phone chose it ("Disconnected on <phone>").
    var mode: ConnectionMode = .automatic
    var modeByPeer: Bool = false
    /// TLN-0037: the phone said Telun is turning off on it.
    var turnedOff: Bool = false

    var needsAttention: Bool { blocked || forgottenThere || identityLostThere }

    /// The status shown under the name.
    var statusText: String {
        if blocked { return "Not connected · couldn't confirm it's your device" }
        if forgotThisMac { return "Forgot this Mac" }
        if forgottenThere { return "May need to be paired again" }
        if identityLostThere { return "Waiting for \(name)" }
        if mode == .disconnected { return modeByPeer ? "Disconnected on \(name)" : "Disconnected" }
        if !isConnected && turnedOff { return "\(ProductName.display) is off on \(name)" }
        if bluetoothOnly { return mode == .bluetoothOnly ? "Bluetooth Only" : "Connected over Bluetooth" }
        return isConnected ? "Connected" : "Offline"
    }

    /// TLS-30 (ux 2026-12-13): a guess from refused connections, shown quieter than a fact and never with Forget.
    var isHint: Bool { forgottenThere && !forgotThisMac && !blocked }

    /// What the attention card says (ux 2026-12-13). `canRepair`: this Mac offers Re-pair for it.
    func attentionDetail(canRepair: Bool) -> String {
        if blocked {
            return "\(ProductName.display) stopped a connection from a device using this name because it couldn't confirm it's the \(name) you paired. Nothing was shared and your settings are unchanged."
        }
        if forgotThisMac {
            return canRepair
                ? "\(name) forgot this Mac, so it won't connect. To use them together again, click Re-pair \(name)…, then on \(name) tap Scan pairing code."
                : "\(name) forgot this Mac, so it won't connect. Pair them again to use them together."
        }
        if forgottenThere {
            return canRepair
                ? "\(name) isn't accepting connections from this Mac. If you forgot this Mac on \(name), click Re-pair \(name)…, then on \(name) tap Scan pairing code. Otherwise, \(ProductName.display) keeps trying."
                : "\(name) isn't accepting connections from this Mac. \(ProductName.display) keeps trying."
        }
        return "Open \(ProductName.display) on \(name) and follow the steps there. Nothing to do on this Mac yet."
    }

    var id: String { deviceID }

    /// "Android · Phone", "macOS · Computer"; empty when nothing is known.
    var detail: String {
        [platformLabel, kindLabel].compactMap { $0 }.joined(separator: " · ")
    }

    var systemImage: String {
        switch kind {
        case .phone: "smartphone"
        case .tablet: "ipad.landscape"
        case .computer: "laptopcomputer"
        case .unknown: "display"
        }
    }

    private var platformLabel: String? {
        switch platform {
        case .android: "Android"
        case .macos: "macOS"
        case .unknown: nil
        }
    }

    private var kindLabel: String? {
        switch kind {
        case .phone: "Phone"
        case .tablet: "Tablet"
        case .computer: "Computer"
        case .unknown: nil
        }
    }
}

/// Which device a feature action targets. Always an explicit device, never "the routed one".
enum DeviceTarget: Equatable {
    case device(String)
    /// Several eligible devices and no eligible selection: the user picks one.
    case choose([String])
    case none
}

enum DeviceList {
    /// Connected devices first, then the directory's stable order (name, then deviceId).
    /// `bluetoothLinked`: devices with an authenticated BLE link (P5) - listed even without a TCP
    /// session, marked `bluetoothOnly`. One entry per device, never a duplicate.
    /// `blocked`: devices that proved a key other than their pin stay listed, marked, never connected.
    static func items(_ entries: [DeviceDirectoryEntry], connectedOnly: Bool = true,
                      bluetoothLinked: Set<String> = [], blocked: Set<String> = [],
                      forgottenThere: Set<String> = [], forgotThisMac: Set<String> = [],
                      identityLostThere: Set<String> = [], modes: [String: ConnectionMode] = [:], modesByPeer: Set<String> = [],
                      turnedOff: Set<String> = []) -> [DeviceListItem] {
        let items = entries.map { entry -> DeviceListItem in
            let mode = modes[entry.deviceID] ?? .automatic
            let tcp = entry.connection == .connected
            // TLS-30: a device that said it forgot this Mac is not "connected over Bluetooth" (its link is closed; it must show what to do).
            let ble = !tcp && bluetoothLinked.contains(entry.deviceID) && !forgotThisMac.contains(entry.deviceID)
            // PROD-57: a Disconnected phone is not connected, whatever its muted link does; it stays listed (Connect).
            let connected = (tcp || ble) && mode != .disconnected
            var item = DeviceListItem(deviceID: entry.deviceID, name: entry.name, platform: entry.platform, kind: entry.kind,
                                  isConnected: connected, bluetoothOnly: ble && connected, blocked: !tcp && blocked.contains(entry.deviceID),
                                  forgottenThere: !tcp && (forgottenThere.contains(entry.deviceID) || forgotThisMac.contains(entry.deviceID)),
                                  forgotThisMac: !tcp && forgotThisMac.contains(entry.deviceID),
                                  identityLostThere: !tcp && identityLostThere.contains(entry.deviceID))
            item.mode = mode
            item.modeByPeer = modesByPeer.contains(entry.deviceID)
            item.turnedOff = turnedOff.contains(entry.deviceID)
            return item
        }
        let filtered = connectedOnly ? items.filter { $0.isConnected || $0.needsAttention || $0.mode != .automatic || $0.turnedOff } : items
        return filtered.enumerated()
            .sorted { ($0.element.isConnected ? 0 : 1, $0.offset) < ($1.element.isConnected ? 0 : 1, $1.offset) }
            .map(\.element)
    }

    /// Connected devices (selectable, shown with their card) apart from devices that only need
    /// attention (not connected; shown in their own section so they never look connected or vanish).
    static func partition(_ items: [DeviceListItem]) -> (connected: [DeviceListItem], attention: [DeviceListItem]) {
        (items.filter(\.isConnected), items.filter { !$0.isConnected && $0.needsAttention })
    }

    /// Keeps a selection only while that device is still listed and connected. When it goes away,
    /// the only remaining connected device is selected (unambiguous); otherwise nothing is.
    static func reconcile(selected: String?, items: [DeviceListItem]) -> String? {
        let connected = items.filter(\.isConnected)
        if let selected, connected.contains(where: { $0.deviceID == selected }) { return selected }
        return connected.count == 1 ? connected[0].deviceID : nil
    }

    /// The target of an action among `eligible` devices (already filtered by applicability): the
    /// selection if it is eligible, else the only eligible device, else the user chooses.
    static func target(selected: String?, eligible: [String]) -> DeviceTarget {
        if let selected, eligible.contains(selected) { return .device(selected) }
        if eligible.count == 1 { return .device(eligible[0]) }
        return eligible.isEmpty ? .none : .choose(eligible)
    }
}

/// The selected peer as the UI shows it, kept apart from the legacy routed peer (MD-4b).
/// Peer-centric: no device is "main"; the routed peer only matters to features that still use
/// the single-peer compatibility routing.
struct SelectedDeviceContext: Equatable {
    /// The peer the user is looking at; nil when nothing is selected.
    let selected: DeviceListItem?
    /// The connected peer legacy single-peer features currently use (`preferredDeviceID` routing).
    let routed: DeviceListItem?

    /// Legacy feature state (telemetry, media, calls, files, clipboard, links, screen share) belongs
    /// to the routed peer. It may be shown under the selected peer only when they are the same peer.
    var legacyFeaturesApply: Bool {
        guard let selected, let routed else { return false }
        return selected.deviceID == routed.deviceID
    }

    /// The routed peer when it is a different peer than the selected one (to explain where legacy
    /// features currently go), nil otherwise.
    var legacyFeaturesUseOtherPeer: DeviceListItem? {
        guard let routed, routed.deviceID != selected?.deviceID else { return nil }
        return routed
    }

    static func make(items: [DeviceListItem], selectedDeviceID: String?, routedDeviceID: String?) -> SelectedDeviceContext {
        SelectedDeviceContext(
            selected: items.first { $0.deviceID == selectedDeviceID && $0.isConnected },
            routed: items.first { $0.deviceID == routedDeviceID && $0.isConnected }
        )
    }
}

/// UI state only: the device the user selected in the device list. Not a session, not routing.
final class DeviceSelection: ObservableObject {
    @Published var selectedDeviceID: String?

    func reconcile(with items: [DeviceListItem]) {
        let next = DeviceList.reconcile(selected: selectedDeviceID, items: items)
        if next != selectedDeviceID { selectedDeviceID = next }
    }
}

/// P5: what the panel says about a device, derived ONLY from PeerReachability (P2) plus the media
/// path and hold state Pairing already keeps - no tracking of its own. TCP, BLE and the player are
/// separate lines; nothing claims more than the evidence: a lost session is not "Wi-Fi off", no
/// path is "unknown" unless something says more, and a media state is "live" only when it arrived
/// on the path in use now.
struct DeviceConnectionStatus: Equatable {
    enum Tone: Equatable { case normal, warning }
    struct Line: Equatable {
        let text: String
        let tone: Tone
    }

    let path: MediaPath
    let tcp: Line
    /// nil while the BLE transport is off on this Mac (nothing to say about it).
    let ble: Line?
    /// nil when this device's player is not shown.
    let media: Line?
    /// "reachable" only with an authenticated path now (PeerReachability.reachable), else "unknown".
    let reachable: String

    static func make(_ r: PeerReachability, path: MediaPath, tcpSuspect: Bool, playerShown: Bool,
                     heldUnreachable: Bool) -> DeviceConnectionStatus {
        let tcp: Line
        switch r.tcp.state {
        case "connected" where tcpSuspect:
            tcp = Line(text: "Local network: not responding (phone uses Bluetooth)", tone: .warning)
        case "connected" where r.tcp.liveness == .stale:
            tcp = Line(text: "Local network: not responding", tone: .warning)
        case "connected":
            tcp = Line(text: "Local network: connected", tone: .normal)
        case "connecting", "verifying":
            tcp = Line(text: "Local network: connecting…", tone: .normal)
        default:
            // A session that ended says nothing about the phone's Wi-Fi itself.
            tcp = Line(text: r.tcp.lastDisconnectReason == nil ? "Local network: not connected" : "Local network: session lost",
                       tone: .warning)
        }
        let ble: Line?
        switch r.ble {
        case .disabled: ble = nil
        case .unavailable: ble = Line(text: "Bluetooth: off or not allowed on this Mac", tone: .warning)
        case .noLink: ble = Line(text: "Bluetooth: no link", tone: .normal)
        case .unknown: ble = Line(text: "Bluetooth: unknown", tone: .normal)
        case let .authenticated(_, _, lastReceivedAgeMs, liveness):
            let carrying = path == .ble ? " · carrying media" : ""
            ble = liveness == .current
                ? Line(text: "Bluetooth: linked\(carrying)", tone: .normal)
                : Line(text: "Bluetooth: linked, no reply for \(lastReceivedAgeMs / 1000) s", tone: .warning)
        }
        var media: Line?
        if playerShown {
            let bleCurrent: Bool
            if case .authenticated(_, _, _, .current) = r.ble { bleCurrent = true } else { bleCurrent = false }
            let verified = r.features["media"] == .verified
            if heldUnreachable {
                media = Line(text: "Player: last known state · phone unreachable", tone: .warning)
            } else if path == .tcp && verified && r.tcp.liveness != .stale {
                media = Line(text: "Player: live", tone: .normal)
            } else if path == .ble && verified && bleCurrent {
                media = Line(text: "Player: live over Bluetooth", tone: .normal)
            } else {
                media = Line(text: "Player: last known state", tone: .warning)
            }
        }
        return DeviceConnectionStatus(path: path, tcp: tcp, ble: ble, media: media,
                                      reachable: heldUnreachable && r.authenticatedPath == .none ? "unknown" : r.reachable)
    }
}
