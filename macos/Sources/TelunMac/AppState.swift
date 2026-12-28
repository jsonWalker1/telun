import Combine
import Foundation

// APP STATE MODEL (roadmap phase 2, docs/ui-state-model.md)
//
// One read-only snapshot of what the panel shows, projected from what PairingCoordinator already
// computes. It owns no pairing, crypto, handshake or transport logic and decides no routing: the
// projector only combines the core's own answers. Step 1: devices, connection, telemetry, attention
// and the panel summary. Step 2: the card's commands. Step 3: notifications, transfers, the call,
// the Mac's own ringing and one-off notices. Step 4: Settings (paired devices, notification
// history, diagnostics). Windows the core opens itself (QR pairing, file transfers, screen share)
// keep reading the core until the new core replaces them.

/// A command on one device's card, in the card's order. What it does is AppActions' job.
enum DeviceCommand: Equatable, CaseIterable {
    case clipboard, sendFiles, ring, stopRing, ping, callFromClipboard, linkToPhone, screenShare, webcam, stopWebcam
    /// Labs: the routed phone's Phone and Messages apps.
    case phoneApp, messagesApp
    /// PROD-57: a toggle, Bluetooth Only on/off for this phone (shown only if added in Settings ▸ Quick Actions).
    case bluetoothOnly
}

/// A telemetry value as the panel shows it: not offered, offered but not received yet, or received.
enum Metric<Value: Equatable>: Equatable {
    case off
    case waiting
    case value(Value)

    var current: Value? {
        if case let .value(value) = self { return value }
        return nil
    }

    var isOff: Bool { self == .off }
}

struct DeviceState: Equatable, Identifiable {
    /// Identity, platform and connection as the device list shows them (directory + link + trust marks).
    let item: DeviceListItem
    let canRepair: Bool
    let isRouted: Bool
    /// TCP / Bluetooth / player lines; nil while the BLE transport is off on this Mac.
    let transport: DeviceConnectionStatus?
    /// The card's Bluetooth note; nil unless the device is reachable over its BLE link alone.
    let bluetoothNote: String?
    let battery: Metric<RemoteBatteryStatus>
    let storage: Metric<RemoteStorageStatus>
    let memory: Metric<RemoteMemoryStatus>
    let cpu: Metric<RemoteCpuStatus>
    let temperature: Metric<RemoteTemperatureStatus>
    /// Features that still use the routed peer (calls, files state, screen share) belong to this card:
    /// it is the connected routed peer, or (BLE CONTROL PLANE) reachable over its BLE link alone.
    let carriesLegacyFeatures: Bool
    /// The card's commands, in order (applicability, BLE link features, grants and ringing applied).
    let commands: [DeviceCommand]
    /// Legacy card with none of its features offered: say they are turned off somewhere.
    let quickActionsTurnedOff: Bool

    var id: String { item.deviceID }
}

struct AppSummary: Equatable {
    let isConnected: Bool
    let headerSubtitle: String
    let menuBarSymbol: String
}

enum PairingFlow: Equatable {
    case idle
    case connecting(peerName: String)
    case failed(String)
}

enum NotificationPrompt: Equatable {
    /// macOS never asked yet.
    case enable
    /// Asked and denied: only System Settings can change it.
    case openSettings
}

/// Short status lines the card shows after a user action (the core words them).
struct CardNotices: Equatable {
    var clipboard: String?
    var ping: String?
    /// Belongs to the routed phone's card (legacy single-peer calls).
    var call: String?
    /// PROD-30: belongs to the card of the device the file was for.
    var files: FileSendFailure? = nil
}

/// PROD-30: a send that failed and why (the core words it), so no failure is silent.
struct FileSendFailure: Equatable {
    let deviceID: String
    let text: String
}

/// A paired device as Settings lists it.
struct PairedDevice: Equatable, Identifiable {
    let id: String
    let name: String
    /// QR Pairing v1 R4a / E5: Re-pair only for a phone this Mac authenticated over QR.
    let canRepair: Bool
    /// Another Mac (Mac-to-Mac pin): it cannot be re-paired in this version.
    let isMacPin: Bool
    /// Features the connected device turned off on its side.
    let offRemotely: Set<TelunFeature>
}

struct StillPairedDevice: Equatable {
    let deviceID: String
    let name: String
}

