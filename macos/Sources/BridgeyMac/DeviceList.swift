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
    /// A security key check failed between this device and it: listed even while not connected.
    var verification: DeviceVerification? = nil

    /// The status shown under the name.
    var statusText: String {
        switch verification {
        case .verifyHere: return "Security key changed · Verify with Code in Bridgey"
        case .verifyOnPeer: return "Not connected · Verify with Code in Bridgey on \(name)"
        case nil: return bluetoothOnly ? "Bluetooth only" : isConnected ? "Connected" : "Offline"
        }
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

/// Why a paired device does not connect although it is reachable: its security key changed.
enum DeviceVerification: Equatable {
    /// This device refused the other one's changed key; it is verified with the code here.
    case verifyHere
    /// The other device refused this one's key; it is verified with the code there.
    case verifyOnPeer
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
    /// `verification`: devices whose security key check failed stay listed (with their status)
    /// instead of disappearing like an offline device.
    static func items(_ entries: [DeviceDirectoryEntry], connectedOnly: Bool = true,
                      bluetoothLinked: Set<String> = [], verification: [String: DeviceVerification] = [:]) -> [DeviceListItem] {
        let items = entries.map { entry -> DeviceListItem in
            let tcp = entry.connection == .connected
            let ble = !tcp && bluetoothLinked.contains(entry.deviceID)
            let failed = tcp ? nil : verification[entry.deviceID]
            return DeviceListItem(deviceID: entry.deviceID, name: entry.name, platform: entry.platform, kind: entry.kind,
                                  isConnected: tcp || ble, bluetoothOnly: ble, verification: failed)
        }
        let filtered = connectedOnly ? items.filter { $0.isConnected || $0.verification != nil } : items
        return filtered.enumerated()
            .sorted { ($0.element.isConnected ? 0 : 1, $0.offset) < ($1.element.isConnected ? 0 : 1, $1.offset) }
            .map(\.element)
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