/// Notch N2: the transfer in progress, for its compact state (name, direction, percent).
struct FinishedSend: Equatable {
    let name: String
    let saved: Bool
}

struct TransferSummary: Equatable {
    let id: String
    let name: String
    let peerName: String
    let outgoing: Bool
    let percent: Int?

    /// The percent from a transfer status line ("Sending a.pdf → S23: 42% · 3 MB / …"); nil before
    /// the first progress update.
    static func percent(in status: String) -> Int? {
        // After the last byte the sender waits for the receiver's check ("Verifying a.pdf on S23…").
        if status.hasPrefix("Verifying") { return 100 }
        guard let range = status.range(of: #"(\d{1,3})%"#, options: .regularExpression) else { return nil }
        return Int(status[range].dropLast()).map { min(100, $0) }
    }
}

/// Notch: a phone notification (a message) that alerted on this Mac; `count` changes on every one.
/// App and sender only, never the text: the notch is seen across the room.
struct NotificationArrival: Equatable {
    let count: Int
    let appName: String
    let sender: String
}

/// Notch N2: text arrived on this Mac's clipboard from a device; `count` changes on every arrival.
struct ClipboardArrival: Equatable {
    let count: Int
    let deviceName: String
    /// A 2FA code or password: the notch says so, never the text, and that it clears in a minute.
    var sensitive: SensitiveClipKind? = nil
    /// For a sensitive one: when it arrived and the pasteboard's change count it left, so the overview shows it only while
    /// it is still there (a copy of anything else, or Telun's clear, ends it).
    var at = Date()
    var changeCount: Int? = nil

    /// The seconds until Telun clears it, or nil when it is not a sensitive clipboard still on the pasteboard.
    func sensitiveRemaining(now: Date = Date(), pasteboardChangeCount: Int) -> TimeInterval? {
        guard sensitive != nil, let changeCount, changeCount == pasteboardChangeCount else { return nil }
        let left = SensitiveClipboardExpiry.lifetime - now.timeIntervalSince(at)
        return left > 0 ? left : nil
    }
}

/// What a phone said about its alerts (`attention.state`) and where this Mac's request to it stands (OD-29).
struct PhoneAlertsInfo: Equatable {
    /// The phone's alerts go to this Mac.
    var here: Bool
    /// Why, only while they are here: using, fallback, call.
    var reason: String?
    /// The phone's setting; nil while it has not said.
    var auto: Bool?
    var request: AttentionRequestStatus?
}

struct AppState: Equatable {
    /// Set while this Mac's own key is lost or unusable (Reset Identity is the way out).
    var identityRecovery: MacIdentity.Status?
    var pairingFlow: PairingFlow = .idle
    /// Unresolved trust operations (a failed Forget, a refused Reset Identity). Shown next to the connection
    /// status, whatever the connection state is; only their own resolution or the user's Dismiss removes them.
    var trustWarnings: [TrustWarning] = []
    /// Connected devices first, then those that need attention (DeviceList order).
    var devices: [DeviceState] = []
    /// Names to pair again after Reset Identity.
    var devicesToPairAgain: [String] = []
    /// Devices that still list this Mac from an old pairing, by deviceID.
    var stillPairedThere: [StillPairedDevice] = []
    /// Discovered devices that are neither connected nor listed under Needs attention.
    var nearby: [DiscoveredPeer] = []
    var trustedDeviceIDs: Set<String> = []
    /// Mac notifications are wanted (feature on here and on the phone) but not authorized.
    var notificationPrompt: NotificationPrompt?
    var fileTransferCount = 0
    var fileTransferActive = false
    var activeTransfer: TransferSummary?
    /// Finished sends by row id: the file's name and whether the phone saved it.
    var finishedSends: [String: FinishedSend] = [:]
    var clipboardArrival: ClipboardArrival?
    var notificationArrival: NotificationArrival?
    var notificationStack = NotificationStack()
    /// Files received from phones, newest first (the panel lets you drag them out).
    var recentFiles: [RecentFile] = []
    /// Notch N3: the call that just ended or was missed (shown briefly).
    var finishedCall: FinishedRemoteCall?
    /// The routed phone's call (legacy single-peer); the card shows it only when it carries legacy features.
    var remoteCall: RemoteCallStatus?
    /// A phone asked this Mac to ring (Find).
    var macRinging = false
    var notices = CardNotices()
    var pairedDevices: [PairedDevice] = []
    var notificationsAuthorized = false
    var notificationPermissionDetermined = false
    var notificationHistory: [NotificationHistoryItem] = []
    /// The BLE transport is on in this Mac's settings.
    var bluetoothRunning = false
    /// Per phone that reports phone alerts (Phase 2): where they go and the setting.
    var phoneAlerts: [String: PhoneAlertsInfo] = [:]
    var summary = AppSummary(isConnected: false, headerSubtitle: "Ready on your local network", menuBarSymbol: "link.circle")

    var connectedDevices: [DeviceState] { devices.filter { $0.item.isConnected } }
    /// Facts before guesses (ux 2026-12-13: the refused-connections hint is listed after the others), otherwise in list order.
    var attentionDevices: [DeviceState] {
        devices.filter { !$0.item.isConnected && $0.item.needsAttention }.enumerated()
            .sorted { ($0.element.item.isHint ? 1 : 0, $0.offset) < ($1.element.item.isHint ? 1 : 0, $1.offset) }
            .map(\.element)
    }
    var routedDeviceID: String? { devices.first(where: \.isRouted)?.id }

    func device(_ deviceID: String) -> DeviceState? { devices.first { $0.id == deviceID } }
}

/// Everything the projector reads, as plain values taken from the core at one moment.
struct CoreSnapshot {
    var directory: [DeviceDirectoryEntry] = []
    var keptWithoutSession: Set<String> = []
    /// PROD-57: each phone's mode, the phones whose mode the phone chose, phones that turned Telun off, hidden quick actions.
    var connectionModes: [String: ConnectionMode] = [:]
    var modesByPeer: Set<String> = []
    var turnedOff: Set<String> = []
    var hiddenQuickActions: Set<DeviceCommand> = [.bluetoothOnly]
    var bleLinked: Set<String> = []
    var blocked: Set<String> = []
    var forgottenThere: Set<String> = []
    var forgotThisMac: Set<String> = []
    var identityLostThere: Set<String> = []
    var identityRecovery: MacIdentity.Status?
    var pairingState: PairingState = .idle
    var trustWarnings: [TrustWarning] = []
    var devicesToPairAgain: [String] = []
    var stillPairedThere: [String: String] = [:]
    var trustedDeviceIDs: Set<String> = []
    var repairable: Set<String> = []
    var linkCapabilitiesKnown: Set<String> = []
    var telemetry = DeviceTelemetryStore()
    /// deviceID -> metrics this Mac may show for it (PairingCoordinator.isTelemetryAvailable).
    var telemetryAllowed: [String: Set<TelemetryMetric>] = [:]
    var bleTransportRunning = false
    var phoneAlerts: [String: PhoneAlertsInfo] = [:]
    /// deviceID -> PairingCoordinator.connectionStatus(for:), taken only while BLE runs.
    var transport: [String: DeviceConnectionStatus] = [:]
    var fileTransferActive = false
    var mediaUnreachable: String?
    /// feature -> devices it is offered to now (PairingCoordinator.targets(for:)).
    var targets: [FeatureApplicability.Feature: Set<String>] = [:]
    /// deviceID -> features its card shows over the BLE link alone (PairingCoordinator.shownOnCard).
    var shownOnCard: [String: Set<FeatureApplicability.Feature>] = [:]
    /// Devices Find is ringing now.
    var ringing: Set<String> = []
    /// The device whose webcam is waiting, on or paused (PairingCoordinator.webcam).
    var webcamActive: Set<String> = []
    /// Labs ▸ Webcam on this Mac.
    var webcamEnabled = false
    var phoneAppsEnabled = false
    var screenShareEnabled = true
    /// Calls are on here and on the phone (PairingCoordinator.isFeatureAvailable(.calls)).
    var callsAvailable = false
    var notificationsAvailable = false
    var notificationsAuthorized = false
    var notificationPermissionDetermined = false
    var fileTransferCount = 0
    var activeTransfer: TransferSummary?
    /// Finished sends by row id: the file's name and whether the phone saved it.
    var finishedSends: [String: FinishedSend] = [:]
    var clipboardArrival: ClipboardArrival?
    var notificationArrival: NotificationArrival?
    var notificationStack = NotificationStack()
    var recentFiles: [RecentFile] = []
    var finishedCall: FinishedRemoteCall?
    var remoteCall: RemoteCallStatus?
    var macRinging = false
    var notices = CardNotices()
    var trustedDevices: [TrustedDeviceInfo] = []
    var macPins: Set<String> = []
    var remoteFeatures: [TelunFeature: Bool] = [:]
    var notificationHistory: [NotificationHistoryItem] = []
    var discovered: [DiscoveredPeer] = []
}

enum AppStateProjector {
    static func project(_ core: CoreSnapshot) -> AppState {
        let items = DeviceList.items(core.directory, bluetoothLinked: core.keptWithoutSession, blocked: core.blocked,
                                     forgottenThere: core.forgottenThere, forgotThisMac: core.forgotThisMac,
                                     identityLostThere: core.identityLostThere, modes: core.connectionModes,
                                     modesByPeer: core.modesByPeer, turnedOff: core.turnedOff)
        let routed = core.directory.first(where: \.isRouted)?.deviceID
        let devices = items.map { item in
            device(item, core: core, isRouted: item.deviceID == routed)
        }
        let shown = Set(items.map(\.deviceID))
        var state = AppState()
        state.identityRecovery = core.identityRecovery
        state.pairingFlow = switch core.pairingState {
        case .idle, .connected: .idle
        case let .connecting(name): .connecting(peerName: name)
        case let .failed(message): .failed(message)
        }
        state.devices = devices
        state.trustWarnings = core.trustWarnings
        // A-6: "pair again" is shown only when its action exists: Pair New Phone is disabled while this Mac's
        // identity is still lost, so the list waits until the reset has completed.
        state.devicesToPairAgain = core.identityRecovery == nil ? core.devicesToPairAgain : []
        state.stillPairedThere = core.stillPairedThere.sorted { $0.key < $1.key }.map { StillPairedDevice(deviceID: $0.key, name: $0.value) }
        state.nearby = nearbyWithoutGhosts(core.discovered, shown: shown)
        state.trustedDeviceIDs = core.trustedDeviceIDs
        if core.notificationsAvailable && !core.notificationsAuthorized {
            state.notificationPrompt = core.notificationPermissionDetermined ? .openSettings : .enable
        }
        state.fileTransferCount = core.fileTransferCount
        state.fileTransferActive = core.fileTransferActive
        state.activeTransfer = core.activeTransfer
        state.finishedSends = core.finishedSends
        state.clipboardArrival = core.clipboardArrival
        state.notificationArrival = core.notificationArrival
        state.notificationStack = core.notificationStack
        state.recentFiles = RecentFiles.existing(core.recentFiles)
        state.finishedCall = core.finishedCall
        state.remoteCall = core.remoteCall
        state.macRinging = core.macRinging
        state.notices = core.notices
        state.notificationsAuthorized = core.notificationsAuthorized
        state.notificationPermissionDetermined = core.notificationPermissionDetermined
        state.notificationHistory = core.notificationHistory
        state.bluetoothRunning = core.bleTransportRunning
        state.phoneAlerts = core.phoneAlerts
        // The remote grants are those of today's single connected session (as Settings showed them).
        let sessionDeviceID: String? = if case let .connected(deviceID, _) = core.pairingState { deviceID } else { nil }
        state.pairedDevices = core.trustedDevices.map { device in
            PairedDevice(id: device.id, name: device.name, canRepair: core.repairable.contains(device.id),
                         isMacPin: core.macPins.contains(device.id),
                         offRemotely: device.id == sessionDeviceID
                            ? Set(core.remoteFeatures.filter { !$0.value }.keys) : [])
        }
        state.summary = summary(core, connected: state.connectedDevices.map(\.item),
                                attentionCount: state.attentionDevices.count)
        return state
    }

    private static func device(_ item: DeviceListItem, core: CoreSnapshot, isRouted: Bool) -> DeviceState {
        let allowed = core.telemetryAllowed[item.deviceID] ?? []
        let values = core.telemetry[item.deviceID]
        func metric<Value>(_ kind: TelemetryMetric, _ value: Value?) -> Metric<Value> {
            guard allowed.contains(kind) else { return .off }
            return value.map(Metric.value) ?? .waiting
        }
        // Before: the panel's isEligible = a target now, or Bluetooth-only and shown from its last session.
        func eligible(_ feature: FeatureApplicability.Feature) -> Bool {
            core.targets[feature]?.contains(item.deviceID) == true ||
                item.bluetoothOnly && core.shownOnCard[item.deviceID]?.contains(feature) == true
        }
        let legacy = item.isConnected && (isRouted || item.bluetoothOnly)
        var commands: [DeviceCommand] = []
        if eligible(.clipboard) { commands.append(.clipboard) }
        if eligible(.files) { commands.append(.sendFiles) }
        if core.ringing.contains(item.deviceID) { commands.append(.stopRing) } else if eligible(.findDevice) { commands.append(.ring) }
        if eligible(.ping) { commands.append(.ping) }
        if legacy && core.callsAvailable { commands.append(.callFromClipboard) }
        if eligible(.linkToPhone) { commands.append(.linkToPhone) }
        // M2: no TelunFeature gate; this Mac's own switch (Features ▸ Screen sharing). The window waits for a
        // stream until Android starts one.
        if legacy && core.screenShareEnabled { commands.append(.screenShare) }
        // ux 2026-11-22: the routed phone's camera; Stop while it waits, runs or is paused.
        if legacy && (core.webcamEnabled || core.webcamActive.contains(item.deviceID)) {
            commands.append(core.webcamActive.contains(item.deviceID) ? .stopWebcam : .webcam)
        }
        // F5 (ux 2026-11-24): every connected phone's card, opening that phone.
        if item.isConnected && item.platform == .android && core.phoneAppsEnabled { commands += [.phoneApp, .messagesApp] }
        if item.isConnected { commands.append(.bluetoothOnly) } // PROD-57
        commands.removeAll { core.hiddenQuickActions.contains($0) }
        if item.mode == .disconnected { commands = [] } // nothing goes over a muted link
        let offered: [FeatureApplicability.Feature] = [.clipboard, .files, .findDevice, .ping, .linkToPhone]
        return DeviceState(
            item: item,
            canRepair: core.repairable.contains(item.deviceID),
            isRouted: isRouted,
            transport: core.bleTransportRunning ? core.transport[item.deviceID] : nil,
            bluetoothNote: item.mode == .bluetoothOnly
                ? "Bluetooth Only. Notifications, calls, clipboard, battery and Ring work; files and media need Wi‑Fi."
                : item.bluetoothOnly ? bluetoothOnlyNote(capabilitiesKnown: core.linkCapabilitiesKnown.contains(item.deviceID)) : nil,
            battery: metric(.battery, values?.battery),
            storage: metric(.storage, values?.storage),
            memory: metric(.memory, values?.memory),
            cpu: metric(.cpu, values?.cpu),
            temperature: metric(.temperature, values?.temperature),
            carriesLegacyFeatures: legacy,
            commands: commands,
            quickActionsTurnedOff: legacy && !offered.contains(where: eligible) && !core.callsAvailable
        )
    }

    private static func summary(_ core: CoreSnapshot, connected: [DeviceListItem], attentionCount: Int) -> AppSummary {
        let subtitle: String
        if core.identityRecovery != nil {
            subtitle = "Not connected · action needed on this Mac"
        } else {
            switch connected.count {
            case 0:
                switch attentionCount {
                case 0: subtitle = "Ready on your local network"
                case 1: subtitle = "Not connected · 1 device needs attention"
                default: subtitle = "Not connected · \(attentionCount) devices need attention"
                }
            case 1:
                if core.mediaUnreachable == connected[0].deviceID && !core.bleLinked.contains(connected[0].deviceID) {
                    subtitle = "Phone unreachable"
                } else {
                    subtitle = connected[0].bluetoothOnly ? "Connected over Bluetooth" : "Connected securely"
                }
            default:
                subtitle = "\(connected.count) devices connected"
            }
        }
        let symbol: String
        if !core.trustWarnings.isEmpty {
            // A-4: an unresolved trust operation is visible in the menu bar too (from the same list as the cards).
            symbol = "exclamationmark.triangle.fill"
        } else if core.fileTransferActive {
            symbol = "arrow.up.arrow.down.circle.fill"
        } else if case .connected = core.pairingState {
            symbol = "link.circle.fill"
        } else if !core.bleLinked.isEmpty {
            // BLE CONTROL PLANE: a phone reachable over its Bluetooth link alone is still connected.
            symbol = "link.circle.fill"
        } else {
            symbol = "link.circle"
        }
        return AppSummary(isConnected: !connected.isEmpty, headerSubtitle: subtitle, menuBarSymbol: symbol)
    }
}

/// Publishes the AppState of a PairingCoordinator. Recomputes after any change of the core, the
/// discovery or the settings (coalesced to one recompute per run-loop turn) and, while the panel is
/// visible and BLE runs, every 5 s for the time-based connection lines. Publishes only a changed state.
@MainActor
final class AppStateStore: ObservableObject {
    @Published private(set) var state = AppState()

    private let snapshot: () -> CoreSnapshot
    private var cancellables: Set<AnyCancellable> = []
    private var refreshScheduled = false
    private var tick: Timer?

    init(pairing: PairingCoordinator, discovery: BonjourDiscovery, settings: TelunSettings) {
        // The player's own state decides the card's player line (DeviceConnectionStatus.media).
        let mediaRemote = pairing.mediaRemote
        snapshot = { [weak pairing, weak discovery] in
            guard let pairing else { return CoreSnapshot() }
            return pairing.appStateSnapshot(discovered: discovery?.peers ?? [])
        }
        for publisher in [pairing.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                          discovery.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                          settings.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                          mediaRemote.objectWillChange.map { _ in () }.eraseToAnyPublisher()] {
            publisher.sink { [weak self] in self?.scheduleRefresh() }.store(in: &cancellables)
        }
        refresh()
    }

    /// objectWillChange fires before the change: read the core on the next run-loop turn.
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    func refresh() {
        let next = AppStateProjector.project(snapshot())
        if next != state { state = next }
    }

    /// The connection lines age with time (PeerReachability): refresh them while the panel shows them.
    func panelVisible(_ visible: Bool) {
        tick?.invalidate()
        tick = nil
        guard visible else { return }
        refresh()
        tick = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
}

/// What the UI may ask of the core (docs/ui-state-model.md "Actions"). Step 2: the card's commands.
@MainActor
protocol AppActions {
    /// Asks the phone to turn automatic switching on or off; it applies a "on" at once and asks its user about "off".
    func setPhoneAutoSwitching(_ on: Bool, phone deviceID: String)
    /// Asks the phone to send its alerts to this Mac.
    func sendAlertsHere(phone deviceID: String)
    func perform(_ command: DeviceCommand, on deviceID: String)
    /// Files dropped on a Telun drop target (corner drop, notch): sent to this device as they are.
    func sendFiles(_ urls: [URL], to deviceID: String)
    func disconnect(_ deviceID: String)
    /// PROD-57: Connect (Automatic on both devices) and any connection mode.
    func connect(_ deviceID: String)
    func setConnectionMode(_ mode: ConnectionMode, for deviceID: String)
    /// Telemetry is sampled only for the device the open panel shows (nil: none).
    func panelShows(_ deviceID: String?)
    func refreshNotificationAuthorization()
    func enableNotifications()
    func callAction(_ action: RemoteCallAction)
    /// The caller's name from the phone's contacts on this Mac (Phone & Messages), when known.
    func callerName(_ call: RemoteCallStatus) -> String?
    func stopLocalRinging()
    func showFileTransfers()
    func pair(_ peer: DiscoveredPeer)
    func dismissFailure()
    func dismissTrustWarning(_ id: String)
    func showQrPairing(repair deviceID: String?)
    func dismissPairAgain()
    func resetIdentity()
    /// Stops Find on one device, or on every device (nil) when Find is turned off.
    func stopFinding(_ deviceID: String?)
    func forget(_ deviceID: String)
    func announceDeviceName(_ name: String)
    func applyCallAppVisibility()
    func clearNotificationHistory()
    /// Labs, Phone & Messages turned off: windows close, the phone's data is dropped.
    func phoneAppsTurnedOff()
    /// Labs: ask a phone to let this Mac use Phone & Messages (its user decides), or turn it off for that phone.
    func requestPhoneApps(_ deviceID: String)
    func disablePhoneApps(_ deviceID: String)
    /// Setup guide / Settings: Bluetooth on or off, effective at once.
    func setBleTransportEnabled(_ enabled: Bool)
    /// PROD-10 notch stack: Dismiss also clears them on the phone.
    func dismissPhoneNotifications(_ items: [PhoneNotification])
    func openPhoneNotification(_ item: PhoneNotification)
    /// A click on a message in the notch: the app's click rule (a Mac app, a URL, the phone, ask).
    func clickPhoneNotification(_ item: PhoneNotification)
    func replyToPhoneNotification(_ item: PhoneNotification, text: String)
    /// Recently Received: off the list only, the files stay where they were saved.
    func removeRecentFiles(_ urls: [URL]?)
    /// "Clear now" on a received 2FA code or password (only if it is still on the clipboard).
    func clearSensitiveClipboard()
    func exportDiagnostics()
    func revealDiagnostics()
    func testBleLinks()
}

/// AppActions over today's PairingCoordinator, 1:1. A command that needs the TCP session keeps the
/// core's Wi-Fi alert when only the BLE link is up (`requireNetwork`), exactly as the card did.
@MainActor
struct PairingActions: AppActions {
    let pairing: PairingCoordinator

    func setPhoneAutoSwitching(_ on: Bool, phone deviceID: String) { pairing.requestPhoneAutoSwitching(on, of: deviceID) }

    func sendAlertsHere(phone deviceID: String) { pairing.requestAlertsHere(of: deviceID) }

    func perform(_ command: DeviceCommand, on deviceID: String) {
        switch command {
        case .clipboard: pairing.sendClipboard(to: deviceID)
        case .sendFiles: if pairing.requireNetwork(deviceID) { pairing.chooseAndSendFiles(to: deviceID) }
        case .ring: pairing.startFinding(deviceID)
        case .stopRing: pairing.stopFinding(deviceID)
        case .ping: if pairing.requireNetwork(deviceID) { pairing.sendPing(to: deviceID) }
        case .callFromClipboard: if pairing.requireNetwork(deviceID) { pairing.sendCallFromClipboard() }
        case .linkToPhone: if pairing.requireNetwork(deviceID) { pairing.quickActions.sendClipboardLink(to: deviceID) }
        case .screenShare: if pairing.requireNetwork(deviceID) { pairing.showScreenShareWindow() }
        case .webcam: if pairing.requireNetwork(deviceID) { pairing.requestWebcam() }
        case .stopWebcam: pairing.stopWebcam()
        case .phoneApp: pairing.showPhoneApp(on: deviceID)
        case .messagesApp: pairing.showMessagesApp(on: deviceID)
        case .bluetoothOnly: // PROD-57: toggles Bluetooth Only ↔ Automatic
            pairing.setConnectionMode(pairing.connectionModes.mode(of: deviceID) == .bluetoothOnly ? .automatic : .bluetoothOnly, for: deviceID)
        }
    }

    func connect(_ deviceID: String) { pairing.connect(deviceID: deviceID) }
    func setConnectionMode(_ mode: ConnectionMode, for deviceID: String) { pairing.setConnectionMode(mode, for: deviceID) }

    func sendFiles(_ urls: [URL], to deviceID: String) {
        guard pairing.requireNetwork(deviceID) else { return }
        for url in urls {
            // A folder goes whole (ux 2026-11-22); a package (.pages) is a file to the user, so not here.
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isPackage == true { pairing.sendPackage(url, to: deviceID) }
            else if values?.isDirectory == true { pairing.sendFolder(url, to: deviceID) }
            else { pairing.sendFile(url, to: deviceID) }
        }
    }

    func disconnect(_ deviceID: String) { pairing.disconnect(deviceID: deviceID) }
    func panelShows(_ deviceID: String?) { pairing.showTelemetry(for: deviceID) }
    func refreshNotificationAuthorization() { pairing.refreshNotificationAuthorization() }
    func enableNotifications() { pairing.enableNotifications() }
    func callAction(_ action: RemoteCallAction) { pairing.performRemoteCallAction(action) }
    func callerName(_ call: RemoteCallStatus) -> String? { pairing.callerName(call) }
    func stopLocalRinging() { pairing.stopLocalRinging() }
    func showFileTransfers() { pairing.showFileTransferWindow() }

    func pair(_ peer: DiscoveredPeer) {
        guard let host = peer.host, let port = peer.port else { return }
        pairing.pair(host: host, port: port, peerName: peer.deviceNameHint, deviceID: peer.deviceIDHint)
    }

    func dismissFailure() { pairing.dismissFailure() }
    func dismissTrustWarning(_ id: String) { pairing.dismissTrustWarning(id) }
    func showQrPairing(repair deviceID: String?) { pairing.showQrPairingWindow(repair: deviceID) }
    func dismissPairAgain() { pairing.dismissDevicesToPairAgain() }
    func resetIdentity() { pairing.resetIdentity() }

    func stopFinding(_ deviceID: String?) {
        if let deviceID { pairing.stopFinding(deviceID) } else { pairing.stopFinding() }
    }

    func forget(_ deviceID: String) { pairing.forget(deviceID: deviceID) }
    func announceDeviceName(_ name: String) { pairing.updateDeviceName(name) }
    func applyCallAppVisibility() { pairing.applyCallAppVisibility() }
    func clearNotificationHistory() { pairing.clearNotificationHistory() }
    func phoneAppsTurnedOff() { pairing.phoneAppsTurnedOff() }
    func requestPhoneApps(_ deviceID: String) { pairing.requestPhoneApps(deviceID) }
    func disablePhoneApps(_ deviceID: String) { pairing.disablePhoneApps(deviceID) }
    func setBleTransportEnabled(_ enabled: Bool) { pairing.setBleTransportEnabled(enabled) }
    func dismissPhoneNotifications(_ items: [PhoneNotification]) { pairing.dismissPhoneNotifications(items) }
    func openPhoneNotification(_ item: PhoneNotification) { pairing.openPhoneNotification(item) }
    func clickPhoneNotification(_ item: PhoneNotification) { pairing.clickPhoneNotification(item) }
    func replyToPhoneNotification(_ item: PhoneNotification, text: String) { pairing.replyToPhoneNotification(item, text: text) }
    func removeRecentFiles(_ urls: [URL]?) { pairing.removeRecentFiles(urls) }
    func clearSensitiveClipboard() { pairing.clearSensitiveClipboard() }
    func exportDiagnostics() { pairing.exportDiagnostics() }
    func revealDiagnostics() { pairing.revealDiagnosticsFolder() }
    func testBleLinks() { pairing.testBleLinks() }
}

/// The words of the phone alerts control (ux-designer 2026-12-25, spec OD-29). A declined request and an expired one read the same (R-T1).
enum PhoneAlertsText {
    static let elsewhere = "Phone alerts are on another Mac."
    static let autoCaption = "Alerts and calls go to the Mac you're using. Turn off to keep them on one Mac."

    static func here(reason: String?) -> String {
        switch reason {
        case "call": "Phone alerts come to this Mac. On a call here."
        case "using": "Phone alerts come to this Mac. You're using it."
        case "fallback": "Phone alerts come to this Mac. No Mac is in use, so this one is the default."
        default: "Phone alerts come to this Mac."
        }
    }

    static func status(_ request: AttentionRequestStatus?) -> String? {
        switch request {
        case .waiting: "Waiting for your phone to confirm."
        case .kept: "Your phone kept this setting."
        case nil: nil
        }
    }
}


/// The "Nearby" list: devices found on the network that are not paired. One listener owns one host and port, so adverts
/// that point at the same host and port are one device: leftovers of earlier runs (a phone that got a new id after a reset
/// keeps its old Bonjour registration until it expires) and an advert of a paired device are not new devices. Of several
/// unpaired adverts for one endpoint the last one in the list (the most recently resolved) is shown.
func nearbyWithoutGhosts(_ discovered: [DiscoveredPeer], shown: Set<String>) -> [DiscoveredPeer] {
    func endpoint(_ peer: DiscoveredPeer) -> String? {
        guard let host = peer.host, let port = peer.port else { return nil }
        return "\(host):\(port)"
    }
    func isShown(_ peer: DiscoveredPeer) -> Bool { peer.deviceIDHint.map(shown.contains) ?? false }
    let pairedEndpoints = Set(discovered.filter(isShown).compactMap(endpoint))
    var lastOfEndpoint: [String: String] = [:]
    for peer in discovered where !isShown(peer) {
        if let key = endpoint(peer) { lastOfEndpoint[key] = peer.serviceName }
    }
    return discovered.filter { peer in
        if isShown(peer) { return false }
        guard let key = endpoint(peer) else { return true }
        return !pairedEndpoints.contains(key) && lastOfEndpoint[key] == peer.serviceName
    }
}
