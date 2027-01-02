import AppKit
import Combine
import CryptoKit
import Foundation
import Network
import Security
import Carbon
@preconcurrency import UserNotifications
import UniformTypeIdentifiers

enum PairingState: Equatable {
    case idle
    case connecting(String)
    case connected(deviceID: String, peerName: String)
    case failed(String)
}

struct RemoteBatteryStatus: Equatable {
    let level: Int
    let isCharging: Bool
}

struct RemoteStorageStatus: Equatable {
    let usedBytes: Int64
    let totalBytes: Int64
}

struct RemoteMemoryStatus: Equatable {
    let usedBytes: Int64
    let totalBytes: Int64
}

enum RemoteCpuStatus: Equatable {
    case available(Int)
    case unavailable
}

enum RemoteTemperatureStatus: Equatable {
    case known(thermalState: String, celsius: Int?)
    case unavailable
}

// RemoteCallAction / RemoteCallStatus / CallRequestPayload live in Calls.swift.

struct FileTransferRow: Identifiable, Equatable {
    let id: String
    let name: String
    let status: String
    let active: Bool
    let startedAt: Date
    let retryable: Bool
    /// MD-6: the peer the transfer belongs to, and which way it goes.
    let deviceID: String
    let peerName: String
    let outgoing: Bool

    init(
        id: String,
        name: String,
        status: String,
        active: Bool,
        startedAt: Date = Date(),
        retryable: Bool = false,
        deviceID: String = "",
        peerName: String = "",
        outgoing: Bool = true
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.active = active
        self.startedAt = startedAt
        self.retryable = retryable
        self.deviceID = deviceID
        self.peerName = peerName
        self.outgoing = outgoing
    }
}

struct TrustedDeviceInfo: Identifiable, Equatable {
    let id: String
    let name: String
}

private struct BatteryPayload: Codable {
    let level: Int
    let isCharging: Bool
}

private struct TelemetryPayload: Codable {
    let version: Int
    var storageUsedBytes: Int64?
    var storageTotalBytes: Int64?
    var memoryUsedBytes: Int64?
    var memoryTotalBytes: Int64?
    var cpuPercent: Int?
    var cpuUnavailable: Bool?
    var thermalState: String?
    var temperatureCelsius: Int?
    var temperatureUnavailable: Bool?

    init(
        version: Int,
        storageUsedBytes: Int64? = nil,
        storageTotalBytes: Int64? = nil,
        memoryUsedBytes: Int64? = nil,
        memoryTotalBytes: Int64? = nil,
        cpuPercent: Int? = nil,
        cpuUnavailable: Bool? = nil,
        thermalState: String? = nil,
        temperatureCelsius: Int? = nil,
        temperatureUnavailable: Bool? = nil
    ) {
        self.version = version
        self.storageUsedBytes = storageUsedBytes
        self.storageTotalBytes = storageTotalBytes
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.cpuPercent = cpuPercent
        self.cpuUnavailable = cpuUnavailable
        self.thermalState = thermalState
        self.temperatureCelsius = temperatureCelsius
        self.temperatureUnavailable = temperatureUnavailable
    }
}

struct RemoteNotificationPayload: Codable {
    let packageName: String
    let applicationName: String
    let notificationId: String
    let title: String
    let text: String
    let timestamp: Int64
    let actions: [RemoteNotificationActionPayload]?
    let applicationIcon: String?
    let callType: String?
    let hasSound: Bool?
    let availableAudioRoutes: [String]?
    let bluetoothRouteName: String?
    /// TELUN NOTIFICATION++ RECONCILIATION: `true` = a re-post of an existing notification
    /// (reconnect/reconciliation) - replace it silently, no banner and no sound.
    let resync: Bool?
    /// With `resync`: it alerted on the phone while no Mac was connected (the notch says "N missed").
    let missed: Bool?
    /// TAP ROUTING POC: Android `Notification.shortcutId` (conversation id), when the app sets one.
    let conversationId: String?

    /// One validation for `notifications.post` over the TCP session and over the BLE link.
    static func parse(_ plaintext: Data) -> RemoteNotificationPayload? {
        guard let payload = try? JSONDecoder().decode(RemoteNotificationPayload.self, from: plaintext),
              !payload.packageName.isEmpty,
              !payload.applicationName.isEmpty,
              payload.callType == nil || normalizedRemoteCallType(payload.callType) != nil,
              !payload.title.isEmpty || !payload.text.isEmpty else { return nil }
        return payload
    }
}

struct RemoteNotificationActionPayload: Codable {
    let actionToken: String
    let title: String
    let allowsReply: Bool
}

struct NotificationReferencePayload: Codable {
    let notificationId: String

    /// One validation for `notifications.remove` / `.dismiss` references, over TCP and BLE.
    static func parse(_ plaintext: Data) -> NotificationReferencePayload? {
        guard let payload = try? JSONDecoder().decode(NotificationReferencePayload.self, from: plaintext),
              !payload.notificationId.isEmpty,
              payload.notificationId.count <= 512 else { return nil }
        return payload
    }
}

private struct FindDevicePayload: Codable {
    let alertId: String
}

private struct PingPayload: Codable {
    let version: Int
}

private struct RemoteScreenSharePayload: Codable {
    let version: Int
}

/// TELUN KVM KEYBOARD V1 (switch shortcut): fire-and-forget, no consent/negotiation needed (unlike
/// Remote Screen Share) - an old Android peer that doesn't understand "kvm.switchKeyboard" simply
/// ignores the unknown `kind`, the same backward-compatible fallback every other command kind gets.
private struct SwitchKeyboardPayload: Codable {
    let version: Int
}

private struct FeatureStatePayload: Codable {
    let version: Int
    let features: [String: Bool]
}

private func defaultRemoteFeatureState() -> [TelunFeature: Bool] {
    Dictionary(uniqueKeysWithValues: TelunFeature.allCases.map { ($0, featureEnabledByLegacyPeer($0)) })
}

private final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    var onDismiss: ((String, String) -> Void)?
    var onAction: ((String, String, String, String?) -> Void)?
    /// Plain click on the notification body: (notificationID, deviceID, content).
    var onOpen: ((String, String, UNNotificationContent) -> Void)?
    /// A click on a QR pairing banner: bring the QR window back.
    var onQrOpen: (() -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // A reconciliation re-post only refreshes Notification Center; it must never re-alert.
        if notification.request.content.userInfo["resync"] as? Bool == true {
            completionHandler([.list])
        } else {
            completionHandler([.banner, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        if response.notification.request.content.userInfo["qrPairing"] as? Bool == true {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier { onQrOpen?() }
            return
        }
        if let files = ReceivedFilesBatch.existingFiles(from: response.notification.request.content.userInfo) {
            let action = response.actionIdentifier
            DispatchQueue.main.async { ReceivedFilesBatch.handle(actionIdentifier: action, files: files) }
            return
        }
        guard let notificationID = response.notification.request.content.userInfo["androidNotificationId"] as? String,
              let deviceID = response.notification.request.content.userInfo["androidDeviceId"] as? String else { return }
        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            onDismiss?(notificationID, deviceID)
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            // Routed by NotificationActionRouting (per-app rules configured in Settings).
            onOpen?(notificationID, deviceID, response.notification.request.content)
        } else if response.actionIdentifier != UNNotificationDefaultActionIdentifier {
            let replyText = (response as? UNTextInputNotificationResponse)?.userText
            onAction?(notificationID, deviceID, response.actionIdentifier, replyText)
        }
    }
}

@MainActor
final class PairingCoordinator: ObservableObject {
    @Published private(set) var state: PairingState = .idle
    @Published private(set) var trustedDeviceIDs: Set<String>
    /// Paired devices whose last authenticated confirm proved a key other than their pin. Shown in the
    /// device list; nothing is offered for them except Forget (a pin never changes over the network).
    @Published private(set) var blockedDeviceIDs: Set<String> = []
    /// TLS-30: devices that forgot this Mac (said so) or may have (keep refusing it). See `ForgottenThere`.
    @Published private(set) var forgottenThere = ForgottenThere()
    var forgottenThereDeviceIDs: Set<String> { forgottenThere.suspected }
    var forgotThisMacDeviceIDs: Set<String> { forgottenThere.confirmed }
    /// Paired here, but the device says it lost its own security key (`identity_lost`): listed with
    /// "open Telun on it". Unauthenticated, so it only explains why nothing connects.
    @Published private(set) var peerIdentityLostDeviceIDs: Set<String> = []
    /// Unknown here, but the device still has an old pairing with this Mac (deviceId → name).
    @Published private(set) var stillPairedThere: [String: String] = [:]
    /// Names of the devices this Mac was paired with before Reset Identity (in memory only, no trust).
    @Published private(set) var devicesToPairAgain: [String] = []
    /// Set when this Mac's own identity is lost or unusable (MacIdentity.recoveryReason): only then is
    /// Reset Identity offered. Never set by anything a peer sends.
    @Published private(set) var identityRecovery: MacIdentity.Status? {
        // QR §6.1 / R6: any change of this Mac's identity status ends a QR offer or session.
        didSet { if identityRecovery != oldValue { qrInvalidate(.identityChanged) } }
    }
    @Published private(set) var clipboardStatus: String? = nil
    /// Notch N2: the last clipboard that arrived from a device (UI signal only).
    @Published private(set) var clipboardArrival: ClipboardArrival?
    /// Notch: the last phone notification that alerted here (UI signal only; app and sender).
    @Published private(set) var notificationArrival: NotificationArrival?
    /// PROD-10: the phones' notification shades as they are now, for the notch overview. A projection
    /// of notificationDomain, rebuilt after every domain event; never written anywhere else.
    @Published private(set) var notificationStack = NotificationStack()
    /// REMOTE NOTIFICATION DOMAIN (plan spec remote-notification-model.md): the one source of truth on
    /// this Mac for mirrored notifications and the user's dismissals. Notification Center, the notch
    /// stack, the call card and history are its projections (applyNotificationEvent).
    private var notificationDomain = NotificationDomain()
    private let dismissIntentStore = DismissIntentStore(defaults: .standard)
    /// Messages marked `missed` in the current reconciliation burst, said once when it settles.
    private var missedBurst: [(app: String, sender: String)] = []
    private var missedBurstWork: DispatchWorkItem?
    /// The panel's "Recently Received" (UI signal; the files themselves stay where they were saved).
    @Published private(set) var recentFiles: [RecentFile] = []

    /// nil: clear the list. The files themselves are not touched.
    func removeRecentFiles(_ urls: [URL]?) {
        recentFiles = urls.map { gone in recentFiles.filter { !gone.contains($0.url) } } ?? []
    }
    /// MD-4c: the latest telemetry of each peer, keyed by deviceId (never by routing).
    @Published private(set) var telemetry = DeviceTelemetryStore()
    @Published private(set) var notificationsAuthorized = false
    @Published private(set) var notificationPermissionDetermined = false
    @Published var fileTransferStatus: String? = nil
    /// PROD-30: the latest failed send; fileTransferStatus alone is read by no UI.
    @Published private(set) var fileSendFailure: FileSendFailure?
    private lazy var briefFileFailure = BriefValue<FileSendFailure> { [weak self] in self?.fileSendFailure = $0 }
    private var lastFileSendFailureAlert: [String: TimeInterval] = [:]
    @Published private(set) var fileTransferActive = false
    @Published private(set) var fileTransfers: [String: FileTransferRow] = [:]
    /// This Mac is ringing (Find Device), while at least one peer that asked for it remains.
    @Published private(set) var macRinging = false
    /// MD-3: Find Device state per device (who rings for us, who asked us to ring).
    @Published private(set) var find = FindDeviceState()
    /// MD-3: Ping requests per device.
    @Published private(set) var pings = PingRequests()
    /// Bumped whenever any device's session, capabilities or grants change, so device pickers
    /// (Ping/Find targets) refresh even for devices that are not the routed one.
    @Published private(set) var deviceDirectoryRevision = 0
    @Published private(set) var remoteFeatures = defaultRemoteFeatureState()
    @Published private(set) var notificationHistory: [NotificationHistoryItem] = []
    @Published var remoteCall: RemoteCallStatus? {
        // The Phone window shows the call too (an in-call screen while it lasts).
        didSet { if oldValue != remoteCall { phoneApps.callChanged(remoteCall) } }
    }
    /// CALLS MVP A: the short "Call ended" / "Missed call" card (Calls.swift finishRemoteCall).
    @Published var finishedRemoteCall: FinishedRemoteCall?
    /// Reskin N3: true while the notch island shows calls (then the call overlay stays hidden).
    var callOverlayDeferredToNotch: (() -> Bool)?
    /// PROD-10, owner 2026-11-26 (TLN-0010): with the notch on, notifications live in the notch and
    /// nowhere else - never a Notification Center banner, wherever the notch is or isn't seen. Only
    /// the notch turned off in Settings sends them to Notification Center.
    private var notchShowsMoments: Bool { settings.notchIslandEnabled }
    @Published var callOverlayExpanded = false
    @Published private(set) var callStatus: String?
    /// S4 (security review 2026-11-25): only the phone a call request went to answers it.
    private lazy var callDialer = CallDialer { [weak self] in self?.callStatus = $0 }
    @Published private(set) var pingStatus: String?
    let quickActions = QuickActions()
    let mediaController = MediaController()
    let mediaRemote = MediaRemoteController()
    let shortcuts = ShortcutSettings()
    let notificationActions = NotificationActionSettings()
    /// CALLS MVP A: per-app "Show calls from this app" (features/calls/macos/CallAppSettings.swift).
    let callApps = CallAppSettings()
    // M1: transport/security/lifecycle foundation only - no TelunFeature gate yet (that's M3), no
    // encoder/decoder/KVM consumer wired up yet (M2/M4/M5).
    lazy var videoChannel = VideoChannelController(
        available: { [weak self] in
            guard let self else { return false }
            if case .connected = self.state { return true }
            return false
        },
        send: { [weak self] kind, payload in self?.sendQuickPayload(kind: kind, payload: payload) == true },
        // Video, KVM and screen streaming are off for the first release (owner 2026-12-13): their sockets were keyed by the V1
        // session key, which is gone (TLS step 5). A key from the TLS session (exporter) is a later step; until then no channel opens.
        channelKeyProvider: { nil },
        sessionIdProvider: { [weak self] in self?.activeSession?.id },
        remoteHostProvider: { [weak self] in self?.activeSession?.remoteHost }
    )
    // M2: adapts the verified ~/screen-poc-mac decode/display pipeline onto the video channel above.
    let screenStreamDecoder = ScreenStreamDecoder()

    var trustedDevices: [TrustedDeviceInfo] {
        registry.devices.map { device in
            TrustedDeviceInfo(id: device.id, name: device.name)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private let deviceID: String
    private var deviceName: String
    let settings: TelunSettings
    private let identity: MacIdentity
    // MULTI-DEVICE CORE (DeviceCore.swift): trust + presence per deviceId and one independent
    // PeerSession per device. Nothing below the routing seam is limited to a single peer.
    private let registry: DeviceRegistry
    /// L-1: a pin written at Accept that no `pair.done` confirmed yet; survives a crash of this Mac.
    private let unconfirmedPin = UnconfirmedTlsPin()
    let peers: PeerSessionManager<Session>
    /// COMPATIBILITY SEAM. Today's features are single-peer, so they use `activeSession`: the session
    /// of the routed device (`DeviceRouting.activePeer`). This is routing only - inactive sessions
    /// stay connected and authenticated and keep their own capabilities. Migrating a feature to
    /// multi-device means replacing its `activeSession` with `send(to:kind:payload:)` /
    /// `peers.connectedSession(for:)` and reading the sender with `peers.connectedDeviceID(of:)`.
    private(set) var activePeerID: String?
    private var activeSession: Session? { activePeerID.flatMap { peers.session(for: $0) } }
    /// MD-1: per-device lifecycle events (session started/ended, authorization changed).
    let peerLifecycle = PeerLifecycle()
    /// Device-addressed features (MD-3) drop a device's state only when that device's session ends.
    private var featureLifecycle: FeatureLifecycleHandler?
    let localProfile: DeviceProfile
    private var authorizationSnapshot: (global: [TelunFeature: Bool], perDevice: [String: [TelunFeature: Bool]])
    /// The transient status line: connection errors and the like. An UNRESOLVED trust operation (a failed Forget,
    /// a refused Reset Identity) is not kept here but in `trustWarnings`, which nothing else clears.
    private var failureMessage: String?
    /// Warnings about unresolved trust operations (TrustLifecycle). Shown next to the connection status, never
    /// instead of it, whatever the connection state is.
    @Published private(set) var trustWarnings: [TrustWarning] = []
    /// C2.4: this Mac's identity as the TLS layer sees it (ACTIVE / ROTATING / RECOVERY_REQUIRED). Whatever creates a TlsConnectionRegistry takes `tlsIdentity.liveKeyIfActive` as its
    /// live identity and builds signers with this lifecycle.
    let tlsIdentity: TlsIdentityLifecycle
    /// The TLS connection registry, once something creates one (nil today: no TLS listener or dialer exists yet). Forget and Reset Identity end its sessions.
    var tlsSessions: TlsSessionTerminating?
    /// Forget, Reset Identity and trust recovery, with this coordinator's side effects injected.
    private lazy var trustLifecycle: TrustLifecycle = {
        var effects = TrustLifecycle.Effects()
        effects.qrDeviceForgotten = { [weak self] deviceID in
            guard let self else { return }
            // QR R6: Forget of a repair target ends that offer (a locked session gets its reject first).
            performQrInvalidation(qrResponder.deviceForgotten(deviceID))
        }
        effects.resetDeviceState = { [weak self] in self?.resetDeviceState($0) }
        effects.endSession = { [weak self] deviceID in
            guard let self else { return }
            // Its TLS sessions end in the same step (TlsConnectionRegistry also refuses them at its use gate).
            tlsSessions?.abort(peer: deviceID)
            guard let current = peers.session(for: deviceID) else { return }
            endSession(current, scheduleReconnect: false)
        }
        effects.invalidateQrOffers = { [weak self] in self?.qrInvalidate(.identityChanged) }
        effects.endAllTlsSessions = { [weak self] in self?.tlsSessions?.abortAll() }
        effects.rotateIdentity = { [weak self] in
            guard let self else { return false }
            // C2.4: the TLS identity lifecycle goes ROTATING first (nothing new is authorized with the old key), every TLS handshake and session ends, the key is replaced, the
            // new one is verified, and only then is the identity ACTIVE again. A failure ends in RECOVERY_REQUIRED, never back in ACTIVE.
            return tlsIdentity.rotate(
                abortSessions: { self.tlsSessions?.abortAll() },
                replace: { self.identity.resetForRecovery() ? self.identity.tlsIdentityRead() : .unavailable },
                prove: { key in IdentityProof.roundTrip(publicKey: key) { self.identity.signNonInteractive($0) } }) == .completed
        }
        effects.identityRotationFailed = { [weak self] in
            guard let self else { return }
            identityRecovery = identity.recoveryReason
            failureMessage = "Could not reset this Mac's identity. Try again after unlocking."
        }
        effects.identityRecovered = { [weak self] in
            self?.identityRecovery = nil
            self?.failureMessage = nil
        }
        effects.devicesToPairAgain = { [weak self] in self?.devicesToPairAgain = $0 }
        effects.trustedSetChanged = { [weak self] in
            guard let self else { return }
            trustedDeviceIDs = registry.trustedDeviceIDs
        }
        effects.runDeferredConsumers = { [weak self] in self?.runDeferredTrustConsumers() }
        // L3: BLE-only peers are reconsidered now, not at the next discovery or sleep event.
        effects.bleReconsider = { [weak self] in self?.bleCentral?.peersChanged() }
        effects.trustReadable = { [weak self] in
            guard let self else { return }
            if failureMessage == Self.trustUnreadableMessage { failureMessage = nil }
        }
        effects.refresh = { [weak self] in self?.refreshState() }
        let lifecycle = TrustLifecycle(registry: registry, productName: ProductName.display, effects: effects)
        lifecycle.onWarningsChanged = { [weak self] in self?.trustWarnings = $0 }
        return lifecycle
    }()
    private var discoveryCancellable: AnyCancellable?
    /// Discovery, for re-resolving a peer's service after a failed connect (endpoint refresh).
    private weak var discovery: BonjourDiscovery?
    private var settingsCancellable: AnyCancellable?
    private var routingCancellable: AnyCancellable?
    private var calendarTitlesCancellable: AnyCancellable?
    /// PROD-57: state and requests of the Control Center toggles; nil without an app group (tests, ad-hoc builds).
    private var controlCenter: ControlCenterBridge?
    private var controlCenterCancellable: AnyCancellable?
    /// The "Connect to …?" confirmation of a Control Center request is open (review N2).
    private var controlCenterConfirming = false
    private var notificationIntentTimer: Timer?
    private var reconnectWork: [String: DispatchWorkItem] = [:]
    /// The TLS control connection: the only transport to a phone (TLS step 5).
    private var tlsControl: TlsControlTransport?
    private var reconnectAttempts: [String: Int] = [:]
    /// TLS-30: how long a Forget waits for the device to close the session after its `trust.forgotten` notice.
    static let forgetNoticeTimeout: TimeInterval = 2
    /// TLS-30: Forgets waiting for their notice.
    private var pendingForgets = PendingForgets()
    private var lastEndpoints: [String: (host: String, port: Int, name: String)] = [:]
    /// ENDPOINT REFRESH (audit C-01): the host of each device's dial in flight, for its attempt end.
    private var dialledHosts: [String: String] = [:]
    /// C-06: the endpoint hosts of the last discovery pass, per device, and when a new one last replaced a pending retry.
    private var discoveredEndpoints: [String: Set<String>] = [:]
    private var newEndpointBypassAt: [String: Date] = [:]
    /// Review L-1: when a dial to an old address was last ended for a new hotspot address or network.
    private var lastAbandonAt: [String: Date] = [:]
    /// C-07 (review S-2, QA RR1): the reasons of a burst of wake / network events, handled once.
    private var pendingConnectivityReasons: [String] = []
    private lazy var briefPing = BriefValue<String> { [weak self] in self?.pingStatus = $0 }
    private var remoteFeatureStateReceived = false
    /// MD-5: clipboard sends per (deviceId, messageId).
    @Published private(set) var clipboardSends = ClipboardSends()
    /// TELUN KVM COPY/PASTE INTEGRATION: lets a caller of `sendClipboard(completion:)` (namely
    /// Command+V during KVM - see `onPasteRequested`) know once the sync has definitely either
    /// succeeded or failed, so it can safely follow up with a KEY(Ctrl+V) forward to Android without
    /// racing the clipboard update across the separate control/input TCP channels. MD-5: one
    /// completion per send, keyed like the send itself.
    private var clipboardCompletions: [ClipboardSends.Key: (Bool) -> Void] = [:]
    private let notificationPresenter = NotificationPresenter()
    private let notificationCategories = NotificationCategoryBook()
    private let notificationSyncAssembler = NotificationSyncAssembler()
    // When each Telun request identifier was last (re)posted to Notification Center - Clear All
    // inference settles after posts (getDeliveredNotifications lags behind add()).
    private var notificationPostedAt: [String: Date] = [:]
    // MD-6: every transfer belongs to one peer and is keyed (deviceId, transferId).
    var incomingFiles = FileTransferTable<IncomingFileTransfer>()
    /// Devices whose last received file finished while more of their files were still coming.
    private var receivingMore: Set<String> = []
    var incomingSyncAssets: [FileTransferKey: (assetKey: String, isVideo: Bool)] = [:]
    /// M1: the latest received-files notification, extended while files keep arriving from one device.
    private var receivedFilesBatch: ReceivedFilesBatch?
    var outgoingFiles = FileTransferTable<OutgoingFileTransfer>()
    /// The source of each outgoing transfer, kept for Retry (to the same peer).
    var outgoingFileSources: [FileTransferKey: URL] = [:]
    /// Files being hashed before their offer goes out, each bound to the peer chosen for it.
    private var filePreparations: [UUID: (deviceID: String, cancellation: FileCancellationToken)] = [:]
    private var fileTransferWindow: FileTransferWindowController?
    private var screenShareWindow: ScreenShareWindowController?
    /// Webcam POC (ux 2026-11-22): the phone's camera in its own window, which sends no input.
    private var webcamWindow: ScreenShareWindowController?
    private var webcamOrientation: Int64 = 0
    /// The routed phone's webcam as it last reported it (webcam.state); nil when off and nothing to say.
    @Published private(set) var webcam: WebcamStatus?
    private let webcamControls = WebcamControlsModel()
    /// Labs, Phone & Messages: the routed phone's contacts, calls and SMS (memory only), and the calendar.
    let phoneApps = PhoneAppsStore()
    let calendarAvailability = CalendarAvailability()
    private var phoneAppsWindowsStorage: PhoneAppsWindows?
    private var phoneAppsWindows: PhoneAppsWindows {
        if let windows = phoneAppsWindowsStorage { return windows }
        let windows = PhoneAppsWindows(store: phoneApps, calendar: calendarAvailability) { [weak self] in
            PhoneAppsActions(dial: { number, sim in
                self?.phoneApps.startedDialing(number)
                self?.sendCall(number, subID: sim, to: self?.phoneApps.boundPhone)
            }, message: { self?.showMessagesApp(address: $0) }, callAction: { self?.performRemoteCallAction($0) })
        }
        windows.choices = { [weak self] in
            guard let self else { return [] }
            let choices = self.phoneAppsChoices()
            // TLN-0021: a paired device left out of the picker is said, with what its platform looked like.
            let shown = Set(choices.map(\.deviceID))
            for id in self.registry.trustedDeviceIDs where !shown.contains(id) {
                self.diagnostics.record(category: "phone_apps", event: "picker_left_out", outcome: "not_android", peer: id,
                                        data: ["record": self.registry.device(id)?.platform, "advert": self.registry.presence[id]?.platform])
            }
            return choices
        }
        windows.choose = { [weak self] in self?.choosePhoneAppsPhone($0) }
        phoneAppsWindowsStorage = windows
        return windows
    }
    private var webcamRequestGeneration = 0
    // Accessed from the call-domain extension in Calls.swift, hence not `private`.
    lazy var callOverlayWindow = CallOverlayWindowController(pairing: self)
    var hiddenCallOverlayIdentity: String?
    var audibleCallIdentity: String?
    var callPhases = RemoteCallPhaseTracker()
    var finishedCallWorkItem: DispatchWorkItem?
    var pendingCallFinish: (identity: String, work: DispatchWorkItem)?
    var cancelledFileTransfers = CancelledFileTransfers()
    private var findDeviceSound: NSSound?
    /// Battery last sent to each peer (sent on change to every connected peer that grants it).
    private var lastSentBattery: [String: LocalBatteryStatus] = [:]
    private var previousCpuSample: CpuSample?
    // Storage/memory/CPU/temperature are on-demand only, battery-conscious: nothing is sampled or
    // sent while no peer displays this Mac. A peer's open panel subscribes; closing it unsubscribes.
    // MD-4c: subscribers are per peer; each gets the values every ~3s over telemetry.update.
    private var telemetrySubscribers = TelemetrySubscribers()
    private var telemetrySamplingWorkItem: DispatchWorkItem?
    /// MD-4c display side: the peer our own panel shows (survives that peer's reconnects).
    private var telemetrySubscription = TelemetrySubscription()
    // PERSISTENT DIAGNOSTICS V1: every event also goes to rotating JSONL files in
    // ~/Library/Application Support/Telun/Diagnostics.
    let diagnostics = TelunDiagnostics(log: DiagnosticLog())
    /// Observation only (never drives connections): network path and sleep/wake for diagnostics.
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    /// The current network's gateways: only a signal that the network changed (HOTSPOT), never dialled.
    private var pathGateways: [String] = []
    /// HOTSPOT: the hotspot addresses each phone announced over its link (`net.hotspot`), and the dials made to one of them.
    private var hotspotAddresses: [String: [String]] = [:]
    private var hotspotDialsInFlight: Set<String> = []
    /// Permanent refusals at an announced address (review S-4) and when the phone's link went away (review S-3).
    private var hotspotRefusals: [String: Int] = [:]
    private var hotspotLinkLostAt: [String: Date] = [:]
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var attentionObservers: [NSObjectProtocol] = []
    private var attentionTimer: Timer?
    /// What the user copies goes to the phone by itself (ClipboardAutoSend.swift).
    var clipboardAutoSendGate = ClipboardAutoSendGate(changeCount: NSPasteboard.general.changeCount, now: ProcessInfo.processInfo.systemUptime)
    private var clipboardWatchTimer: Timer?
    private var clipboardAutoSendQueue = ClipboardAutoSendQueue()
    /// A received 2FA code or password leaves this Mac's clipboard after a minute (SensitiveClipboard.swift).
    let sensitiveClipboardExpiry = SensitiveClipboardExpiry()
    /// Phase 2: what this Mac reports about itself and its claims (AttentionReporter.swift). Memory only.
    private lazy var attentionReporter: AttentionReporter = makeAttentionReporter()
    private let presenceTracker = PresenceTracker()
    private let presenceDebouncer = PresenceDebouncer()
    private var presenceFlushArmed = false
    private let peerDialsFallback = PeerDialsFallback()
    private let reconnectDecisions = ReconnectDecisionLog()
    // CONNECTIVITY DIAGNOSTICS V1: per-peer outages, the last one kept across app restarts.
    private let diagnosticWrites: DiagnosticWriteCounter
    private let linkOutages: LinkOutageTracker
    // R3a SHADOW RETRY POLICY: predicts what a candidate retry policy would do. Fed from the real
    // connection paths below; its verdicts are never read back, so connection behavior is unchanged.
    private lazy var retryShadow = RetryShadow(
        store: UserDefaultsShadowStore(),
        writes: diagnosticWrites,
        diagnosticsTotal: { [diagnostics] in diagnostics.recordedTotal },
        record: { [diagnostics] event, outcome, peer, attempts in
            diagnostics.record(category: "shadow", event: event, outcome: outcome, peer: peer, attempts: attempts,
                               kind: TelunDiagnosticEvent.kindPrediction)
        },
        onAttempt: { [diagnostics] entry in
            diagnostics.record(category: "attempt", event: entry.event, outcome: entry.result, peer: entry.peer,
                               durationMs: entry.durationMs, attempt: entry.n, session: entry.session, data: entry.facts)
        }
    )
    private let notificationHistoryStore: NotificationHistoryStore

    init(local: LocalDevice, settings: TelunSettings) {
        let diagnosticWrites = DiagnosticWriteCounter()
        self.diagnosticWrites = diagnosticWrites
        linkOutages = LinkOutageTracker(store: CountingOutageStore(UserDefaultsOutageStore(), counter: diagnosticWrites))
        self.deviceID = local.deviceID
        self.deviceName = local.name
        self.settings = settings
        authorizationSnapshot = (settings.globalFeatures, settings.deviceFeatures)
        localProfile = DeviceProfile(platform: DevicePlatform(hint: local.platform), kind: DeviceKind(hint: local.deviceType))
        let notificationHistoryStore = NotificationHistoryStore()
        self.notificationHistoryStore = notificationHistoryStore
        if settings.notificationHistoryEnabled {
            notificationHistory = notificationHistoryStore.load()
        }
        identity = local.identity
        // Eager (C2.7, K15): an interrupted rotation is resolved before anything can read the lifecycle, not at first use.
        let tlsIdentityOwner = local.identity
        tlsIdentity = TlsIdentityLifecycle(read: { tlsIdentityOwner.tlsIdentityRead() }, store: KeychainRotationStore(),
                                          prove: { key in IdentityProof.check(publicKey: key) { tlsIdentityOwner.signNonInteractive($0) } })
        // S-1: the per-device grants are removed inside Forget's durable sequence (before its revocation entry is cleared), not only by a later effect.
        let registry = DeviceRegistry(trust: MacTrustRegistry(devicePurge: { id in MainActor.assumeIsolated { settings.removeDevice(id) } },
                                                                        devicesWithState: { MacTrustRegistry.deviceIDsWithGrants(in: .standard) }))   // TelunSettings reads and writes `.standard`
        self.registry = registry
        peers = PeerSessionManager(localDeviceID: local.deviceID)
        trustedDeviceIDs = registry.trustedDeviceIDs
        // N4 F1: an unreadable trust state is UNKNOWN, not "no trusted device". The consumers below prune or
        // mark migrations done on the strength of that set, so they get nil and do nothing until the state is
        // readable (see `runDeferredTrustConsumers`).
        let knownTrusted = registry.knownTrustedDeviceIDs
        trustConsumersDeferred = knownTrusted == nil
        settings.migratePreferredDevice(trustedDeviceIDs: knownTrusted)
        // BLE CONTROL PLANE (D1): each phone's last-session capabilities survive a restart.
        linkCapabilities = LinkCapabilities(defaults: .standard, trustedDeviceIDs: knownTrusted)
        // REMOTE NOTIFICATION DOMAIN: the user's dismissals survive a restart (spec §6); expired ones go.
        notificationDomain = NotificationDomain(intents: dismissIntentStore.load(trustedDeviceIDs: knownTrusted), now: Date())
        identityRecovery = local.identity.recoveryReason
        notificationPresenter.onDismiss = { [weak self] notificationID, deviceID in
            Task { @MainActor [weak self] in
                // Already forwarded as notifications.dismiss - never include it in a Clear All.
                self?.clearAllDetector.noteExplainedRemoval([remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: notificationID)], at: Date())
                self?.dismissRemoteNotifications([NotificationIdentity(deviceID: deviceID, notificationID: notificationID)])
            }
        }
        notificationPresenter.onOpen = { [weak self] notificationID, deviceID, content in
            Task { @MainActor [weak self] in
                self?.handleNotificationClick(notificationID, deviceID: deviceID, content: content)
            }
        }
        notificationPresenter.onQrOpen = { [weak self] in
            Task { @MainActor [weak self] in self?.qrWindow?.show(title: self?.qrWindow?.window?.title ?? "Pair New Phone") }
        }
        notificationPresenter.onAction = { [weak self] notificationID, deviceID, actionToken, replyText in
            Task { @MainActor [weak self] in
                self?.performAndroidNotificationAction(
                    notificationID,
                    deviceID: deviceID,
                    actionToken: actionToken,
                    replyText: replyText
                )
            }
        }
        notificationCategories.installFixed([
            UNNotificationCategory(identifier: NotificationCenterContent.phoneCategory, actions: [], intentIdentifiers: [],
                                   options: [.customDismissAction]),
        ] + ReceivedFilesBatch.categories)
        UNUserNotificationCenter.current().delegate = notificationPresenter
        refreshNotificationAuthorization()
        diagnostics.recordStart(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            platformVersion: "macos_\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)_\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion)",
            extra: AppStateSnapshot.device().merging(AppStateSnapshot.facts()) { a, _ in a }
        )
        startDiagnosticObservers()
        rollbackPinUnconfirmedBeforeRestart()
        startQrObservers()
        startAttentionReporting()
        startClipboardAutoSend()
        startBleTransportIfEnabled()
        startTlsControl()
        // F-B4: a Forget that a restart could not finish is shown again, derived from the revocation ledger.
        trustLifecycle.deriveWarningsFromLedger()
        // MD-7: handoff cards and links are per peer (applicability per deviceId, addressed sends).
        quickActions.receivable = { [weak self] in self?.applicability(of: .webHandoff, with: $0, localIsSource: false) == .offered }
        quickActions.sendable = { [weak self] in self?.applicability(of: .linkToPhone, with: $0, localIsSource: true) == .offered }
        quickActions.granted = { [weak self] in self?.settings.isEnabled(.links, for: $0) == true }
        quickActions.peerName = { [weak self] in self?.displayName($0) ?? "Android" }
        quickActions.send = { [weak self] in self?.sendQuickPayload(kind: $0, payload: $1, to: $2) == true }
        mediaController.allowed = { [weak self] in
            guard let self, case .connected = self.state else { return false }
            return self.isFeatureAvailable(.media)
        }
        mediaController.onState = { [weak self] in
            _ = self?.sendQuickPayload(kind: "media.state", payload: $0)
        }
        // MD-10: per phone - the receive path checks the sender, commands check their phone.
        mediaRemote.allowed = { [weak self] in self?.settings.isEnabled(.media, for: nil) == true }
        mediaRemote.reportResult = { [weak self] event, outcome in
            guard let self else { return }
            self.diagnostics.record(category: "media", event: event, outcome: outcome, peer: self.mediaRemote.deviceID)
        }
        mediaRemote.sendAction = { [weak self] action, value, generation, deviceID in
            guard let deviceID, let self else { return nil }
            return self.sendMediaRemoteAction(action: action, value: value, generation: generation, to: deviceID)
        }
        // Copies a previous run made for sending (zips, iWork exports) go at launch (review S1).
        DispatchQueue.global(qos: .utility).async { FolderSend.removeLeftoverCopies() }
        videoChannel.onVideoFrame = { [weak self] frame in
            DispatchQueue.main.async {
                guard let self else { return }
                // Webcam POC: the phone says in the stream id which way up and mirrored the picture
                // is (bit 1: half a turn, bit 2: mirror); Screen Share always sends 0.
                if frame.streamId != self.webcamOrientation {
                    self.webcamOrientation = frame.streamId
                    self.applyWebcamTransform()
                }
                self.screenStreamDecoder.handle(frame)
            }
        }
        videoChannel.onVideoOffer = { [weak self] source in
            DispatchQueue.main.async {
                guard let self else { return }
                if source == "camera" {
                    // Only a webcam this Mac asked for, or one the user started on the phone with
                    // Webcam on in Labs here; anything else is refused (review 2026-11-23, W1).
                    guard self.webcam != nil || self.webcamLabsEnabled else { self.videoChannel.stopVideo(); return }
                    self.showWebcamWindow()
                } else if !LabsBuild.enabled {
                    // REL-29: a screen stream is not part of the release; only the webcam uses the video channel.
                    self.videoChannel.stopVideo()
                } else {
                    // Screen Share after a webcam: the picture is upright and not mirrored.
                    self.webcamOrientation = 0
                    self.screenStreamDecoder.displayLayer.setAffineTransform(.identity)
                }
            }
        }
        webcamControls.onLens = { [weak self] lens in self?.sendWebcamControl("lens", lens: lens) }
        webcamControls.onPause = { [weak self] pause in self?.sendWebcamControl(pause ? "pause" : "resume") }
        webcamControls.onStop = { [weak self] in self?.stopWebcam() }
        webcamControls.onMirror = { [weak self] _ in self?.applyWebcamTransform() }
        screenStreamDecoder.requestKeyframe = { [weak self] in
            _ = self?.videoChannel.sendVideoFrame(
                EncodedVideoFrame(type: VideoFrameType.keyframeRequest, streamId: 0, captureTimestampMs: Int64(Date().timeIntervalSince1970 * 1000), payload: Data()),
                droppable: false
            )
        }
        shortcuts.perform = { [weak self] action in
            switch action {
            case .clipboard: self?.sendClipboardFromShortcut()
            case .call: self?.sendCallFromClipboard()
            case .link: self?.sendLinkFromShortcut()
            case .ping: self?.sendPing()
            }
        }
        shortcuts.register()
        let featureLifecycle = FeatureLifecycleHandler(
            started: { [weak self] deviceID in
                guard let self else { return }
                self.deviceDirectoryRevision += 1
                // MD-9: a new phone session re-seeds Clear All from what is delivered after settling.
                self.clearAllDetector.reset()
                self.clearAllSettlingStartedAt = Date()
                // MD-4c: resubscribe if the panel shows this peer - always on a new session, even when a
                // BLE-link subscription was kept (BLE CONTROL PLANE); a repeated subscribe is idempotent.
                self.telemetrySubscription.sessionEnded(deviceID)
                self.applyTelemetrySubscription(self.telemetrySubscription.sessionStarted(deviceID))
                self.attentionReporter.peerReachable(deviceID) // Phase 2: the snapshot of this Mac, never a claim
            },
            ended: { [weak self] deviceID in self?.deviceSessionEnded(deviceID) },
            authorizationChanged: { [weak self] deviceID in self?.deviceAuthorizationChanged(deviceID) }
        )
        self.featureLifecycle = featureLifecycle
        peerLifecycle.addObserver(featureLifecycle)
        settingsCancellable = Publishers.CombineLatest3(
            settings.$globalFeatures,
            settings.$deviceFeatures,
            settings.$notificationHistoryEnabled
        )
            .dropFirst()
            .sink { [weak self] value in
                DispatchQueue.main.async {
                    guard let self else { return }
                    // MD-4c: each peer's telemetry follows that peer's own grant.
                    self.telemetry.prune { deviceID, metric in self.settings.isEnabled(metric.feature, for: deviceID) }
                    if !self.settings.isEnabled(.ping, for: nil) { self.clearPingStatus() }
                    self.quickActions.policyChanged()
                    self.mediaController.reset()
                    // MD-10: the Android player stays unless media was turned off for its phone.
                    if let phone = self.mediaRemote.deviceID, !self.settings.isEnabled(.media, for: phone) {
                        self.mediaRemote.reset(deviceID: phone)
                        self.mediaPlayerReset(phone)
                    }
                    self.videoChannel.reset()
                    self.screenStreamDecoder.reset()
                    if !self.settings.isEnabled(.clipboard, for: nil) { self.clearClipboardSendStatus() }
                    if !self.settings.isEnabled(.notifications, for: nil) { self.clearRemoteCall() }
                    // Transition 14 (mirroringRevoked): forwarding off (globally or for one device) =
                    // nothing of that device stays here. Re-enabling needs nothing here: Android
                    // reconciles on the features.update.
                    self.removeAllRemoteNotifications(reason: "feature_off") { [weak self] deviceID in
                        self?.settings.isEnabled(.notifications, for: deviceID) == false
                    }
                    if !self.featureEnabled(.calls) {
                        self.clearPendingCall()
                        self.clearCallStatus()
                    }
                    if value.2 {
                        self.notificationHistory = self.notificationHistoryStore.load()
                    } else {
                        self.clearNotificationHistory()
                    }
                    self.sendFeatureState()
                    self.mediaController.refresh()
                    self.publishLocalBattery(force: true)
                    self.publishLocalStorage(force: true)
                    self.publishLocalMemory(force: true)
                    self.emitLocalAuthorizationChanges(global: value.0, perDevice: value.1)
                }
            }
        routingCancellable = settings.$preferredDeviceID.combineLatest(settings.$deviceRoutingMode)
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.recomputeActivePeer() }
            }
        calendarTitlesCancellable = settings.$calendarTitlesEnabled
            .sink { [weak self] in self?.calendarAvailability.showsTheirTitles = $0 }
        controlCenter = ControlCenterBridge { [weak self] in self?.applyControlRequest($0) }
        if controlCenter != nil {
            // The find state too: Find Phone shows whether the phone rings (its find.started / find.stopped).
            controlCenterCancellable = Publishers.CombineLatest3($connectionModesRevision, $deviceDirectoryRevision, $find)
                .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.publishControlCenterState() }
        }
        adoptDeliveredNotifications()
        // Transition 16: an intent past its TTL ends even while nothing else happens.
        notificationIntentTimer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyNotificationEvent(.tick) }
        }
    }

    func refreshNotificationAuthorization() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { [weak self] settings in
            let authorized = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            DispatchQueue.main.async {
                self?.notificationsAuthorized = authorized
                self?.notificationPermissionDetermined = settings.authorizationStatus != .notDetermined
            }
        }
    }

    func enableNotifications() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            if settings.authorizationStatus != .notDetermined {
                DispatchQueue.main.async { self.openNotificationSettings() }
                return
            }
            Task { @MainActor in self.requestNotificationAuthorization() }
        }
    }

    private func requestNotificationAuthorization() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                self?.notificationsAuthorized = granted
                self?.notificationPermissionDetermined = true
            }
            if let error {
                NSLog("PLUGIN notifications authorization failed error=%@", String(describing: error))
            } else {
                NSLog("PLUGIN notifications authorization granted=%@", String(granted))
            }
        }
    }

    func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    func observe(_ discovery: BonjourDiscovery) {
        self.discovery = discovery
        discoveryCancellable = discovery.$peers.sink { [weak self] peers in
            guard let self else { return }
            // Presence is keyed by the advertised deviceId, never by service name/host/address.
            self.registry.updatePresence(DevicePresence.group(peers, localDeviceID: self.deviceID))
            // RECONNECT DIAGNOSTICS: trusted peers appearing / disappearing in discovery (kinds only).
            // Flapping is merged by the debouncer before it reaches the log (diagnostics only).
            let changes = self.presenceTracker.update(trusted: self.registry.trustedDeviceIDs, presence: self.registry.presence)
            self.recordPresence(self.presenceDebouncer.offer(changes, nowMs: Self.presenceNowMs()))
            self.retryShadow.presence(self.registry.presence.mapValues { $0.endpoints.map { "\($0.host):\($0.port)" } })
            self.connectTrustedPeersIfNeeded()
        }
    }

    /// Monotonic, including sleep: a quiet period spans a Mac sleep.
    private static func presenceNowMs() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }

    /// Writes debounced presence entries and arms one timer for the next held entry.
    private func recordPresence(_ records: [PresenceRecord]) {
        for record in records {
            switch record {
            case let .change(change, delayedMs):
                var data: [String: Any?] = ["endpointKinds": change.endpointKinds, "endpointCount": change.endpointCount,
                                            "endpointsHash": change.endpointsHash]
                if delayedMs > 0 { data["delayedMs"] = delayedMs }
                diagnostics.record(category: "discovery", event: change.event, peer: change.peer, data: data)
            case let .flapping(summary):
                diagnostics.record(category: "discovery", event: "peer_flapping", peer: summary.peer,
                                   durationMs: summary.spanMs,
                                   data: ["changes": summary.changes, "found": summary.found, "lost": summary.lost,
                                          "endpointsChanged": summary.endpointsChanged, "finalEvent": summary.final.event,
                                          "endpointKinds": summary.final.endpointKinds, "endpointCount": summary.final.endpointCount,
                                          "endpointsHash": summary.final.endpointsHash])
            }
        }
        guard !presenceFlushArmed, let delayMs = presenceDebouncer.nextFlushDelayMs(nowMs: Self.presenceNowMs()) else { return }
        presenceFlushArmed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs) + 50)) { [weak self] in
            guard let self else { return }
            self.presenceFlushArmed = false
            self.recordPresence(self.presenceDebouncer.flushDue(nowMs: Self.presenceNowMs()))
        }
    }

    /// User action on a discovered device: pairs a new device, or selects a trusted one as the
    /// preferred device for today's single-peer features (dialling it only if it has no session).
    /// Reconnects a paired device. QR §8.2 item 2: this Mac never dials a device without a pin; a new
    /// pairing is "Pair New Phone…" (QR).
    func pair(host: String, port: Int, peerName: String, deviceID peerID: String? = nil) {
        failureMessage = nil
        guard let peerID, registry.trustedDeviceIDs.contains(peerID) else { return showQrPairingWindow() }
        settings.setPreferredDevice(peerID)
        // PROD-57: the user's Connect is Automatic on both devices (it ends Disconnected / Bluetooth only).
        if connectionModes.mode(of: peerID) != .automatic { return setConnectionMode(.automatic, for: peerID) }
        if peers.isBusy(peerID) {
            refreshState()
            return
        }
        dial(host: host, port: port, peerName: peerName, expectedDeviceID: peerID, trigger: .user)
    }

    /**
     * PROD-57 (C-27): each phone's connection mode, chosen on either device and kept on both across restarts. Only Automatic dials
     * or keeps Wi-Fi; Disconnected also mutes the Bluetooth link to the control kinds (link.mode, net.hotspot).
     */
    let connectionModes = ConnectionModeStore()
    /// Bumped on every mode change, for the UI.
    @Published private(set) var connectionModesRevision = 0
    /// The phones whose current mode the phone chose ("Disconnected on <phone>"); in memory, the UI only.
    private(set) var modesSetByPeer: Set<String> = []

    /// The user chose `mode` for `deviceID` (panel, settings, Control Center): kept, told to the phone, applied.
    func setConnectionMode(_ mode: ConnectionMode, for deviceID: String) {
        guard registry.trustedDeviceIDs.contains(deviceID) else { return }
        let state = ConnectionModeState(mode: mode, changedAt: ConnectionModeSync.stamp(after: connectionModes.state(of: deviceID), now: ConnectionModeSync.nowMs))
        connectionModes.set(state, for: deviceID)
        modesSetByPeer.remove(deviceID)
        diagnostics.record(category: "reconnect", event: "mode_set", outcome: mode.rawValue, peer: deviceID)
        sendConnectionMode(state, to: deviceID)
        applyConnectionMode(of: deviceID)
    }

    /// `link.mode` over the session if there is one, else over the Bluetooth link (a muted link still carries it).
    private func sendConnectionMode(_ state: ConnectionModeState, to deviceID: String, status: String? = nil) {
        if let current = peers.connectedSession(for: deviceID) {
            current.send(PairingMessage(kind: "link.mode", sessionId: current.id, sequence: state.changedAt, status: status ?? state.mode.rawValue))
        } else {
            _ = bleCentral?.sendMessage(to: deviceID, kind: "link.mode", plaintext: connectionModePayload(state))
        }
    }

    /// A phone's `link.mode` (session or link): the later change wins on both devices.
    private func receiveConnectionMode(_ received: ConnectionModeState, from deviceID: String) {
        guard registry.trustedDeviceIDs.contains(deviceID) else { return }
        if turnedOffDeviceIDs.remove(deviceID) != nil { refreshState() } // it speaks, so Telun is on there (review D4)
        let remote = ConnectionModeSync.bounded(received, now: ConnectionModeSync.nowMs)
        let local = connectionModes.state(of: deviceID)
        switch ConnectionModeSync.resolve(local: local, remote: remote) {
        case .adopt:
            connectionModes.set(remote, for: deviceID)
            modesSetByPeer.insert(deviceID)
            diagnostics.record(category: "reconnect", event: "mode_adopted", outcome: remote.mode.rawValue, peer: deviceID)
            applyConnectionMode(of: deviceID)
        case .reply:
            sendConnectionMode(local, to: deviceID)
        case .keep:
            break
        }
    }

    /// What a mode means now: no Wi-Fi outside Automatic (its session ends, nothing dials), Automatic dials at once; the
    /// Bluetooth link is looked for in every mode (Disconnected keeps it muted).
    /// PROD-57: the phones whose Bluetooth link is muted now (Disconnected).
    private func mutedLinkDeviceIDs() -> Set<String> { Set(connectionModes.states.filter { $0.value.mode.linkMuted }.keys) }

    private func applyConnectionMode(of deviceID: String) {
        connectionModesRevision += 1
        bleCentral?.setMuted(mutedLinkDeviceIDs())
        let mode = connectionModes.mode(of: deviceID)
        if mode.usesWiFi {
            if peers.connectedSession(for: deviceID) == nil, !peers.isBusy(deviceID) {
                reconnectAttempts[deviceID] = 0
                reconnectWork.removeValue(forKey: deviceID)?.cancel()
                scheduleReconnect(deviceID, soon: true)
            }
        } else {
            reconnectWork.removeValue(forKey: deviceID)?.cancel()
            if let current = peers.connectedSession(for: deviceID) {
                releaseMediaPlayer(of: deviceID)
                // After the mode left (sent above, or the phone's own): a moment for it to leave before the session closes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak current] in
                    guard let self, let current, self.peers.contains(current), !self.connectionModes.mode(of: deviceID).usesWiFi else { return }
                    self.endSession(current, scheduleReconnect: false)
                }
            }
        }
        bleCentral?.lookNow(reason: "mode")
        refreshState()
    }

    /// PROD-63: set at will-sleep, cleared at did-wake: no dial in between (dark wakes are not a wake for Telun).
    private var systemSleeping = false

    /**
     * PROD-63: this Mac goes to sleep. Every phone hears it (`link.mode` status "sleep", over the session, else over the
     * Bluetooth link) and stops dialling and heartbeating this Mac until it speaks again, so its dials no longer wake it
     * (night 27.-28. 12.: 69 Wi-Fi/Bluetooth dark wakes). Best effort: a phone that misses it keeps its old behaviour.
     */
    private func announceSleep() {
        systemSleeping = true
        var told: [String] = []
        for current in peers.identifiedSessions where peers.phase(of: current) == .connected {
            current.send(PairingMessage(kind: "link.mode", sessionId: current.id,
                                        sequence: connectionModes.state(of: current.remoteDeviceID).changedAt, status: PeerSleepWire.status))
            told.append(current.remoteDeviceID)
        }
        for deviceID in bleLinkedDeviceIDs where !told.contains(deviceID) && registry.trustedDeviceIDs.contains(deviceID) {
            if bleCentral?.sendMessage(to: deviceID, kind: "link.mode", plaintext: PeerSleepWire.linkPayload) == true { told.append(deviceID) }
        }
        diagnostics.record(category: "reconnect", event: "sleep_announced", outcome: told.isEmpty ? "nobody" : "ok", data: ["phones": told.count])
    }

    /// TLN-0037: phones that said Telun is turning off on them (`link.mode` status "off"); shown as "Telun is off on <phone>".
    /// Cleared when a session with the phone authenticates again. In memory only.
    @Published private(set) var turnedOffDeviceIDs: Set<String> = []

    private func phoneTurnedOff(_ deviceID: String) {
        guard registry.trustedDeviceIDs.contains(deviceID), turnedOffDeviceIDs.insert(deviceID).inserted else { return } // review L-2
        diagnostics.record(category: "reconnect", event: "peer_turned_off", peer: deviceID)
        refreshState()
    }

    /// Opens one outgoing session. Never touches any other device's session.
    private func dial(host: String, port: Int, peerName: String, expectedDeviceID: String?, trigger: RetryTrigger, fromHotspot: Bool = false) {
        // Without its own key this Mac cannot connect to anyone (the recovery card explains).
        guard identity.recoveryReason == nil else {
            NSLog("CONNECT skipped: this Mac's identity needs recovery")
            return
        }
        // QR §8.2 item 2: only pinned devices are dialled (reconnect).
        guard let expectedDeviceID, registry.identityKey(for: expectedDeviceID) != nil else {
            NSLog("CONNECT skipped: not a paired device")
            return
        }
        // PROD-63: between will-sleep and did-wake (dark wakes included) this Mac dials nobody: a dial would keep it awake,
        // and the phones know it sleeps. It connects at the full wake (connectivityChanged "wake").
        guard !systemSleeping else {
            diagnostics.record(category: "connect", event: "skipped", outcome: "asleep", peer: expectedDeviceID)
            return
        }
        // C-27: a device the user disconnected is dialled only by the user's own Connect, which ends the pause.
        guard connectionModes.mode(of: expectedDeviceID).usesWiFi else { // PROD-57: Bluetooth only / Disconnected
            diagnostics.record(category: "connect", event: "skipped", outcome: connectionModes.mode(of: expectedDeviceID).rawValue, peer: expectedDeviceID)
            return
        }
        // TLS-30: it said it forgot this Mac; it connects again itself after a new pairing.
        guard forgottenThere.mayDial(expectedDeviceID) else {
            diagnostics.record(category: "connect", event: "skipped", outcome: "forgotten_there", peer: expectedDeviceID)
            return
        }
        reconnectWork.removeValue(forKey: expectedDeviceID)?.cancel()
        guard let tlsControl else { return }
        // HOTSPOT (review F2): an announced address is never remembered as the device's last one, so whatever answers there
        // cannot push the real address out of the rotation.
        if !fromHotspot { lastEndpoints[expectedDeviceID] = (host, port, peerName) }
        diagnostics.record(category: "connect", event: "attempt_started", outcome: trigger.rawValue, peer: expectedDeviceID,
                           data: ["endpointKind": classifyEndpoint(host), "n": reconnectAttempts[expectedDeviceID] ?? 0])
        NSLog("CONNECT tls attempting peer=%@ kind=%@", String(expectedDeviceID.prefix(8)), classifyEndpoint(host))   // audit S-5: no address, no name in the log
        // Review S-2: marked only for a dial that started, so the next attempt end is this dial's (one in flight per device).
        if tlsControl.dial(host: host, deviceID: expectedDeviceID) {
            dialledHosts[expectedDeviceID] = host
            if fromHotspot { hotspotDialsInFlight.insert(expectedDeviceID) }
        } else if !tlsControl.isDialing(expectedDeviceID) {
            // Audit C-20: nothing started (no TLS leaf or identity yet) and no attempt end will come: the retry above was already
            // cancelled, so without this the device would never be dialled again.
            diagnostics.record(category: "connect", event: "not_started", peer: expectedDeviceID)
            scheduleReconnect(expectedDeviceID)
        }
    }

    /// Clears a shown failure. Connected devices are not affected.
    func dismissFailure() {
        failureMessage = nil
        refreshState()
    }

    /// Disconnects the active device (the one today's UI shows). Other sessions stay connected.
    func dismiss() {
        failureMessage = nil
        guard let id = activePeerID, let current = activeSession else {
            refreshState()
            return
        }
        reconnectWork.removeValue(forKey: id)?.cancel()
        reconnectAttempts[id] = 0
        endSession(current, scheduleReconnect: false)
    }

    /// MD-4b: ends exactly this device's session, like `dismiss()` but addressed. Other peers and
    /// the routed device are untouched (unless this is the routed device). No reconnect is scheduled.
    func disconnect(deviceID: String) {
        failureMessage = nil
        // PROD-57 (C-27): Disconnect is the Disconnected mode, kept on both devices until Connect on either one.
        setConnectionMode(.disconnected, for: deviceID)
    }

    /// PROD-57: Connect, the counterpart of Disconnect (Automatic on both devices).
    func connect(deviceID: String) { setConnectionMode(.automatic, for: deviceID) }

    /// P5: drops this phone's player and everything that let it continue over BLE, now (not on a
    /// later link-down event, which may then no longer find it held).
    private func releaseMediaPlayer(of deviceID: String) {
        if mediaRemote.deviceID == deviceID { mediaRemote.reset(deviceID: deviceID) }
        mediaPlayerReset(deviceID)
        sessionNoLongerSuspect(deviceID)
        bleMediaEvidence[deviceID] = nil
    }

    /// Reset Identity, offered only while this Mac's own key is lost or unusable (identityRecovery).
    /// Creates a new key and removes every pairing: no peer can continue with the lost key, and a pin
    /// never changes over the network, so each device is paired again (until QR recovery exists:
    /// Forget this Mac there, then pair again).
    func resetIdentity() {
        guard identity.recoveryReason != nil else { return }
        // M1/F2: an unreadable pairing list refuses the reset before anything changes; a device that cannot be
        // removed stops it before the key is rotated; warnings raised by the Forgets stay.
        let result = trustLifecycle.resetIdentity()
        NSLog("IDENTITY reset result=%@", result.logDescription) // never device names
    }

    func dismissDevicesToPairAgain() {
        devicesToPairAgain = []
        trustLifecycle.clearPairAgain()
    }

    func forget(deviceID: String) {
        // TLS-30: the device hears it was forgotten over its live session first. This Mac does not close the session itself: the device closes
        // it once it has handled the notice, and the Forget runs then, or `forgetNoticeTimeout` after the click at the latest (also when the app
        // quits first). Hardware 2026-12-14: a close right after the send lost the notice behind a file transfer. From the click on, the session
        // carries nothing else in either direction (Session.revoking); a second click while the Forget waits does nothing.
        guard pendingForgets.waiting[deviceID] == nil else { return }
        guard let current = peers.connectedSession(for: deviceID) else { return forgetNow(deviceID) }
        current.revoking = true
        guard current.sendAndWait(PairingMessage(kind: "trust.forgotten", sessionId: current.id)) else { return forgetNow(deviceID) }
        _ = pendingForgets.begin(deviceID, generation: registry.trustStore.trustGeneration(of: deviceID))
        forgetAfterNotice(deviceID, session: current, deadline: Date().addingTimeInterval(Self.forgetNoticeTimeout))
    }

    /// TLS-30: the Forget waits until the device closed `current` (it handled the notice) or the deadline passed.
    private func forgetAfterNotice(_ deviceID: String, session current: Session, deadline: Date) {
        guard pendingForgets.waiting[deviceID] != nil else { return }
        let open = peers.connectedSession(for: deviceID) === current
        guard open, Date() < deadline else { return finishPendingForget(deviceID, outcome: open ? "timed_out" : "closed_there") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.forgetAfterNotice(deviceID, session: current, deadline: deadline) }
    }

    /// The waiting Forget runs, unless the device's trust changed since the click (a new pairing must not be removed by an old Forget).
    private func finishPendingForget(_ deviceID: String, outcome: String) {
        switch pendingForgets.finish(deviceID, generation: registry.trustStore.trustGeneration(of: deviceID)) {
        case .notWaiting: return
        case .superseded: diagnostics.record(category: "trust", event: "forget_notice", outcome: "superseded", peer: deviceID)
        case .run:
            diagnostics.record(category: "trust", event: "forget_notice", outcome: outcome, peer: deviceID)
            forgetNow(deviceID)
        }
    }

    private func forgetNow(_ deviceID: String) {
        // N4: the revocation is recorded first and the outcome is reported (a TrustWarning when it is not
        // completed); an incomplete removal keeps the device untrusted and is finished by the next recovery or launch.
        let outcome = trustLifecycle.forget(deviceID)
        NSLog("PAIRING forget peerId=%@ outcome=%@", String(deviceID.prefix(8)), String(describing: outcome))
    }

    /// The user's explicit Dismiss of one trust warning.
    func dismissTrustWarning(_ id: String) { trustLifecycle.dismissWarning(id: id) }

    /// Everything this Mac keeps per device besides its pin, back to safe defaults: Forget, and a QR
    /// replacement in the same step as the new pin (§6.4, D6).
    private func resetDeviceState(_ deviceID: String) {
        // P5: nothing of this phone is held over BLE once it is forgotten (before its session ends).
        releaseMediaPlayer(of: deviceID)
        // F2: a forgotten phone's contacts, texts and media go with it; its windows close.
        if phoneApps.boundPhone == deviceID {
            phoneAppsWindowsStorage?.closeAll()
            phoneApps.reset()
        }
        phoneApps.forgetDrafts(of: deviceID) // S6: also a phone that was not the one shown
        bleLinkedDeviceIDs.remove(deviceID)
        attentionReporter.forget(deviceID)
        clipboardAutoSendQueue.forget(deviceID)
        bleCentral?.closeDevice(deviceID)
        linkCapabilities.forget(deviceID)
        linkClipboardIDs.forget(deviceID)
        linkOutages.forget(deviceID)
        retryShadow.forget(deviceID)
        settings.removeDevice(deviceID)
        if settings.preferredDeviceID == deviceID { settings.setPreferredDevice(nil) }
        reconnectWork.removeValue(forKey: deviceID)?.cancel()
        reconnectAttempts[deviceID] = nil
        lastEndpoints[deviceID] = nil
        dialledHosts[deviceID] = nil
        connectionModes.forget(deviceID) // PROD-57
        modesSetByPeer.remove(deviceID)
        turnedOffDeviceIDs.remove(deviceID)
        bleCentral?.setMuted(mutedLinkDeviceIDs()) // review F2: a re-paired phone's link is not left muted
        connectionModesRevision += 1
        hotspotAddresses[deviceID] = nil
        hotspotDialsInFlight.remove(deviceID)
        hotspotRefusals[deviceID] = nil
        hotspotLinkLostAt[deviceID] = nil
        blockedDeviceIDs.remove(deviceID)
        forgottenThere.clear(deviceID)
        peerIdentityLostDeviceIDs.remove(deviceID)
        stillPairedThere[deviceID] = nil
        // Transition 15: nothing of this phone's notifications stays (replicas, intents, NC, history).
        applyNotificationEvent(.forget(deviceID: deviceID))
        clearDeliveredRemoteNotifications(reason: "device_reset") { $0 == deviceID }
        notificationHistory = notificationHistoryStore.removeDevice(deviceID, in: notificationHistory)
    }

    func updateDeviceName(_ value: String) {
        deviceName = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
    }

    func sendCallFromClipboard() {
        guard let value = NSPasteboard.general.string(forType: .string) else {
            setTransientCallStatus("Copy a phone number first")
            return
        }
        sendCall(value)
    }

    func sendCallWhenConnected(_ value: String) {
        guard let number = normalizedPhoneNumber(value) else {
            setTransientCallStatus("Phone link does not contain a valid number")
            return
        }
        callDialer.queue(number, isReady: { [weak self] in
            guard let self else { return false }
            if case .connected = self.state { return pendingPhoneCallCanDispatch(isConnected: true, featureStateReceived: self.remoteFeatureStateReceived) }
            return false
        }, dispatch: { [weak self] in self?.sendCall($0) })
    }

    /// [phone]: the Phone window's phone (user 2026-11-25), over its session or else its BLE link;
    /// nil: the routed phone, as before (clipboard, the menu).
    func sendCall(_ value: String, subID: Int? = nil, to phone: String? = nil) {
        if let phone {
            sendAddressedCall(value, subID: subID, to: phone)
            return
        }
        guard isFeatureAvailable(.calls) else {
            setTransientCallStatus("Calls are turned off or require \(ProductName.display) alpha.5 on both devices")
            return
        }
        guard let number = normalizedPhoneNumber(value) else {
            setTransientCallStatus("Clipboard does not contain a valid phone number")
            return
        }
        let messageID = UUID().uuidString.lowercased()
        guard let current = activeSession, case .connected = state,
              let plaintext = try? JSONEncoder().encode(CallRequestPayload(number: number, subId: subID)),
              let message = featureMessage("calls.request", payload: plaintext, in: current, messageID: messageID) else {
            setTransientCallStatus("Android is not connected")
            return
        }
        current.send(message)
        callDialer.requestSent(id: messageID, to: current.remoteDeviceID)
    }

    /// The same `calls.request` to exactly this phone: its session when connected, else its BLE link
    /// (the payload then carries `requestId`, the link has no envelope). The phone checks Calls for this Mac.
    private func sendAddressedCall(_ value: String, subID: Int?, to phone: String) {
        guard settings.isEnabled(.calls, for: phone) else {
            setTransientCallStatus("Calls are turned off for \(displayName(phone))")
            return
        }
        guard let number = normalizedPhoneNumber(value) else {
            setTransientCallStatus("Not a phone number")
            return
        }
        let messageID = UUID().uuidString.lowercased()
        var payload: [String: Any] = ["number": number, "requestId": messageID]
        if let subID { payload["subId"] = subID }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              send(to: phone, kind: "calls.request", payload: data, messageID: messageID, deliveryClass: .smallControl) else {
            setTransientCallStatus("\(displayName(phone)) is not connected")
            return
        }
        callDialer.requestSent(id: messageID, to: phone)
    }

    /// A call request's answer, over the session (its envelope id) or the BLE link (`requestId`).
    func receiveCallAnswer(kind: String, requestID: String?, from phone: String) {
        callDialer.answered(kind: kind, requestID: requestID, from: phone)
    }

    /// Sends an answer/decline/hangup command for a call reported over the Telecom v2 channel.
    /// Called from performRemoteCallAction in Calls.swift, hence not `private`.
    func sendCallControl(callID: String, action: String, deviceID: String, route: String? = nil) {
        guard case let .connected(connectedDeviceID, _) = state,
              connectedDeviceID == deviceID,
              let current = activeSession,
              current.remoteDeviceID == deviceID,
              featureEnabled(.calls, current: current),
              UUID(uuidString: callID) != nil,
              isKnownCallAction(action),
              isValidAudioRoute(route),
              let plaintext = try? JSONEncoder().encode(
                CallActionPayload(version: 1, callId: callID, action: action, route: route)
              ),
              let message = featureMessage("calls.action", payload: plaintext, in: current) else { return }
        current.send(message)
        diagnostics.record(category: "calls", event: "action_sent", outcome: action)
    }

    /// Sends a play/pause/toggle/next/previous/seek command targeting whatever MediaSession
    /// Android currently reports as primary. `generation` pins the command to the session context
    /// mediaRemote last received a state update for, so Android can reject it if its primary
    /// session has since changed underneath the Mac.
    /// The command's requestId when it was handed to a route, nil when not sent; the result is
    /// confirmed later by the phone's state (MediaRemoteController.pending), never by sending.
    private func sendMediaRemoteAction(action: String, value: Int64?, generation: Int64, to deviceID: String) -> String? {
        let requestID = UUID().uuidString.lowercased()
        // MD-10: only the phone whose player is shown; never another device if it is unavailable.
        // MD-10 over TCP, or (P5) the same phone held over its authenticated BLE link.
        let path = mediaPath(for: deviceID)
        guard mediaRemoteSession(for: deviceID) != nil || acceptsMediaOverBle(deviceID),
              let plaintext = try? JSONEncoder().encode(MediaRemoteActionPayload(
                version: 1, requestId: requestID, action: action, value: value, generation: generation
              )) else {
            diagnostics.record(category: "media", event: "remote_action_not_sent", outcome: "no_route", peer: deviceID, data: ["action": action])
            return nil
        }
        // A small, idempotent (P1) command: over the phone's TCP session, else (P5) its BLE link - never both.
        guard send(to: deviceID, kind: "media.remote.action", payload: plaintext, deliveryClass: .smallControl) else {
            diagnostics.record(category: "media", event: "remote_action_not_sent", outcome: "send_failed", peer: deviceID,
                               data: ["action": action, "path": "\(path)"])
            return nil
        }
        diagnostics.record(category: "media", event: "remote_action_sent", outcome: action, peer: deviceID, data: ["path": "\(path)"])
        return requestID
    }

    // Called from the incoming-call state machine in Calls.swift, hence not `private`.
    func clearCallStatus() { callDialer.clear() }

    private func flushPendingCallIfPossible() { callDialer.flush() }

    private func clearPendingCall() { callDialer.dropQueued() }

    // Called from updateRemoteCallFromTelecom in Calls.swift, hence not `private`.
    func setTransientCallStatus(_ status: String) { callDialer.showBriefly(status) }

    func featureEnabled(_ feature: TelunFeature, current: Session? = nil) -> Bool {
        let id = (current ?? activeSession)?.remoteDeviceID
        return settings.isEnabled(feature, for: id?.isEmpty == false ? id : nil)
    }

    func isFeatureAvailable(_ feature: TelunFeature) -> Bool {
        effectiveFeatureAvailable(
            localEnabled: featureEnabled(feature),
            remoteEnabled: remoteFeatures[feature] != false
        )
    }

    /// TELUN KVM COPY/PASTE INTEGRATION: Command+V during KVM syncs the clipboard to the peer the
    /// KVM channel belongs to, which is the routed peer (KVM is frozen and single-peer). Every other
    /// clipboard send names its target explicitly (MD-5).
    func sendClipboard(completion: ((Bool) -> Void)? = nil) {
        guard let deviceID = activePeerID else {
            completion?(false)
            return
        }
        sendClipboard(to: deviceID, completion: completion)
    }

    /// MD-5: the global shortcut has no UI selection; it sends only when exactly one connected peer
    /// can receive the clipboard, and never falls back to the routed peer.
    func sendClipboardFromShortcut() {
        guard let deviceID = ClipboardTarget.forTargetlessSend(eligible: targets(for: .clipboard).map(\.deviceID)) else {
            clipboardStatus = "Choose a device in the \(ProductName.display) panel to send the clipboard"
            return
        }
        sendClipboard(to: deviceID)
    }

    /// MD-5: sends this Mac's clipboard to exactly `deviceID` (explicit send, never synchronized).
    /// The send is tracked as (deviceId, messageId); its ack, rejection, timeout or the device's
    /// disconnect never touch another device's send.
    func sendClipboard(to deviceID: String, completion: ((Bool) -> Void)? = nil) {
        let name = displayName(deviceID)
        guard applicability(of: .clipboard, with: deviceID, localIsSource: true) == .offered || offeredOverLink(.clipboard, deviceID) else {
            clipboardStatus = peers.connectedSession(for: deviceID) == nil
                ? "\(name) is not connected — clipboard was not sent"
                : "Clipboard is turned off on one of your devices"
            completion?(false)
            return
        }
        // Passwords from password managers are marked concealed: never sent (can be turned off).
        if settings.refuseSensitiveClipboard,
           ClipboardSensitivity.isConcealed(NSPasteboard.general.types ?? []) {
            clipboardStatus = ClipboardSensitivity.refusal
            completion?(false)
            return
        }
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            clipboardStatus = "Clipboard is empty or unavailable"
            completion?(false)
            return
        }
        let html = NSPasteboard.general.data(forType: .html)
            .flatMap { String(data: $0, encoding: .utf8) }
        sendText(text, html: html, to: deviceID, completion: completion)
    }

    /// Sends text to one device the way the clipboard goes (Services ▸ "Send Text with Telun", and
    /// the clipboard after its checks). The receiver puts it on its clipboard.
    func sendText(_ text: String, html: String? = nil, to deviceID: String, completion: ((Bool) -> Void)? = nil) {
        let name = displayName(deviceID)
        guard applicability(of: .clipboard, with: deviceID, localIsSource: true) == .offered || offeredOverLink(.clipboard, deviceID) else {
            clipboardStatus = peers.connectedSession(for: deviceID) == nil
                ? "\(name) is not connected — text was not sent"
                : "Clipboard is turned off on one of your devices"
            completion?(false)
            return
        }
        guard !text.isEmpty else {
            completion?(false)
            return
        }
        guard clipboardTextFits(text) else {
            clipboardStatus = "Clipboard exceeds 32 KiB. Send large text or diagnostics as a file."
            completion?(false)
            return
        }
        let richContent = RichClipboardContent(text: text, html: html)
        let plaintext = richContent.flatMap { try? JSONEncoder().encode($0) } ?? Data(text.utf8)
        let messageID = UUID().uuidString.lowercased()
        // BLE CONTROL PLANE: without a session only what fits one BLE message goes (no fragmentation).
        if peers.connectedSession(for: deviceID) == nil, bleClipboardPlaintext(messageID: messageID, plaintext: plaintext) == nil {
            clipboardStatus = "Clipboard is too large to send over Bluetooth. Connect to the same Wi-Fi."
            completion?(false)
            return
        }
        let key = ClipboardSends.Key(deviceID: deviceID, messageID: messageID)
        clipboardSends.begin(deviceID: deviceID, messageID: messageID)
        if let completion { clipboardCompletions[key] = completion }
        guard send(to: deviceID, kind: richContent == nil ? "clipboard.update" : "clipboard.rich",
                   payload: plaintext, messageID: messageID, deliveryClass: .smallControl) else {
            finishClipboardSend(key, success: false, status: "\(name) is not connected — clipboard was not sent") {
                $0.failed(deviceID: deviceID, messageID: messageID)
            }
            return
        }
        clipboardStatus = "Sending to \(name)…"
        NSLog("PLUGIN clipboard sent")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.finishClipboardSend(key, success: false, status: "\(name) did not confirm the clipboard") {
                $0.timeOut(deviceID: deviceID, messageID: messageID)
            }
        }
    }

    /// Completes one send if `transition` still finds it pending; runs its completion once.
    func finishClipboardSend(
        _ key: ClipboardSends.Key,
        success: Bool,
        status: String,
        _ transition: (inout ClipboardSends) -> Bool
    ) {
        guard transition(&clipboardSends) else { return }
        clipboardStatus = status
        clipboardCompletions.removeValue(forKey: key)?(success)
    }

    /// The device's session ended: its sends fail; no other device's send is touched.
    private func clipboardDeviceEnded(_ deviceID: String) {
        let ended = clipboardSends.deviceEnded(deviceID)
        guard !ended.isEmpty else { return }
        clipboardStatus = "\(displayName(deviceID)) disconnected — clipboard was not delivered"
        for messageID in ended {
            clipboardCompletions.removeValue(forKey: ClipboardSends.Key(deviceID: deviceID, messageID: messageID))?(false)
        }
    }

    private func clearClipboardSendStatus() {
        clipboardStatus = nil
    }

    /// Compatibility path without an explicit target (keyboard shortcut): the routed device.
    func sendPing() {
        guard let deviceID = activePeerID else {
            setTransientPingStatus("No device is connected")
            return
        }
        sendPing(to: deviceID)
    }

    /// MD-3: pings exactly `deviceID`. The request is tracked as (deviceID, requestID), so its
    /// acknowledgement, timeout or disconnect never touches another device's request.
    func sendPing(to deviceID: String) {
        let name = displayName(deviceID)
        guard applicability(of: .ping, with: deviceID, localIsSource: true) == .offered else {
            setTransientPingStatus(peers.connectedSession(for: deviceID) == nil
                ? "\(name) is not connected" : "Ping is turned off or not supported on \(name)")
            return
        }
        guard let plaintext = try? JSONEncoder().encode(PingPayload(version: 1)) else { return }
        let requestID = UUID().uuidString.lowercased()
        pings.begin(deviceID: deviceID, requestID: requestID)
        guard send(to: deviceID, kind: "ping.request", payload: plaintext, messageID: requestID) else {
            pings.failed(deviceID: deviceID, requestID: requestID)
            setTransientPingStatus("Ping could not be sent to \(name)")
            return
        }
        briefPing.hold("Pinging \(name)…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.pings.timeOut(deviceID: deviceID, requestID: requestID) else { return }
            self.setTransientPingStatus("\(name) did not acknowledge the ping")
        }
    }

    private func setTransientPingStatus(_ value: String) { briefPing.show(value, for: 6) }

    private func clearPingStatus() {
        pings.reset()
        briefPing.clear()
    }

    /// MD-7: one quick-action message on exactly `deviceID`'s session (handoff links), never the
    /// routed peer's.
    private func sendQuickPayload(kind: String, payload: [String: Any], to deviceID: String) -> Bool {
        guard let current = peers.connectedSession(for: deviceID),
              let data = try? JSONSerialization.data(withJSONObject: payload), data.count <= 32768,
              let message = featureMessage(kind, payload: data, in: current) else { return false }
        current.send(message)
        return true
    }

    /// Mac -> Android link from the keyboard shortcut: the only eligible peer; with several, the
    /// user picks one on its card. Never the routed peer by default.
    private func sendLinkFromShortcut() {
        switch HandoffTarget.resolve(eligible: targets(for: .linkToPhone).map(\.deviceID)) {
        case let .send(deviceID): quickActions.sendClipboardLink(to: deviceID)
        case .choose: quickActions.report("Choose a device in the \(ProductName.display) panel to send the link")
        case .none: quickActions.report("No connected device can receive links")
        }
    }

    /// Media and other routed-peer payloads (not migrated).
    private func sendQuickPayload(kind: String, payload: [String: Any]) -> Bool {
        guard let current = activeSession, case .connected = state,
              let data = try? JSONSerialization.data(withJSONObject: payload), data.count <= 32768,
              let message = featureMessage(kind, payload: data, in: current) else { return false }
        current.send(message)
        return true
    }

    /// Dedicated control-channel dispatch for the video/input channel negotiation family
    /// (video.offer/accept/reject/stop, input.offer/accept/reject/stop) - decrypts and hands the
    /// plain JSON payload to VideoChannelController, which owns all negotiation/establishment logic.
    private func receiveVideoChannelMessage(_ message: PairingMessage, current: Session) {
        guard LabsBuild.enabled || !LabsBuild.isInputKind(message.kind) else { return }   // REL-29: no KVM input channel in a release build
        guard case .connected = state, message.sessionId == current.id,
              let id = message.messageId,
              let data = openPayload(message, id: id, in: current), data.count <= 8192,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        videoChannel.receive(kind: message.kind, payload: payload)
    }

    private func receiveQuickPayload(_ message: PairingMessage, current: Session) {
        guard let senderID = peers.connectedDeviceID(of: current), message.sessionId == current.id,
              let id = message.messageId,
              let data = openPayload(message, id: id, in: current), data.count <= 8192,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              payload["version"] as? Int == 1,
              // MD-7: "links" from any connected peer, "media" only from the routed one.
              QuickPayloadGate.accepts(feature: payload["feature"] as? String, fromRoutedPeer: current === activeSession) else { return }
        if message.kind == "quick.request" {
            guard let feature = payload["feature"] as? String, let sequence = payload["sequence"] as? Int,
                  current.quickSequence.accept(feature: feature, sequence: sequence) else { return }
        }
        if message.kind == "quick.request", payload["feature"] as? String == "media" {
            guard let requestID = payload["requestId"] as? String, UUID(uuidString: requestID) != nil else { return }
            let reply: (Bool) -> Void = { [weak self, weak current] accepted in
                guard let self, let current, self.activeSession === current else { return }
                _ = self.sendQuickPayload(kind: "quick.result", payload: [
                    "version": 1, "requestId": requestID, "feature": "media", "accepted": accepted
                ])
            }
            guard isFeatureAvailable(.media), let action = payload["action"] as? String,
                  let value = payload["value"] as? String else { reply(false); return }
            mediaController.command(action: action, value: value, completion: reply)
        } else {
            quickActions.receive(message.kind, payload: payload, from: senderID)
        }
    }

    // MARK: Telemetry (MD-4c: per peer, in both directions)

    /// Whether `metric` may flow between this Mac and `deviceID`: our grant for that peer and the
    /// peer's capability/grant from its features.update.
    private func telemetryAllowed(_ metric: TelemetryMetric, for deviceID: String) -> Bool {
        settings.isEnabled(metric.feature, for: deviceID) &&
            peers.capabilities(for: deviceID)?[metric.feature.rawValue] == true ||
            offeredOverLink(metric.feature, deviceID) // BLE CONTROL PLANE: telemetry continues over the link
    }

    /// UI: whether `deviceID`'s `metric` can be shown at all (otherwise it is not offered).
    func isTelemetryAvailable(_ metric: TelemetryMetric, for deviceID: String) -> Bool {
        telemetryAllowed(metric, for: deviceID)
    }

    /// Battery goes to every connected peer that grants it, on change (or forced), so a peer can
    /// show it without opening anything - as before, but no longer only to the routed peer.
    private func publishLocalBattery(force: Bool = false, to only: String? = nil) {
        guard let status = currentMacBatteryStatus(),
              let plaintext = try? JSONEncoder().encode(BatteryPayload(level: status.level, isCharging: status.isCharging))
        else { return }
        // BLE CONTROL PLANE: also phones reachable only over their BLE link.
        let linkOnly = bleLinkedDeviceIDs.filter { peers.connectedSession(for: $0) == nil }
        let targets = only.map { [$0] } ?? (peers.connectedInOrder.map(\.deviceID) + linkOnly.sorted())
        for deviceID in targets where (telemetryAllowed(.battery, for: deviceID) || offeredOverLink(.battery, deviceID))
            && (force || lastSentBattery[deviceID] != status) {
            guard send(to: deviceID, kind: "battery.update", payload: plaintext, deliveryClass: .smallControl) else { continue }
            lastSentBattery[deviceID] = status
            NSLog("PLUGIN battery sent level=%d charging=%@", status.level, String(status.isCharging))
        }
    }

    /// Storage goes only to peers displaying this Mac, each behind its own 100 MiB dead-band.
    private func publishLocalStorage(force: Bool = false, linkDue: Bool = true) {
        guard !telemetrySubscribers.isEmpty, let status = currentMacStorageStatus(),
              let plaintext = try? JSONEncoder().encode(TelemetryPayload(
                version: 1, storageUsedBytes: status.usedBytes, storageTotalBytes: status.totalBytes
              )) else { return }
        for deviceID in telemetrySubscribers.deviceIDs where telemetryAllowed(.storage, for: deviceID) && telemetryDue(deviceID, linkDue) &&
            (force || telemetrySubscribers.shouldSend(storage: status, to: deviceID)) {
            guard send(to: deviceID, kind: "telemetry.update", payload: plaintext, deliveryClass: .smallControl) else { continue }
            telemetrySubscribers.sent(storage: status, to: deviceID)
            NSLog("PLUGIN storage sent usedBytes=%lld totalBytes=%lld", status.usedBytes, status.totalBytes)
        }
    }

    /// Mirrors [publishLocalStorage]: same subscribers, same per-subscriber dead-band.
    private func publishLocalMemory(force: Bool = false, linkDue: Bool = true) {
        guard !telemetrySubscribers.isEmpty, let status = currentMacMemoryStatus(),
              let plaintext = try? JSONEncoder().encode(TelemetryPayload(
                version: 1, memoryUsedBytes: status.usedBytes, memoryTotalBytes: status.totalBytes
              )) else { return }
        for deviceID in telemetrySubscribers.deviceIDs where telemetryAllowed(.memory, for: deviceID) && telemetryDue(deviceID, linkDue) &&
            (force || telemetrySubscribers.shouldSend(memory: status, to: deviceID)) {
            guard send(to: deviceID, kind: "telemetry.update", payload: plaintext, deliveryClass: .smallControl) else { continue }
            telemetrySubscribers.sent(memory: status, to: deviceID)
            NSLog("PLUGIN memory sent usedBytes=%lld totalBytes=%lld", status.usedBytes, status.totalBytes)
        }
    }

    /// One CPU sample per tick, shared by every subscriber. The first sample after the first
    /// subscribe only seeds the baseline; a read failure sends an explicit `cpuUnavailable`.
    private func publishLocalCpu(linkDue: Bool = true) {
        let targets = telemetrySubscribers.deviceIDs.filter { telemetryAllowed(.cpu, for: $0) && telemetryDue($0, linkDue) }
        guard !targets.isEmpty else { return }
        let sample = currentMacCpuSample()
        let previous = previousCpuSample
        let status: CpuStatus?
        if let sample {
            previousCpuSample = sample
            status = previous == nil ? nil : computeCpuPercent(previous: previous, current: sample)
        } else {
            status = .unavailable
        }
        guard let status else { return } // nil = first sample: seed only, send nothing
        var payload = TelemetryPayload(version: 1)
        switch status {
        case .available(let percent): payload.cpuPercent = percent
        case .unavailable: payload.cpuUnavailable = true
        }
        guard let plaintext = try? JSONEncoder().encode(payload) else { return }
        for deviceID in targets { send(to: deviceID, kind: "telemetry.update", payload: plaintext, deliveryClass: .smallControl) }
        NSLog("PLUGIN cpu sent %@", String(describing: status))
    }

    /// Thermal state (macOS never sends Celsius, see MacTemperature.swift) to every subscriber.
    private func publishLocalTemperature(linkDue: Bool = true) {
        let targets = telemetrySubscribers.deviceIDs.filter { telemetryAllowed(.temperature, for: $0) && telemetryDue($0, linkDue) }
        guard !targets.isEmpty else { return }
        var payload = TelemetryPayload(version: 1)
        let status = currentMacTemperatureStatus()
        switch status {
        case .known(let thermalState): payload.thermalState = thermalState
        case .unavailable: payload.temperatureUnavailable = true
        }
        guard let plaintext = try? JSONEncoder().encode(payload) else { return }
        for deviceID in targets { send(to: deviceID, kind: "telemetry.update", payload: plaintext, deliveryClass: .smallControl) }
        NSLog("PLUGIN temperature sent %@", String(describing: status))
    }

    /// Applies one telemetry.update from `sender` (its session or, BLE CONTROL PLANE, its link) for the
    /// metrics `enabled` allows. False when the payload is invalid (the caller decides what that ends).
    private func applyTelemetryUpdate(_ payload: TelemetryPayload, from sender: String, enabled: (TelunFeature) -> Bool) -> Bool {
        if enabled(.storage), let used = payload.storageUsedBytes, let total = payload.storageTotalBytes {
            guard total > 0, used >= 0, used <= total else { return false }
            telemetry.update(sender) { $0.storage = RemoteStorageStatus(usedBytes: used, totalBytes: total) }
            NSLog("PLUGIN storage received usedBytes=%lld totalBytes=%lld", used, total)
        }
        if enabled(.memory), let used = payload.memoryUsedBytes, let total = payload.memoryTotalBytes {
            guard total > 0, used >= 0, used <= total else { return false }
            telemetry.update(sender) { $0.memory = RemoteMemoryStatus(usedBytes: used, totalBytes: total) }
            NSLog("PLUGIN memory received usedBytes=%lld totalBytes=%lld", used, total)
        }
        if enabled(.cpu) {
            if payload.cpuUnavailable == true {
                telemetry.update(sender) { $0.cpu = .unavailable }
                NSLog("PLUGIN cpu received unavailable")
            } else if let percent = payload.cpuPercent {
                guard (0...100).contains(percent) else { return false }
                telemetry.update(sender) { $0.cpu = .available(percent) }
                NSLog("PLUGIN cpu received percent=%d", percent)
            }
        }
        if enabled(.temperature) {
            if payload.temperatureUnavailable == true {
                telemetry.update(sender) { $0.temperature = .unavailable }
                NSLog("PLUGIN temperature received unavailable")
            } else if let thermalState = payload.thermalState {
                telemetry.update(sender) { $0.temperature = .known(thermalState: thermalState, celsius: payload.temperatureCelsius) }
                NSLog("PLUGIN temperature received state=%@ celsius=%@", thermalState, payload.temperatureCelsius.map(String.init) ?? "nil")
            }
        }
        return true
    }

    /// MD-4c display side: the panel now shows `deviceID` (nil = panel closed). Subscribes exactly
    /// that peer and unsubscribes the previous one - never the routed peer by default.
    func showTelemetry(for deviceID: String?) {
        applyTelemetrySubscription(telemetrySubscription.show(deviceID) { [weak self] in
            self?.peers.connectedSession(for: $0) != nil || self?.bleLinkReady($0) == true
        })
    }

    private func applyTelemetrySubscription(_ changes: [TelemetrySubscription.Change]) {
        for change in changes {
            let (deviceID, kind): (String, String) = switch change {
            case .subscribe(let id): (id, "telemetry.subscribe")
            case .unsubscribe(let id): (id, "telemetry.unsubscribe")
            }
            let viaSession = peers.deliver(to: deviceID) { session in
                session.send(PairingMessage(kind: kind, sessionId: session.id))
                return true
            }
            // BLE CONTROL PLANE: without a session the subscription goes over the phone's link.
            if !viaSession { _ = bleCentral?.sendMessage(to: deviceID, kind: kind, plaintext: Data("{}".utf8)) }
        }
    }

    /// A peer opened its panel on this Mac: start (or join) the on-demand sampling loop and send it
    /// the current values right away.
    private func telemetrySubscribed(by deviceID: String) {
        if telemetrySubscribers.add(deviceID) {
            previousCpuSample = nil
            scheduleTelemetrySample()
        }
        publishLocalBattery(force: true, to: deviceID)
        publishLocalStorage(force: true)
        publishLocalMemory(force: true)
    }

    private func telemetryUnsubscribed(by deviceID: String) {
        if telemetrySubscribers.remove(deviceID) { stopTelemetrySamplingLoop() }
    }

    /// BLE CONTROL PLANE: a subscriber reachable only over its BLE link is sampled every 15 s, not every 3 s.
    private func telemetryDue(_ deviceID: String, _ linkDue: Bool) -> Bool {
        linkDue || peers.connectedSession(for: deviceID) != nil
    }

    private func scheduleTelemetrySample() {
        telemetrySamplingWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.telemetrySubscribers.isEmpty else { return }
            let linkDue = self.telemetryTick % 5 == 0 // 5 x 3 s
            self.telemetryTick += 1
            self.publishLocalStorage(linkDue: linkDue)
            self.publishLocalMemory(linkDue: linkDue)
            self.publishLocalCpu(linkDue: linkDue)
            self.publishLocalTemperature(linkDue: linkDue)
            self.scheduleTelemetrySample()
        }
        telemetrySamplingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private var telemetryTick = 0

    private func stopTelemetrySamplingLoop() {
        previousCpuSample = nil
        telemetrySamplingWorkItem?.cancel()
        telemetrySamplingWorkItem = nil
    }

    /// Compatibility path without an explicit target: the routed device.
    func findAndroid() {
        if let deviceID = activePeerID { startFinding(deviceID) }
    }

    /// MD-3: asks exactly `deviceID` to ring.
    @discardableResult
    func startFinding(_ deviceID: String) -> Bool {
        guard applicability(of: .findDevice, with: deviceID, localIsSource: true) == .offered || offeredOverLink(.findDevice, deviceID)
        else { return false }
        return sendFindCommand(kind: "find.start", to: deviceID)
    }

    /// MD-3: asks exactly `deviceID` to stop ringing; other devices keep ringing.
    @discardableResult
    func stopFinding(_ deviceID: String) -> Bool {
        sendFindCommand(kind: "find.stop", to: deviceID)
    }

    /// Stop everything this Mac knows about: silence this Mac (telling every peer that asked) and
    /// stop every peer we made ring. Used by the panel's Stop button and when the feature is
    /// turned off.
    func stopFinding() {
        stopLocalRinging()
        find.remoteRinging.forEach { stopFinding($0) }
    }

    /// Silences this Mac and tells each peer that asked for it that it stopped.
    func stopLocalRinging() {
        let requesters = find.stopLocalRinging()
        stopMacSound()
        requesters.forEach { sendFindCommand(kind: "find.stopped", to: $0) }
    }

    @discardableResult
    private func sendFindCommand(kind: String, to deviceID: String) -> Bool {
        guard let payload = try? JSONEncoder().encode(FindDevicePayload(alertId: "active")) else { return false }
        return send(to: deviceID, kind: kind, payload: payload, deliveryClass: .smallControl)
    }

    /// find.start / find.stop from `sender`, over its session or its BLE link.
    private func handleFindCommand(from sender: String, start: Bool) {
        if start && !settings.isEnabled(.findDevice, for: sender) { return }
        if start {
            if find.localRingRequested(by: sender) {
                startMacSound()
                if !macRinging { find.peerStopped(sender) } // no sound could start: this request is not served
            }
            sendFindCommand(kind: macRinging ? "find.started" : "find.stopped", to: sender)
        } else {
            if find.peerStopped(sender) { stopMacSound() }
            sendFindCommand(kind: "find.stopped", to: sender)
        }
        NSLog("PLUGIN find-device %@", start ? "started" : "stopped")
    }

    /// MD-3: a device's session ended - drop only that device's Ping and Find state.
    private func deviceSessionEnded(_ deviceID: String) {
        lastSentBattery[deviceID] = nil
        // Transition 8 (spec §5): events may have been lost before the end was noticed, also when a BLE
        // link takes over (the phone's re-post over it confirms what is still there).
        applyNotificationEvent(.routeLost(deviceID: deviceID))
        if webcam?.deviceID == deviceID { endWebcam() }
        endFileTransfers(of: deviceID) // MD-6
        quickActions.deviceEnded(deviceID) // MD-7
        sessionNoLongerSuspect(deviceID)
        // MD-10: that phone's player cannot be controlled any more - unless (P5) its authenticated BLE
        // link keeps Media Continuity going (MediaContinuityHold); then it goes when that link goes.
        if MediaContinuityHold.keepOnSessionEnd(phone: deviceID, shownFrom: mediaRemote.deviceID,
                                                mediaFlowedOverTCP: mediaFlowedOverTCP.contains(deviceID),
                                                bleLinkReady: bleLinkReady(deviceID),
                                                locallyAllowed: settings.isEnabled(.media, for: deviceID)) {
            mediaHeldOverBle = deviceID
            diagnostics.record(category: "media", event: "player_held", outcome: "ble_link", peer: deviceID)
        } else {
            if mediaRemote.deviceID == deviceID { mediaPlayerReset(deviceID) }
            mediaRemote.reset(deviceID: deviceID)
            mediaFlowedOverTCP.remove(deviceID)
        }
        // BLE CONTROL PLANE: clipboard, Find and the call card continue over the phone's BLE link.
        if !bleLinkReady(deviceID) { deviceUnreachable(deviceID) }
        if pings.deviceEnded(deviceID) { setTransientPingStatus("\(displayName(deviceID)) disconnected") }
        deviceDirectoryRevision += 1
    }

    /// MD-3: the local Find grant for this device was revoked - it may no longer make this Mac ring.
    private func deviceAuthorizationChanged(_ deviceID: String) {
        deviceDirectoryRevision += 1
        guard !settings.isEnabled(.findDevice, for: deviceID), find.localRequesters.contains(deviceID) else { return }
        if find.peerStopped(deviceID) { stopMacSound() }
        sendFindCommand(kind: "find.stopped", to: deviceID)
    }

    /// Connected devices to which `feature` is offered from this Mac (MD-3 target picker).
    /// BLE CONTROL PLANE: a phone reachable only over its BLE link is a target for the features that
    /// work over the link (clipboard, find), so its card keeps them instead of looking unpaired.
    func targets(for feature: FeatureApplicability.Feature) -> [DeviceDirectoryEntry] {
        deviceDirectory.filter { entry in
            if entry.connection == .connected {
                return applicability(of: feature, with: entry.deviceID, localIsSource: true) == .offered
            }
            return Self.linkFeatures[feature].map { offeredOverLink($0, entry.deviceID) } == true
        }
    }

    /// BLE CONTROL PLANE: the target-picker features that also work over a phone's BLE link alone.
    private static let linkFeatures: [FeatureApplicability.Feature: TelunFeature] = [
        .clipboard: .clipboard,
        .findDevice: .findDevice,
    ]

    func displayName(_ deviceID: String) -> String {
        device(deviceID)?.name ?? "The device"
    }

    private func startMacSound() {
        guard !macRinging else { return }
        guard let sound = NSSound(contentsOfFile: "/System/Library/Sounds/Funk.aiff", byReference: true) else { return }
        sound.loops = true
        findDeviceSound = sound
        macRinging = true
        sound.play()
    }

    private func stopMacSound() {
        findDeviceSound?.stop()
        findDeviceSound = nil
        macRinging = false
    }

    /// MD-6: "Send Files…" on a peer's card - the native picker, then one transfer per file to
    /// `deviceID`, whichever peer legacy features are routed to.
    func chooseAndSendFiles(to deviceID: String) {
        guard fileTargetAvailable(deviceID) else { return }
        // MenuBarExtra closes its transient window after invoking the action.
        // Present the picker on the next run-loop turn as an app-modal panel so
        // an LSUIElement app can reliably bring it in front of other windows (TLN-0027: from the run
        // loop, so sessions keep running while it is open).
        MainRunLoop.perform { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.title = "Send Files to \(self.displayName(deviceID))"
            panel.prompt = "Send"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            panel.level = .floating
            guard panel.runModal() == .OK else { return }
            panel.urls.forEach { self.sendFile($0, to: deviceID) }
        }
    }

    /// MD-6: one file to `deviceID` (the card's picker and Finder's "Send to Telun…").
    @discardableResult
    func sendFile(_ url: URL, to deviceID: String) -> Bool {
        guard fileTargetAvailable(deviceID) else { return false }
        guard url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            fileSendFailed("Only files can be sent, not folders", to: deviceID)
            return false
        }
        prepareFile(url, to: deviceID)
        return true
    }

    /// Whether a file can be offered to `deviceID` now; otherwise says why. Never picks another peer.
    func fileTargetAvailable(_ deviceID: String) -> Bool {
        guard peers.connectedSession(for: deviceID) != nil else {
            fileSendFailed(FileTransferText.notConnected(displayName(deviceID)), to: deviceID)
            return false
        }
        guard applicability(of: .files, with: deviceID, localIsSource: true) == .offered else {
            fileSendFailed(FileTransferText.turnedOff(on: displayName(deviceID)), to: deviceID)
            return false
        }
        return true
    }

    func exportDiagnostics() {
        let stateName: String
        switch state {
        case .idle: stateName = "idle"
        case .connecting: stateName = "connecting"
        case .connected: stateName = "connected"
        case .failed: stateName = "failed"
        }
        let localFeatures = Dictionary(uniqueKeysWithValues: TelunFeature.allCases.map {
            ($0, settings.isEnabled($0, for: nil))
        })
        // PERSISTENT DIAGNOSTICS V1: main-actor state is captured here; reading the on-disk history
        // (up to ~1 MB) and serialising happen off the main thread, so connections never wait for it.
        guard var payload = try? diagnostics.reportPayload(
            connectionState: stateName,
            transfers: Array(fileTransfers.values),
            localFeatures: localFeatures,
            remoteFeatures: remoteFeatures,
            peers: peerLinkReports(),
            retryShadow: retryShadow.report()
        ) else { return }
        payload["reachability"] = peerReachability().map { $0.json() }
        let persistentLog = diagnostics.persistentLogReader()
        DispatchQueue.global(qos: .userInitiated).async {
            payload["persistentLog"] = persistentLog()
            guard let report = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
            MainRunLoop.perform { Self.saveDiagnostics(report) } // TLN-0027: a save panel follows
        }
    }

    private static func saveDiagnostics(_ report: Data) {
        let panel = NSSavePanel()
        panel.title = "Export \(ProductName.display) Diagnostics"
        panel.nameFieldStringValue = "\(ProductName.display)-Diagnostics.json"
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? report.write(to: url, options: .atomic)
    }

    /// PERSISTENT DIAGNOSTICS V1: the raw JSONL files, for copying them off this Mac.
    func revealDiagnosticsFolder() {
        let directory = DiagnosticLog.defaultDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }

    func noteClipboardArrival(from deviceID: String, sensitive: SensitiveClipKind? = nil, changeCount: Int? = nil) {
        clipboardArrival = ClipboardArrival(count: (clipboardArrival?.count ?? 0) + 1, deviceName: displayName(deviceID), sensitive: sensitive,
                                            changeCount: sensitive == nil ? nil : changeCount)
    }

    /// "Clear now": the received code or password leaves the clipboard, if it is still there.
    func clearSensitiveClipboard() {
        guard let arrival = clipboardArrival, arrival.sensitive != nil, let changeCount = arrival.changeCount else { return }
        sensitiveClipboardExpiry.cancel()
        if sensitiveClipboardExpiry.clearIfUnchanged(changeCount) {
            clipboardAutoSendGate.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
            diagnostics.record(category: "clipboard", event: "sensitive_cleared", outcome: "user")
        }
        sensitiveClipboardEnded()
    }

    /// The received code or password is gone (cleared, or the user copied something else): no countdown is left.
    func sensitiveClipboardEnded() {
        guard let arrival = clipboardArrival, arrival.sensitive != nil else { return }
        clipboardArrival = ClipboardArrival(count: arrival.count, deviceName: arrival.deviceName)
    }

    /// M1: a received file is announced with a notification (Show in Finder / Open) instead of
    /// opening Finder and taking focus.
    func notifyReceivedFile(_ url: URL, from deviceID: String) {
        guard let file = ReceivedFilesBatch.File(url) else { return }
        // One batch while the phone is still sending: a file that finishes with more of the same
        // device's files in flight keeps the batch open for the next one.
        let continuing = receivingMore.contains(deviceID)
        if incomingFiles.keys.contains(where: { $0.deviceID == deviceID }) { receivingMore.insert(deviceID) } else { receivingMore.remove(deviceID) }
        recentFiles = RecentFiles.adding(RecentFile(url: url, from: displayName(deviceID), at: Date(), deviceID: deviceID),
                                         to: recentFiles, continuing: continuing, grouping: settings.groupReceivedFiles)
        // Settings ▸ Features: a received photo or video is also added to Photos (a copy; the file
        // stays here). Photo Sync's own files never come through here, so nothing is added twice.
        if settings.addReceivedToPhotos, let isVideo = PhotosImport.isVideo(url) {
            PhotosImport.importAsset(at: url, isVideo: isVideo) { _ in }
        }
        // The notch says "Received" and the panel keeps the file to drag out: no banner on top.
        if notchShowsMoments { return }
        let batch = ReceivedFilesBatch.adding(file, deviceID: deviceID, at: ProcessInfo.processInfo.systemUptime, to: receivedFilesBatch)
        receivedFilesBatch = batch
        let content = UNMutableNotificationContent()
        content.title = batch.title
        content.body = batch.body(deviceName: displayName(deviceID))
        content.categoryIdentifier = batch.categoryIdentifier
        content.userInfo = batch.userInfo
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: batch.identifier, content: content, trigger: nil))
    }

    /// P2 PEER REACHABILITY (read-only): every trusted or connected peer across TCP, BLE, discovery
    /// and proven feature freshness. Reads existing state only; sends nothing and decides nothing.
    func peerReachability() -> [PeerReachability] {
        let ble = bleCentral?.statusSnapshot()
        let ids = Set(registry.trustedDeviceIDs).union(peers.connectedInOrder.map(\.deviceID))
        return ids.sorted().map { peerReachability(for: $0, ble: ble) }
    }

    private func peerReachability(for id: String, ble: (running: Bool, bluetoothOn: Bool?, links: [String: BleLinkStatus])?) -> PeerReachability {
            let session = peers.connectedSession(for: id)
            return PeerReachabilityBuilder.build(PeerReachabilityBuilder.Inputs(
                deviceID: id,
                tcpState: peers.state(of: id),
                tcpLastReceivedAt: session?.lastReceivedAt,
                tcpHeartbeatSupported: session?.heartbeatSupported ?? false,
                link: linkOutages.links[id],
                bleRunning: ble?.running ?? false,
                bluetoothOn: ble?.bluetoothOn,
                bleLink: ble?.links[id],
                presence: registry.presence[id],
                capabilitiesReceived: peers.capabilities(for: id) != nil,
                resyncVerified: session?.resyncVerified ?? [],
                bleMediaVerified: ble?.links[id].map { bleMediaEvidence[id] == $0.session } ?? false,
                peerIsAndroid: registry.device(id)?.platform == "android" || registry.presence[id]?.platform == "android",
                preferred: settings.preferredDeviceID == id,
                active: activePeerID == id
            ), now: Date())
    }

    /// CONNECTIVITY DIAGNOSTICS V1: every trusted, connected or recently failing peer.
    private func peerLinkReports() -> [PeerLinkReport] {
        let ids = Set(registry.trustedDeviceIDs).union(peers.connectedInOrder.map(\.deviceID))
        return ids.sorted().map { id in
            PeerLinkReport(
                deviceID: id,
                state: String(describing: peers.state(of: id)),
                lastReceivedAgeMs: peers.connectedSession(for: id).map { Int64(Date().timeIntervalSince($0.lastReceivedAt) * 1000) },
                reconnectAttempts: reconnectAttempts[id, default: 0],
                link: linkOutages.links[id],
                lastOutage: linkOutages.lastOutages[id]
            )
        }
    }

    private func recordLink(_ events: [LinkEvent]) {
        events.forEach { diagnostics.record($0) }
    }

    /// A folder (ux 2026-11-22): every file in it, the phone rebuilds the folder. Over the limits
    /// the user can send it as one .zip instead.
    func sendFolder(_ folder: URL, to deviceID: String) {
        guard fileTargetAvailable(deviceID) else { return }
        let name = folder.lastPathComponent
        fileTransferStatus = "Preparing \(name)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plan = FolderSend.plan(folder)
            MainRunLoop.perform { // TLN-0027: the "too large" alert may follow
                guard let self else { return }
                switch plan {
                case .empty:
                    self.fileSendFailed("\(name) has no files to send", to: deviceID)
                case let .tooLarge(files, _):
                    let alert = NSAlert()
                    alert.messageText = files > FolderSend.maxFiles ? "\(name) has more than \(FolderSend.maxFiles.formatted()) files"
                                                                     : "\(name) is larger than 4 GB"
                    alert.informativeText = "\(ProductName.display) sends up to \(FolderSend.maxFiles.formatted()) files or 4 GB at a time. Send it as one .zip instead?"
                    alert.addButton(withTitle: "Send as .zip")
                    alert.addButton(withTitle: "Cancel")
                    guard NotchModal.runAlert(alert) == .alertFirstButtonReturn else { return }
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        let zip = FolderSend.zipWhole(folder)
                        DispatchQueue.main.async {
                            guard let self else { return }
                            if let zip { self.prepareFile(zip, to: deviceID) } else { self.fileSendFailed("Couldn't zip \(name)", to: deviceID) }
                        }
                    }
                case let .files(items):
                    self.sendFolderItems(items[...], to: deviceID, batch: UUID().uuidString.lowercased())
                }
            }
        }
    }

    /// A folder's files a few at a time (review 2026-11-23, F1): each open transfer holds a file
    /// handle, and a thousand at once would exhaust them. The rest wait until some finish.
    private func sendFolderItems(_ items: ArraySlice<FolderSend.Item>, to deviceID: String, batch: String) {
        guard !items.isEmpty, peers.connectedSession(for: deviceID) != nil else { return }
        let inFlight = filePreparations.values.filter { $0.0 == deviceID }.count +
            fileTransfers.values.filter { $0.outgoing && $0.active && $0.deviceID == deviceID }.count
        let room = max(0, Self.folderSendConcurrency - inFlight)
        for item in items.prefix(room) { prepareFile(item.url, to: deviceID, folder: item.folder, folderBatch: batch) }
        let rest = items.dropFirst(room)
        guard !rest.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.sendFolderItems(rest, to: deviceID, batch: batch)
        }
    }

    /// TLN-0026: one at a time, as every other send (was 8).
    private static let folderSendConcurrency = 1

    /// A package (a .pages document, an .app) is one item to the user: it goes as `<Name>.zip`.
    func sendPackage(_ url: URL, to deviceID: String) {
        guard fileTargetAvailable(deviceID) else { return }
        fileTransferStatus = "Preparing \(url.lastPathComponent)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let zip = FolderSend.zipWhole(url)
            DispatchQueue.main.async {
                guard let self else { return }
                if let zip { self.prepareFile(zip, to: deviceID) } else { self.fileSendFailed("Couldn't zip \(url.lastPathComponent)", to: deviceID) }
            }
        }
    }

    /// TLN-0026: files waiting to be offered, per device, in order. All at once split the link (one
    /// photo took minutes); now one outgoing transfer per device runs and the next starts when it ends.
    private var sendQueue: [String: [QueuedSend]] = [:]
    private var pumpingSendQueue = false

    private struct QueuedSend {
        let rowKey: FileTransferKey
        let url: URL
        let folder: String?
        let folderBatch: String?
    }

    private func isSendingFile(to deviceID: String) -> Bool {
        filePreparations.values.contains { $0.deviceID == deviceID } || outgoingFiles.keys.contains { $0.deviceID == deviceID }
    }

    /// A queued row's transfer id (never a real one: those are UUIDs).
    private static let queuedRowPrefix = "queued-"

    private func prepareFile(_ url: URL, to deviceID: String, folder: String? = nil, folderBatch: String? = nil) {
        guard !isSendingFile(to: deviceID) else {
            let rowKey = FileTransferKey(deviceID: deviceID, transferID: Self.queuedRowPrefix + UUID().uuidString.lowercased())
            sendQueue[deviceID, default: []].append(QueuedSend(rowKey: rowKey, url: url, folder: folder, folderBatch: folderBatch))
            updateFileTransfer(rowKey, name: url.lastPathComponent, status: FileTransferText.queued(for: displayName(deviceID)), active: true, outgoing: true)
            return
        }
        startPreparingFile(url, to: deviceID, folder: folder, folderBatch: folderBatch)
    }

    /// The next queued file of every device that is free now (called whenever a transfer ends).
    private func pumpSendQueue() {
        guard !pumpingSendQueue else { return }
        pumpingSendQueue = true
        defer { pumpingSendQueue = false }
        for deviceID in Array(sendQueue.keys) where !isSendingFile(to: deviceID) {
            guard var queue = sendQueue[deviceID], !queue.isEmpty else { sendQueue[deviceID] = nil; continue }
            let next = queue.removeFirst()
            sendQueue[deviceID] = queue.isEmpty ? nil : queue
            fileTransfers[next.rowKey.rowID] = nil
            startPreparingFile(next.url, to: deviceID, folder: next.folder, folderBatch: next.folderBatch)
        }
    }

    /// Drops [deviceID]'s queue (or every queue): its rows end with [status].
    private func dropSendQueue(_ deviceID: String?, status: String) {
        let ids = deviceID.map { [$0] } ?? Array(sendQueue.keys)
        for id in ids {
            let queued = sendQueue.removeValue(forKey: id) ?? []
            queued.forEach { markFileTransferFinished($0.rowKey, status: status) }
        }
    }

    /// Streams `transfer` on a background queue; `completion` gets files.complete (or why it failed) on the main actor.
    func streamFile(
        _ transfer: OutgoingFileTransfer,
        through session: Session,
        peerName: String,
        status: @escaping @MainActor (String) -> Void,
        completion: @escaping @MainActor (Result<PairingMessage, Error>) -> Void
    ) {
        // sendAndWait is the one Session call that is safe off the main thread (it only hands bytes to TLS).
        nonisolated(unsafe) let session = session
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let message = try transfer.stream(
                    sessionID: session.id,
                    transmit: { session.sendAndWait($0) },
                    progress: { detail in
                        DispatchQueue.main.async { status(FileTransferText.sending(transfer.displayName, to: peerName, progress: detail)) }
                    }
                )
                DispatchQueue.main.async { status(FileTransferText.verifying(transfer.displayName, on: peerName)) }
                DispatchQueue.main.async { completion(.success(message)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private func startPreparingFile(_ url: URL, to deviceID: String, folder: String? = nil, folderBatch: String? = nil) {
        let peerName = displayName(deviceID)
        let preparationID = UUID()
        let cancellation = FileCancellationToken()
        filePreparations[preparationID] = (deviceID, cancellation)
        beginFileTransferUI()
        fileTransferStatus = "Preparing \(url.lastPathComponent) for \(peerName)…"
        diagnostics.record(category: "transfer", event: "send_started")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let transfer = try OutgoingFileTransfer(url: url, cancellation: cancellation, folder: folder, folderBatch: folderBatch)
                DispatchQueue.main.async {
                    guard let self, self.filePreparations.removeValue(forKey: preparationID) != nil else { return }
                    // The target was fixed when the user chose it; it is never replaced by another peer.
                    guard let current = self.peers.connectedSession(for: deviceID) else {
                        self.fileSendFailed(FileTransferText.notConnected(peerName), to: deviceID)
                        self.refreshFileTransferActive()
                        return
                    }
                    let key = FileTransferKey(deviceID: deviceID, transferID: transfer.transferID)
                    do {
                        let payload = try JSONEncoder().encode(transfer.offer)
                        guard let message = self.featureMessage("files.offer", payload: payload, in: current, transferID: transfer.transferID) else {
                            throw PairingError.invalidMessage
                        }
                        self.outgoingFiles.insert(transfer, for: key)
                        self.outgoingFileSources[key] = url
                        let status = FileTransferText.waiting(for: peerName)
                        self.updateFileTransfer(key, name: transfer.displayName, status: status, active: true, outgoing: true)
                        current.send(message)
                        self.fileTransferStatus = status
                    } catch {
                        self.fileSendFailed("Could not prepare \(url.lastPathComponent) for \(peerName)", to: deviceID)
                        self.refreshFileTransferActive()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.filePreparations.removeValue(forKey: preparationID) != nil else { return }
                    self.fileSendFailed("Could not read \(url.lastPathComponent)", to: deviceID)
                    self.refreshFileTransferActive()
                }
            }
        }
    }

    func cancelFileTransfer() {
        dropSendQueue(nil, status: "Transfer cancelled") // first: nothing queued may start meanwhile
        filePreparations.values.forEach { $0.cancellation.cancel() }
        filePreparations.removeAll()
        Set(incomingFiles.keys).union(outgoingFiles.keys).forEach(cancelFileTransfer)
        fileTransferStatus = "Transfer cancelled"
        refreshFileTransferActive()
    }

    func cancelFileTransfer(id rowID: String) {
        guard let key = FileTransferKey(rowID: rowID) else { return }
        if key.transferID.hasPrefix(Self.queuedRowPrefix) {
            sendQueue[key.deviceID]?.removeAll { $0.rowKey == key }
            if sendQueue[key.deviceID]?.isEmpty == true { sendQueue[key.deviceID] = nil }
            markFileTransferFinished(key, status: "Transfer cancelled")
            fileTransferStatus = "Transfer cancelled"
            return
        }
        cancelFileTransfer(key)
        fileTransferStatus = "Transfer cancelled"
    }

    /// Cancels one transfer: only its own peer is told, nothing else is touched.
    func cancelFileTransfer(_ key: FileTransferKey) {
        markTransferCancelled(key)
        if let session = peers.connectedSession(for: key.deviceID) {
            session.send(PairingMessage(kind: "files.cancel", sessionId: session.id, transferId: key.transferID))
        }
        incomingFiles.remove(key)?.cancel()
        incomingSyncAssets.removeValue(forKey: key)
        outgoingFiles.remove(key)?.cancel()
        markFileTransferFinished(key, status: "Transfer cancelled")
    }

    /// Retries to the same peer; if it is gone, says so instead of using another one.
    func retryFileTransfer(id rowID: String) {
        guard let key = FileTransferKey(rowID: rowID), let url = outgoingFileSources[key] else { return }
        let peerName = displayName(key.deviceID)
        guard peers.connectedSession(for: key.deviceID) != nil else {
            markFileTransferFinished(key, status: FileTransferText.reconnectToRetry(peerName))
            return
        }
        guard applicability(of: .files, with: key.deviceID, localIsSource: true) == .offered else {
            markFileTransferFinished(key, status: FileTransferText.turnedOff(on: peerName))
            return
        }
        fileTransfers.removeValue(forKey: key.rowID)
        outgoingFileSources.removeValue(forKey: key)
        diagnostics.record(category: "transfer", event: "retry_started")
        prepareFile(url, to: key.deviceID)
    }

    func clearTransferHistory() {
        let inactiveIDs = fileTransfers.values.filter { !$0.active }.map(\.id)
        inactiveIDs.compactMap(FileTransferKey.init(rowID:)).forEach { outgoingFileSources.removeValue(forKey: $0) }
        fileTransfers = fileTransfers.filter { $0.value.active }
        refreshFileTransferActive()
    }

    /// MD-6: a peer's session ended - only its transfers end (marked interrupted; outgoing ones
    /// can be retried to the same peer). Other peers' transfers continue untouched.
    private func endFileTransfers(of deviceID: String) {
        let incoming = incomingFiles.removeAll(deviceID: deviceID)
        let outgoing = outgoingFiles.removeAll(deviceID: deviceID)
        for (key, transfer) in incoming {
            transfer.cancel()
            incomingSyncAssets.removeValue(forKey: key)
            cancelledFileTransfers.insert(key)
        }
        for (key, transfer) in outgoing {
            transfer.cancel()
            cancelledFileTransfers.insert(key)
        }
        for (id, preparation) in filePreparations where preparation.deviceID == deviceID {
            preparation.cancellation.cancel()
            filePreparations.removeValue(forKey: id)
        }
        sendQueue[deviceID] = nil // TLN-0026: its queued rows end below with the rest
        // Outgoing rows stay retryable (to this same peer) while their source is known.
        let status = "Transfer with \(displayName(deviceID)) interrupted — reconnect to retry"
        fileTransfers.values.filter { $0.active && $0.deviceID == deviceID }
            .compactMap { FileTransferKey(rowID: $0.id) }
            .forEach { markFileTransferFinished($0, status: status) }
        refreshFileTransferActive()
        if !outgoing.isEmpty {
            fileSendFailed(status, to: deviceID)
        }
        if !incoming.isEmpty || !outgoing.isEmpty {
            fileTransferStatus = "File transfer with \(displayName(deviceID)) interrupted"
            diagnostics.record(category: "transfer", event: "interrupted", outcome: "retry_available")
        }
    }

    /// MD-6: the peer turned file transfer off (features.update) - its transfers stop; others continue.
    private func peerTurnedFilesOff(_ deviceID: String) {
        // Incoming Photo Sync assets are gated by .photoSync, not .files: they continue.
        let keys = (incomingFiles.keys + outgoingFiles.keys)
            .filter { $0.deviceID == deviceID && incomingSyncAssets[$0] == nil }
        guard !keys.isEmpty else { return }
        let sending = keys.contains { outgoingFiles.contains($0) }
        keys.forEach(cancelFileTransfer)
        fileTransferStatus = FileTransferText.turnedOff(on: displayName(deviceID))
        if sending { fileSendFailed(FileTransferText.turnedOff(on: displayName(deviceID)), to: deviceID) }
    }

    /// PROD-30: a send to `deviceID` failed. The device's card says why and a notification says it
    /// wherever the send started (the notch says nothing about a failure). A burst - a folder the
    /// peer refuses file by file - replaces one notification and plays its sound once.
    func fileSendFailed(_ text: String, to deviceID: String) {
        fileTransferStatus = text
        briefFileFailure.show(FileSendFailure(deviceID: deviceID, text: text), for: 12)
        diagnostics.record(category: "transfer", event: "send_failed")
        let now = ProcessInfo.processInfo.systemUptime
        let quiet = lastFileSendFailureAlert[deviceID].map { now - $0 < 10 } ?? false
        lastFileSendFailureAlert[deviceID] = now
        let content = UNMutableNotificationContent()
        content.title = FileTransferText.notSentTitle
        content.body = text
        if !quiet { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "telun.file-send-failed.\(deviceID)", content: content, trigger: nil))
    }

    func showFileTransferWindow() {
        if fileTransferWindow == nil {
            fileTransferWindow = FileTransferWindowController(pairing: self)
        }
        fileTransferWindow?.show()
    }

    /// Webcam (ux 2026-11-22): asks the routed phone, which shows a notification with Start; the
    /// camera never turns on without that tap. The lens and quality come from Settings ▸ Webcam.
    /// Labs ▸ Webcam on this Mac (the notch and panel show the button only then).
    var webcamLabsEnabled: Bool { settings.webcamEnabled }

    // MARK: Labs, Phone & Messages (features/phone-apps)

    var phoneAppsLabsEnabled: Bool { settings.phoneAppsEnabled }

    /// Where this Mac's identity key lives, as reported by the key itself; nil while there is no key.
    var identityProtection: IdentityProtection? { identity.protection }

    /// Features ▸ Screen sharing on this Mac: the Screen button and its window.
    var screenShareEnabled: Bool { settings.screenShareEnabled }

    /// PROD-13 in the notch call card: Calendar lines for this call. The contact comes from the phone
    /// the windows show; with none read yet (Phone never opened) they are read now, for the next line.
    func callCalendarNotes(_ call: RemoteCallStatus) -> (theirs: String?, mine: String?) {
        var emails: [String] = []
        // The contacts also give the call its caller's name (UX 2026-11-26), Calendar or not.
        if settings.phoneAppsEnabled, preparePhoneApps(phoneApps.boundPhone == nil ? call.deviceID : nil),
           phoneApps.boundPhone == call.deviceID {
            if phoneApps.contacts.isEmpty, phoneApps.status(of: "contacts") != .loading { phoneApps.refresh("contacts") }
            emails = phoneApps.contact(forCaller: call.caller, detail: call.detail)?.emails ?? []
        }
        guard calendarAvailability.access == .granted else { return (nil, nil) }
        return calendarAvailability.callNotes(contactEmails: emails)
    }

    /// UX 2026-11-26: the notch names the caller from the phone's contacts when this Mac has them.
    func callerName(_ call: RemoteCallStatus) -> String? {
        guard settings.phoneAppsEnabled, phoneApps.boundPhone == call.deviceID,
              let name = phoneApps.contact(forCaller: call.caller, detail: call.detail)?.name, !name.isEmpty else { return nil }
        return name
    }

    func showPhoneApp(on phone: String? = nil) {
        guard preparePhoneApps(phone) else { return }
        phoneAppsWindows.showPhone()
        phoneApps.windowsShown()
    }

    func showMessagesApp(address: String? = nil, on phone: String? = nil) {
        guard preparePhoneApps(phone) else { return }
        phoneAppsWindows.showMessages(address: address)
        phoneApps.windowsShown()
    }

    /// The phones the windows can show (paired Android phones), for the picker; connected first.
    func phoneAppsChoices() -> [PhoneAppsChoice] {
        registry.trustedDeviceIDs.filter(isPhoneAppsPhone)
            .map { PhoneAppsChoice(deviceID: $0, name: displayName($0), connected: phoneAppsReachable($0)) }
            .sorted { ($0.connected ? 0 : 1, $0.name) < ($1.connected ? 0 : 1, $1.name) }
    }

    /// TLN-0021: an Android phone by its pin record, else by its discovery advert (a record written
    /// without a platform stays without one), else because it answered these windows before. The
    /// phone shown is always a choice, so the picker can always switch back to it.
    private func isPhoneAppsPhone(_ deviceID: String) -> Bool {
        DevicePlatform(hint: registry.device(deviceID)?.platform) == .android
            || DevicePlatform(hint: registry.presence[deviceID]?.platform) == .android
            || phoneAppsAnswered.contains(deviceID)
            || deviceID == phoneApps.boundPhone
    }

    /// Phones that answered a Phone & Messages request in this run (TLN-0021).
    private var phoneAppsAnswered: Set<String> = []

    /// The picker (ux 2026-11-24): another phone, never while a text is on its way.
    func choosePhoneAppsPhone(_ phone: String) {
        guard !phoneApps.isSending, phoneAppsChoices().contains(where: { $0.deviceID == phone }) else { return }
        let changed = phone != phoneApps.boundPhone
        phoneApps.bind(to: phone, name: displayName(phone))
        if changed { phoneApps.reloadForNewPhone() }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Showing \(displayName(phone))", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func phoneAppsReachable(_ phone: String) -> Bool {
        peers.connectedSession(for: phone) != nil || bleLinkReady(phone)
    }

    /// Review 2026-11-24 (F1, F5, ux): the windows show one phone chosen on purpose, never the routed
    /// one. In order: the phone asked for (a card, a notification), the one shown, the only reachable one.
    private func preparePhoneApps(_ phone: String?) -> Bool {
        guard settings.phoneAppsEnabled else { return false }
        phoneApps.send = { [weak self] phone, kind, payload in
            guard let self else { return false }
            // TLN-0020: every request says whether and how it left, or why not (kind and list only).
            let what = payload["what"] as? String
            let bound = self.phoneApps.boundPhone.map { String($0.prefix(8)) }
            let diagnostics = self.diagnostics
            func notSent(_ reason: String) -> Bool {
                diagnostics.record(category: "phone_apps", event: "request_not_sent", outcome: reason, peer: phone,
                                   data: ["kind": kind, "what": what, "bound": bound])
                return false
            }
            guard self.settings.phoneAppsEnabled else { return notSent("labs_off") }
            guard phone == self.phoneApps.boundPhone else { return notSent("not_bound_phone") }
            guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return notSent("invalid") }
            // A photo's pieces need the session; over the BLE link a message is at most 8 KiB.
            let onWifi = self.phoneApps.onWifi(phone)
            guard data.count <= (onWifi ? 48_000 : BleWire.maxMessagePlaintext) else { return notSent("too_large") }
            // Its session when connected, else its BLE link (PeerDelivery); never another phone.
            let sent = self.send(to: phone, kind: kind, payload: data, deliveryClass: .smallControl)
            guard sent else { return notSent("unreachable") }
            self.diagnostics.record(category: "phone_apps", event: "request_sent", outcome: onWifi ? "wifi" : "link", peer: phone,
                                    data: ["kind": kind, "what": what])
            return true
        }
        phoneApps.noPhoneBound = { [weak self] what in
            self?.diagnostics.record(category: "phone_apps", event: "request_not_sent", outcome: "no_phone_bound", data: ["what": what])
        }
        phoneApps.onWifi = { [weak self] phone in
            guard let self else { return false }
            return self.peers.connectedSession(for: phone) != nil && !self.sessionSuspect.contains(phone)
        }
        phoneApps.windowsVisible = { [weak self] in self?.phoneAppsWindowsStorage?.anyVisible ?? false }
        let choices = phoneAppsChoices().filter { settings.phoneAppsPhones.contains($0.deviceID) }
        let known = Set(choices.map(\.deviceID))
        let reachable = Set(choices.filter(\.connected).map(\.deviceID))
        // TLN-0019: the phone shown last wins only while it can answer; else the windows opened on
        // a phone that was asleep (another one connected) and showed nothing.
        let chosen = phone.flatMap { known.contains($0) ? $0 : nil }
            ?? phoneApps.boundPhone.flatMap { reachable.contains($0) ? $0 : nil }
            ?? choices.first(where: \.connected)?.deviceID
            ?? phoneApps.boundPhone.flatMap { known.contains($0) ? $0 : nil }
            ?? choices.first?.deviceID
        if let chosen, !(phoneApps.isSending && chosen != phoneApps.boundPhone) {
            let changed = chosen != phoneApps.boundPhone
            phoneApps.bind(to: chosen, name: displayName(chosen))
            // Windows already open read nothing on their own (TLN-0019); new ones read when they appear.
            if changed, phoneAppsWindowsStorage?.anyVisible == true { phoneApps.reloadForNewPhone() }
        }
        return true
    }

    /// From the Telun Phone / Telun Messages launchers. With Labs off, it says where to turn it on.
    func openAppLink(_ link: TelunAppLink) {
        switch link {
        case .toggleBluetoothOnly, .toggleConnection: toggleFromControlCenter(link); return
        case .phone, .messages: break
        }
        guard settings.phoneAppsEnabled else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Phone & Messages is off"
            alert.informativeText = "Turn it on in Telun Settings ▸ Labs on this Mac. Your phone asks you to allow it."
            _ = NotchModal.runAlert(alert)
            return
        }
        switch link {
        case .phone: showPhoneApp()
        case let .messages(to): showMessagesApp(address: to)
        case .toggleBluetoothOnly, .toggleConnection: break
        }
    }

    /// PROD-57: the phone a Control Center toggle acts on: the routed phone, else the one that is not Automatic, else the
    /// only paired phone; with several and none of those there is none (it never guesses among phones).
    private var controlCenterTarget: String? {
        let paired = trustedDevices.map(\.id)
        return deviceDirectory.first(where: \.isRouted)?.deviceID
            ?? paired.first { connectionModes.mode(of: $0) != .automatic }
            ?? (paired.count == 1 ? paired.first : nil)
    }

    /// A telun://mode link: flips the mode the way the toggle would.
    private func toggleFromControlCenter(_ link: TelunAppLink) {
        guard let target = controlCenterTarget else { return }
        let current = connectionModes.mode(of: target)
        switch link {
        case .toggleConnection: applyControlCenterMode(current == .disconnected ? .automatic : .disconnected, for: target, control: "connection")
        case .toggleBluetoothOnly: applyControlCenterMode(current == .bluetoothOnly ? .automatic : .bluetoothOnly, for: target, control: "bluetooth_only")
        case .phone, .messages: break
        }
    }

    /// A toggle in Control Center was switched. The controls are reloaded afterwards in any case, so a refused or
    /// cancelled request shows the real state again.
    private func applyControlRequest(_ request: ControlCenterBridge.Request) {
        defer { publishControlCenterState(force: true) }
        // Review N2: the confirmation is modal and the request handler still runs under it; a second toggle meanwhile is
        // dropped (its control is reloaded to the real state), else it would nest a second alert and be overwritten.
        guard !controlCenterConfirming, let target = controlCenterTarget else { return }
        let current = connectionModes.mode(of: target)
        if request.control == "action" {
            let commands: [String: DeviceCommand] = [
                "clipboard": .clipboard, "link": .linkToPhone, "call": .callFromClipboard,
                "files": .sendFiles, "screen": .screenShare, "webcam": .webcam,
            ]
            guard let action = request.action, let command = commands[action] else { return }
            diagnostics.record(category: "reconnect", event: "control_center", outcome: "action_\(action)", peer: target)
            PairingActions(pairing: self).perform(command, on: target)
        } else if request.control == "ring" {
            diagnostics.record(category: "reconnect", event: "control_center", outcome: request.value ? "ring" : "stop_ring", peer: target)
            PairingActions(pairing: self).perform(request.value ? .ring : .stopRing, on: target)
        } else if request.control == "connection" {
            applyControlCenterMode(request.value ? (current == .disconnected ? .automatic : current) : .disconnected, for: target, control: "connection")
        } else {
            applyControlCenterMode(request.value ? .bluetoothOnly : (current == .bluetoothOnly ? .automatic : current), for: target, control: "bluetooth_only")
        }
    }

    private func publishControlCenterState(force: Bool = false) {
        guard let controlCenter else { return }
        guard let target = controlCenterTarget else {
            controlCenter.publish(.init(available: false, connected: false, bluetoothOnly: false, phoneName: nil, ringing: false), force: force)
            return
        }
        let mode = connectionModes.mode(of: target)
        controlCenter.publish(.init(available: true, connected: mode != .disconnected, bluetoothOnly: mode == .bluetoothOnly,
                                    phoneName: trustedDevices.first { $0.id == target }?.name,
                                    ringing: find.isRinging(target)), force: force)
    }

    private func applyControlCenterMode(_ mode: ConnectionMode, for target: String, control: String) {
        let current = connectionModes.mode(of: target)
        guard mode != current else { return }
        diagnostics.record(category: "reconnect", event: "control_center", outcome: control, peer: target)
        // Security review M-1: any app can open the link or write a request. Leaving Disconnected shares again, so the
        // user confirms it here; the other way (less sharing) needs no confirmation.
        if current == .disconnected {
            let name = trustedDevices.first { $0.id == target }?.name ?? "your phone"
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Connect to \(name)?"
            alert.informativeText = "Notifications, calls and the clipboard will be shared again."
            alert.addButton(withTitle: "Connect")
            alert.addButton(withTitle: "Cancel")
            controlCenterConfirming = true
            let confirmed = NotchModal.runAlert(alert) == .alertFirstButtonReturn
            controlCenterConfirming = false
            // Changed meanwhile (the phone, the panel): the answer was to a question that no longer holds.
            guard confirmed, connectionModes.mode(of: target) == current else { return }
        }
        setConnectionMode(mode, for: target)
    }

    /// Turned off here: the windows close and nothing of the phone's stays in memory.
    func phoneAppsTurnedOff() {
        phoneAppsWindowsStorage?.closeAll()
        phoneApps.reset()
    }

    /// Settings ▸ Labs: ask this phone to let this Mac use Phone & Messages. The phone shows a notification and its
    /// user decides; nothing is on until its answer (`phone.enable.result`) says so.
    func requestPhoneApps(_ deviceID: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: ["version": 1]) else { return }
        guard send(to: deviceID, kind: "phone.enable", payload: data, deliveryClass: .sessionOnly) else {
            settings.setPhoneAppsRequest(deviceID, .unreachable)
            return
        }
        let since = Date()
        settings.setPhoneAppsRequest(deviceID, .waiting(since: since))
        // An unanswered request ends by itself (the phone drops it after the same time).
        DispatchQueue.main.asyncAfter(deadline: .now() + 15 * 60) { [weak self] in
            guard let self, case .waiting(let started)? = self.settings.phoneAppsRequests[deviceID], started == since else { return }
            self.settings.setPhoneAppsRequest(deviceID, nil)
        }
    }

    /// Settings ▸ Labs: turn Phone & Messages off for this phone; the phone is told and ends the grant.
    func disablePhoneApps(_ deviceID: String) {
        settings.setPhoneAppsRequest(deviceID, nil)
        settings.setPhoneAppsGranted(deviceID, false)
        if let data = try? JSONSerialization.data(withJSONObject: ["version": 1]) {
            _ = send(to: deviceID, kind: "phone.disable", payload: data, deliveryClass: .sessionOnly)
        }
        if phoneApps.boundPhone == deviceID || !settings.phoneAppsEnabled { phoneAppsTurnedOff() }
    }

    /// `phone.enable.result` from the phone that was asked: granted, declined, permission missing, or turned off there.
    private func receivePhoneEnableResult(_ message: PairingMessage, current: Session) {
        guard message.sessionId == current.id, let deviceID = peers.connectedDeviceID(of: current),
              let id = message.messageId, let data = openPayload(message, id: id, in: current), data.count <= 1_024,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = body["state"] as? String else { return }
        let waiting: Bool = { if case .waiting? = settings.phoneAppsRequests[deviceID] { return true } else { return false } }()
        diagnostics.record(category: "phone_apps", event: "enable_result", outcome: state, peer: deviceID)
        switch state {
        case "granted": settings.setPhoneAppsGranted(deviceID, true)
        case "off":
            settings.setPhoneAppsGranted(deviceID, false)
            settings.setPhoneAppsRequest(deviceID, nil)
            if !settings.phoneAppsEnabled { phoneAppsTurnedOff() }
        case "declined" where waiting: settings.setPhoneAppsRequest(deviceID, .declined)
        case "permission" where waiting: settings.setPhoneAppsRequest(deviceID, .permissionNeeded)
        default: break
        }
    }

    /// `phone.page`, `phone.changed`, `sms.sent`: only from the phone the windows show.
    private func receivePhoneApps(_ message: PairingMessage, current: Session) {
        // The phone the windows show, on its own session, routed or not (F1/F4).
        let deviceID = peers.connectedDeviceID(of: current)
        guard settings.phoneAppsEnabled, message.sessionId == current.id, let deviceID, deviceID == phoneApps.boundPhone else {
            // TLN-0020: an answer dropped here is said (labs off, another phone shown, another session).
            diagnostics.record(category: "phone_apps", event: "answer_ignored", outcome: settings.phoneAppsEnabled ? "not_bound_phone" : "labs_off",
                               peer: deviceID, data: ["kind": message.kind])
            return
        }
        guard let id = message.messageId,
              let data = openPayload(message, id: id, in: current), data.count <= 60_000 else {
            diagnostics.record(category: "phone_apps", event: "answer_ignored", outcome: "invalid", peer: deviceID, data: ["kind": message.kind])
            return
        }
        diagnostics.record(category: "phone_apps", event: "answer_received", outcome: "wifi", peer: deviceID, data: ["kind": message.kind])
        phoneAppsAnswered.insert(deviceID)
        phoneApps.receive(kind: message.kind, data: data)
    }

    func requestWebcam() {
        guard settings.webcamEnabled, case .connected = state, let current = activeSession,
              let deviceID = peers.connectedDeviceID(of: current) else { return }
        guard sendQuickPayload(kind: "webcam.request", payload: [
            "version": 1, "lens": settings.webcamLens, "quality": settings.webcamQuality,
        ]) else { return }
        webcam = WebcamStatus(deviceID: deviceID, state: .waiting, lens: nil, lenses: [], notice: nil)
        webcamControls.status = webcam
        webcamRequestGeneration += 1
        let generation = webcamRequestGeneration
        // A phone without Webcam never answers: the button comes back after a minute (this request only).
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, generation == self.webcamRequestGeneration, self.webcam?.state == .waiting else { return }
            self.webcam = nil
            self.webcamControls.status = nil
        }
    }

    /// The session or the route went: no button stuck on Stop, no window on a frozen picture.
    private func endWebcam() {
        webcam = nil
        webcamControls.status = nil
        webcamWindow?.close()
    }

    func stopWebcam() {
        sendWebcamControl("stop")
        if webcam?.state == .waiting { webcam = nil; webcamControls.status = nil }
    }

    private func sendWebcamControl(_ action: String, lens: String? = nil) {
        var payload: [String: Any] = ["version": 1, "action": action]
        if let lens { payload["lens"] = lens }
        _ = sendQuickPayload(kind: "webcam.control", payload: payload)
    }

    private func receiveWebcamState(_ message: PairingMessage, current: Session) {
        guard case .connected = state, activeSession?.id == current.id, message.sessionId == current.id,
              let deviceID = peers.connectedDeviceID(of: current),
              let id = message.messageId,
              let data = openPayload(message, id: id, in: current), data.count <= 4096,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let status = WebcamStatus(payload: payload, deviceID: deviceID) else { return }
        // "off" from the phone while nothing was asked or running is just the phone's routine report.
        if status.state == .off, webcam == nil, status.notice == nil { return }
        NSLog("WEBCAM state=%@ lens=%@", status.state.rawValue, status.lens ?? "-")
        webcam = status.state == .off && status.notice == nil ? nil : status
        webcamControls.status = webcam
        if status.state == .off {
            // Stopped on the phone: the window goes, unless it says why (too warm), then it stays to say so.
            if status.notice == nil { webcamWindow?.close() }
            if status.notice != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self, self.webcam?.state == .off else { return }
                    self.webcam = nil
                    self.webcamControls.status = nil
                }
            }
        }
    }

    /// The phone's orientation bits (half a turn, mirror) and this Mac's Mirror preview, on the picture.
    private func applyWebcamTransform() {
        var transform = CGAffineTransform.identity
        if webcamOrientation & 1 != 0 { transform = transform.rotated(by: .pi) }
        if (webcamOrientation & 2 != 0) != webcamControls.mirror { transform = transform.scaledBy(x: -1, y: 1) }
        screenStreamDecoder.displayLayer.setAffineTransform(transform)
    }

    /// The phone's camera (Webcam POC): the same decoder as Screen Share, a landscape window, no
    /// pointer or keyboard forwarding; closing it stops the phone's camera.
    func showWebcamWindow() {
        if webcamWindow == nil {
            webcamWindow = ScreenShareWindowController(
                decoder: screenStreamDecoder,
                onUserClosedWindow: { [weak self] in self?.stopWebcam(); self?.videoChannel.stopVideo() },
                onPointerEvent: { _, _, _, _, _, _ in },
                onGestureEvent: { _ in },
                onKeyboardEvent: { _ in },
                onSwitchKeyboardRequested: {},
                onPasteRequested: {}
            )
        }
        guard let window = webcamWindow?.window else { return }
        if window.titlebarAccessoryViewControllers.isEmpty {
            window.addTitlebarAccessoryViewController(WebcamControls.titlebarAccessory(model: webcamControls))
        }
        let phone = activeSession.flatMap { peers.connectedDeviceID(of: $0) }.map(displayName) ?? "Phone"
        window.title = "\(phone) — Webcam"
        window.setContentSize(NSSize(width: 960, height: 540))
        window.minSize = NSSize(width: 480, height: 270)
        window.contentAspectRatio = NSSize(width: 16, height: 9)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        webcamWindow?.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func showScreenShareWindow() {
        guard LabsBuild.enabled, settings.screenShareEnabled else { return }   // REL-29
        if screenShareWindow == nil {
            screenShareWindow = ScreenShareWindowController(
                decoder: screenStreamDecoder,
                onUserClosedWindow: { [weak self] in
                    self?.sendRemoteScreenShareStop()
                    // KVM Mouse Input v1: the capture surface is gone with this window, so the input
                    // channel it was feeding has no reason to stay open either.
                    self?.videoChannel.stopInput()
                },
                onPointerEvent: { [weak self] action, x, y, button, scrollDx, scrollDy in
                    guard let self else { return }
                    // offerInput() is a no-op once the channel is already offered/connecting/active
                    // (frozen VideoChannelController guard) - safe to call on every event.
                    videoChannel.offerInput(direction: "mac_to_android")
                    _ = videoChannel.sendInputEvent(.pointer(action: action, x: x, y: y, button: button, scrollDx: scrollDx, scrollDy: scrollDy))
                },
                onGestureEvent: { [weak self] action in
                    guard let self else { return }
                    // TELUN KVM TOUCHPAD GESTURES V1: same authenticated/encrypted "input" channel
                    // as every other InputEvent - no new socket, no new trust mechanism.
                    videoChannel.offerInput(direction: "mac_to_android")
                    _ = videoChannel.sendInputEvent(.gesture(action: action))
                },
                onKeyboardEvent: { [weak self] event in
                    guard let self else { return }
                    // TELUN KVM KEYBOARD V1: same authenticated/encrypted "input" channel as every
                    // other InputEvent - no new socket, no new trust mechanism.
                    videoChannel.offerInput(direction: "mac_to_android")
                    _ = videoChannel.sendInputEvent(event)
                },
                onSwitchKeyboardRequested: { [weak self] in
                    self?.sendSwitchKeyboard()
                },
                onPasteRequested: { [weak self] in
                    guard let self else { return }
                    // TELUN KVM COPY/PASTE INTEGRATION: reuses the EXISTING, unmodified Clipboard
                    // Continuity sendClipboard() - no second clipboard transport/monitor/protocol.
                    // Whether or not the sync itself succeeds (e.g. Mac clipboard empty, feature off),
                    // still forward Ctrl+V - Android just pastes whatever it already has, matching
                    // ordinary paste semantics rather than silently doing nothing on a sync failure.
                    self.sendClipboard { [weak self] _ in
                        guard let self else { return }
                        guard let androidKeyCode = KvmKeyMapping.androidKeyCode(forLetterOrDigit: "v") else { return }
                        let modifiers = KvmKeyMapping.modifierBits(shift: false, control: true, option: false, command: false)
                        videoChannel.offerInput(direction: "mac_to_android")
                        _ = videoChannel.sendInputEvent(.key(keyCode: androidKeyCode, action: .down, modifiers: modifiers))
                        _ = videoChannel.sendInputEvent(.key(keyCode: androidKeyCode, action: .up, modifiers: modifiers))
                        NSLog("PLUGIN KVM paste: clipboard synced, Ctrl+V forwarded to Android")
                    }
                }
            )
        }
        screenShareWindow?.show()
        sendRemoteScreenShareStart()
    }

    /// Advanced Screen Continuity - Remote Start (Case A/B). Reuses the same authenticated TLS session as every other Telun
    /// command (ping, find-device, ...) - no separate pairing/handshake needed. A no-op if the phone hasn't opted in
    /// (isFeatureAvailable(.remoteScreenShare) false) or nothing is paired.
    private func sendRemoteScreenShareStart() {
        guard let current = activeSession, case .connected = state, isFeatureAvailable(.remoteScreenShare) else { return }
        guard let plaintext = try? JSONEncoder().encode(RemoteScreenSharePayload(version: 1)),
              let message = featureMessage("screenshare.remoteStart", payload: plaintext, in: current) else { return }
        current.send(message)
        NSLog("REMOTE_START request sent to Android")
    }

    private func sendRemoteScreenShareStop() {
        guard let current = activeSession, case .connected = state, isFeatureAvailable(.remoteScreenShare) else { return }
        guard let plaintext = try? JSONEncoder().encode(RemoteScreenSharePayload(version: 1)),
              let message = featureMessage("screenshare.remoteStop", payload: plaintext, in: current) else { return }
        current.send(message)
        NSLog("REMOTE_STOP request sent to Android")
    }

    /// TELUN KVM KEYBOARD V1 (switch shortcut): Command+K while the Screen Share window is key asks
    /// Android to toggle its active keyboard to/from "Telun KVM Keyboard" - see
    /// PairingCoordinator.registerMacCommandRoutes (kvm.switchKeyboard) / KvmKeyboardSwitcher.kt for what happens on the phone.
    /// No feature-negotiation gate (unlike Remote Screen Share): a peer that doesn't understand this
    /// command kind just ignores it, same fallback every other unrecognized `kind` already gets.
    private func sendSwitchKeyboard() {
        guard LabsBuild.enabled, let current = activeSession, case .connected = state else { return }
        guard let plaintext = try? JSONEncoder().encode(SwitchKeyboardPayload(version: 1)),
              let message = featureMessage("kvm.switchKeyboard", payload: plaintext, in: current) else { return }
        current.send(message)
        NSLog("KVM switchKeyboard request sent to Android")
    }

    func beginFileTransferUI() {
        // Update state only — do not force the transfer window to the front. Progress is
        // reachable from the menu bar (icon reflects an active transfer; the panel's
        // "N transfers" button opens the window on demand) instead of interrupting the user
        // for every transfer, which is especially important for frequent, unattended Photo
        // Sync sends.
        fileTransferActive = true
    }

    // MARK: - QR PAIRING V1 PHASE 2 (docs/QR_PAIRING_V1.md §6-§7, QrPairingResponder.swift)

    /// What the QR window shows. Changes only through the responder.
    @Published private(set) var qrPhase: QrPairingResponder.Phase = .idle
    private lazy var qrResponder = QrPairingResponder(
        localDeviceID: deviceID,
        localName: { [weak self] in self?.deviceName ?? "Mac" },
        identityKey: { [weak self] in self?.identity.publicKey.flatMap { Data(base64Encoded: $0) } },
        sign: { [weak self] in self?.identity.sign($0).flatMap { Data(base64Encoded: $0) } },
        pinnedDevice: { [weak self] id in
            self?.registry.device(matchingUUIDOf: id).map { QrPinnedDevice(deviceID: $0.id, name: $0.name, identityKey: $0.identityKey) }
        },
        isRepairable: { [weak self] in self?.registry.isRepairablePhone($0) == true }
    )
    private var qrTickWork: DispatchWorkItem?
    /// The pin a repair offer is for (chosen locally) and its stored name, for "New Code" and the copy.
    private var qrRepairTarget: String?
    @Published private(set) var qrRepairTargetName: String?
    /// R7-1: a locked attempt in this window ended without pairing; the next prompt asks to compare codes.
    @Published private(set) var qrCompareCode = false
    private var qrWindow: QrPairingWindowController?

    /// Opens the QR window for "Pair New Phone…" (nil) or "Re-pair <device>…".
    func showQrPairingWindow(repair deviceID: String? = nil) {
        guard startQrPairing(repair: deviceID) else {
            failureMessage = identity.recoveryReason == nil
                ? "Couldn't create a pairing code. Try again after unlocking."
                : "Reset this Mac's identity first."
            refreshState()
            return
        }
        if qrWindow == nil { qrWindow = QrPairingWindowController(pairing: self) }
        qrWindow?.show(title: qrRepairTargetName.map { "Re-pair \($0)" } ?? "Pair New Phone")
    }

    /// "New Code": the same mode and target as before (never another target).
    func restartQrPairing() { _ = startQrPairing(repair: qrRepairTarget) }

    /// Done, Close or Cancel in the window: closing it ends whatever runs (windowWillClose).
    func closeQrPairingWindow() {
        if let window = qrWindow?.window, window.isVisible { window.close() } else { closeQrPairing() }
    }

    /// R4a / E5: a phone pin this Mac authenticated over QR. Everything else has no "Re-pair".
    func canRepair(_ deviceID: String) -> Bool { registry.isRepairablePhone(deviceID) }

    /// Display only (the mDNS platform hint): picks the text of a row without Re-pair (§10.3).
    func isMacPin(_ deviceID: String) -> Bool { registry.device(deviceID)?.platform == "macos" }

    /// "Pair New Phone…" (nil) or "Re-pair <device>…" for a locally chosen pin: the only way an offer
    /// and its mode come into existence (R1, R2). Ends any earlier offer first.
    @discardableResult
    func startQrPairing(repair deviceID: String? = nil) -> Bool {
        qrInvalidate(.cancelled)
        let mode: QrPairingMode
        if let deviceID {
            guard registry.isRepairablePhone(deviceID), let device = registry.device(deviceID) else { return false }
            mode = .repair(target: device.id, storedName: device.name, pinnedKey: device.identityKey)
            qrRepairTarget = device.id
            qrRepairTargetName = device.name
        } else {
            mode = .new
            qrRepairTarget = nil
            qrRepairTargetName = nil
        }
        guard identity.recoveryReason == nil, identity.reloadIfUnavailable(), qrResponder.start(mode: mode) != nil else {
            qrPublish()
            return false
        }
        pairSourceLimit.reset()
        diagnostics.record(category: "qr", event: "offer_created", outcome: deviceID == nil ? "new" : "repair")
        qrPublish()
        return true
    }

    func acceptQrPairing() {
        guard let channel = pairChannel, qrResponder.lockedTlsSession == ObjectIdentifier(channel) else { return qrPublish() }
        acceptTlsPairing(channel)
    }

    func declineQrPairing() {
        if let channel = pairChannel, qrResponder.lockedTlsSession == ObjectIdentifier(channel),
           let (_, reply) = qrResponder.declineTls() {
            performTlsPairing(reply, on: channel)
        }
        qrPublish()
    }

    /// Cancel, Done or the window closed: whatever is running ends, then IDLE.
    func closeQrPairing() {
        qrInvalidate(.cancelled)
        qrResponder.reset()
        qrCompareCode = false
        qrPublish()
    }

    private func qrInvalidate(_ reason: QrPairingResponder.Invalidation) {
        let active = qrResponder.mode != nil || qrResponder.lockedTlsSession != nil
        let result = qrResponder.invalidate(reason)
        if active { diagnostics.record(category: "qr", event: "offer_invalid", outcome: String(describing: reason)) }
        performQrInvalidation(result)
    }

    /// A locked pair-v1 connection is closed and a pin written at Accept is rolled back (PV1-1).
    private func performQrInvalidation(_ ended: QrPairingResponder.TlsEnded?) {
        if let ended { endTlsPairing(ended.token, reply: ended.reply, rollback: ended.rollback) }
        qrPublish()
    }

    private func qrPublish() {
        // PV1-3: no offer, no pair-v1 connection waiting to bind to one.
        if qrResponder.mode == nil { for idle in idlePairChannels.removeAll() { idle.close() } }
        if qrPhase != qrResponder.phase {
            switch (qrPhase, qrResponder.phase) {
            case (.connecting, .ended), (.confirm, .ended), (.finishing, .ended): qrCompareCode = true
            case (_, .paired): qrCompareCode = false
            default: break
            }
            qrPhase = qrResponder.phase
            qrNotify(qrPhase)
        }
        qrTickWork?.cancel()
        qrTickWork = nil
        guard let deadline = qrResponder.deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let ended = self.qrResponder.tick() { self.endTlsPairing(ended.token, reply: ended.reply, rollback: ended.rollback) }
            self.qrPublish()
        }
        qrTickWork = work
        // Wall-clock deadline: keeps counting while the Mac sleeps (N9); tick() re-checks the clock.
        let delay = max(0, deadline - QrPairingResponder.continuousNow()) + 0.05
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: work)
    }

    static let qrNotificationID = "telun.qr.pairing"

    /// A banner when the user must act (Accept/Decline) or pairing finished while the QR window is not in
    /// front; the window itself comes forward for the prompt. No code, nothing from the QR (N10).
    private func qrNotify(_ phase: QrPairingResponder.Phase) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.qrNotificationID])
        if case .confirm = phase { qrWindow?.window?.orderFrontRegardless() }
        guard let text = QrPairingCopy.notification(phase, target: qrRepairTargetName),
              !(NSApp.isActive && qrWindow?.window?.isKeyWindow == true) else { return }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.userInfo = ["qrPairing": true]
        center.add(UNNotificationRequest(identifier: Self.qrNotificationID, content: content, trigger: nil))
    }

    /// Sleep, screen sleep and screen lock invalidate a shown offer and fail a locked one (§6.1, N9).
    // MARK: Clipboard that follows the user (like Universal Clipboard)

    /// Looks at the pasteboard twice a second; a copy on this Mac goes to every phone that takes it. Sending is
    /// also the user acting on this Mac, so this Mac takes attention (OD-28) - the one you copy on is the one you use.
    private func startClipboardAutoSend() {
        clipboardWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.clipboardAutoSendTick() }
        }
    }

    private func clipboardAutoSendTick() {
        let pasteboard = NSPasteboard.general
        guard clipboardAutoSendGate.shouldSend(
            changeCount: pasteboard.changeCount,
            now: ProcessInfo.processInfo.systemUptime,
            enabled: settings.autoSendClipboard,
            refuseConcealed: settings.refuseSensitiveClipboard,
            ignored: {
                let types = pasteboard.types ?? []
                return ClipboardAutoSendGate.isRemote(types) || ClipboardAutoSendGate.isTransient(types)
            },
            concealed: { ClipboardSensitivity.isConcealed(pasteboard.types ?? []) },
            text: { pasteboard.string(forType: .string) }
        ) else { return }
        let phones = Set(peers.connectedInOrder.map(\.deviceID)).union(bleLinkedDeviceIDs).sorted()
        for deviceID in phones where applicability(of: .clipboard, with: deviceID, localIsSource: true) == .offered || offeredOverLink(.clipboard, deviceID) {
            autoSendClipboard(to: deviceID, changeCount: pasteboard.changeCount)
        }
    }

    /// One automatic send per phone at a time; a newer copy waits and replaces an older waiting one (ClipboardAutoSendQueue).
    private func autoSendClipboard(to deviceID: String, changeCount: Int) {
        guard clipboardAutoSendQueue.offer(deviceID, changeCount: changeCount) else { return }
        sendClipboard(to: deviceID) { [weak self] _ in
            MainActor.assumeIsolated { self?.clipboardAutoSendFinished(deviceID) }
        }
    }

    private func clipboardAutoSendFinished(_ deviceID: String) {
        guard let waiting = clipboardAutoSendQueue.finished(deviceID) else { return }
        // The waiting copy goes out only if it is still what the pasteboard holds (a later change is judged by the watcher itself).
        guard NSPasteboard.general.changeCount == waiting else {
            _ = clipboardAutoSendQueue.finished(deviceID)
            return
        }
        sendClipboard(to: deviceID) { [weak self] _ in
            MainActor.assumeIsolated { self?.clipboardAutoSendFinished(deviceID) }
        }
    }

    // MARK: Phase 2 attention: this Mac as a sensor (AttentionReporter.swift)

    /// Messages that are the user acting on this Mac and already reach the phone (OD-28).
    private static let implicitClaimKinds: Set<String> = ["clipboard.update", "clipboard.rich", "find.start", "ping.request"]

    /// The state at start (OD-17): locked when the screen is locked, away only when another user's session is on the
    /// console; never away because something is not known yet.
    private static func currentAttentionFlags() -> AttentionSystemFlags {
        var flags = AttentionSystemFlags()
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            flags.screenLocked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
            if let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool, !onConsole { flags.sessionInactive = true }
        }
        return flags
    }

    /// What [deviceID] last said about phone alerts (nil: it has not, so it does not speak Phase 2) and where this Mac's request stands.
    func phoneAlerts(for deviceID: String) -> PhoneAlertsInfo? {
        guard let state = attentionReporter.phoneState[deviceID] else { return nil }
        return PhoneAlertsInfo(here: state.here, reason: state.r, auto: state.auto, request: attentionReporter.requestStatus(for: deviceID))
    }

    /// UI: asks the phone to turn automatic switching of the alert Mac on or off. The phone decides (OD-29).
    func requestPhoneAutoSwitching(_ on: Bool, of deviceID: String) {
        attentionReporter.requestAutoSwitching(on, of: deviceID)
    }

    /// UI: asks the phone to send its alerts to this Mac now.
    func requestAlertsHere(of deviceID: String) {
        attentionReporter.requestAlertsHere(of: deviceID)
    }

    private func makeAttentionReporter() -> AttentionReporter {
        let reporter = AttentionReporter(flags: Self.currentAttentionFlags())
        reporter.connectedPhones = { [weak self] in
            guard let self else { return [] }
            return Array(Set(peers.connectedInOrder.map(\.deviceID)).union(bleLinkedDeviceIDs)).sorted()
        }
        reporter.send = { [weak self] deviceID, payload in
            self?.send(to: deviceID, kind: "attention.report", payload: payload, deliveryClass: .smallControl) ?? false
        }
        reporter.changed = { [weak self] in self?.objectWillChange.send() }
        reporter.sendSetting = { [weak self] deviceID, payload in
            self?.send(to: deviceID, kind: "attention.setting", payload: payload, deliveryClass: .smallControl) ?? false
        }
        reporter.idleSeconds = {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        }
        reporter.diagnostics = { [weak self] event, outcome in
            self?.diagnostics.record(category: "attention", event: event, outcome: outcome)
        }
        return reporter
    }

    /// The system signals that make the state (OD-3), and the one-second tick that looks for input.
    private func startAttentionReporting() {
        let workspace = NSWorkspace.shared.notificationCenter
        let signals: [(Notification.Name, (inout AttentionSystemFlags) -> Void)] = [
            (NSWorkspace.willSleepNotification, { $0.systemAsleep = true }),
            (NSWorkspace.didWakeNotification, { $0.systemAsleep = false }),
            (NSWorkspace.screensDidSleepNotification, { $0.screensAsleep = true }),
            (NSWorkspace.screensDidWakeNotification, { $0.screensAsleep = false }),
            (NSWorkspace.sessionDidResignActiveNotification, { $0.sessionInactive = true }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { $0.sessionInactive = false }),
        ]
        for (name, change) in signals {
            attentionObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attentionReporter.update(change) }
            })
        }
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            attentionObservers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.attentionReporter.update { $0.screenLocked = locked } } })
        }
        attentionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.attentionReporter.tick() }
        }
    }

    private func startQrObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, reason) in [(NSWorkspace.willSleepNotification, QrPairingResponder.Invalidation.sleep),
                               (NSWorkspace.screensDidSleepNotification, .sleep)] {
            lifecycleObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.qrInvalidate(reason) }
            })
        }
        lifecycleObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.qrInvalidate(.screenLocked) } })
        // Fast user switching: another user's session takes the console, which counts as a lock.
        lifecycleObservers.append(workspace.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.diagnostics.record(category: "power", event: "session", outcome: "resigned")
                self?.qrInvalidate(.screenLocked)
            }
        })
    }

    static let maxIncomingUnidentified = 16
    static let maxIncomingPerAddress = 4

    // MARK: - BLE TRANSPORT (Phase B1, BleCentral.swift; off by default)

    // Created only when `settings.transport.ble.enabled` is set: otherwise no CBCentralManager exists
    // (no Bluetooth prompt, no scanning). A separate authenticated channel to trusted phones - never a
    // session, never routed to by any feature. Read-only access to identity and trust, on the main thread.
    private var bleCentral: BleCentral?
    /// P5: phones whose media state was applied over their TCP session (MD-10 source + media offered).
    var mediaFlowedOverTCP: Set<String> = []
    /// P5: the phone whose player is kept over its BLE link while its TCP session is gone (at most one).
    var mediaHeldOverBle: String?
    /// P5: devices with an authenticated BLE link (for the device list; one entry per device).
    @Published private(set) var bleLinkedDeviceIDs: Set<String> = []
    /// P5: the held phone whose link dropped with no session either: its player stays (unreachable)
    /// for `MediaContinuityHold.unreachableGrace`, so a link that comes back resumes it.
    @Published private(set) var mediaUnreachable: String?
    private var mediaUnreachableRelease: DispatchWorkItem?

    /// P5: devices the panel keeps listed without a TCP session (linked, or held while unreachable).
    var devicesKeptWithoutSession: Set<String> {
        mediaUnreachable.map { bleLinkedDeviceIDs.union([$0]) } ?? bleLinkedDeviceIDs
    }

    /// P5: the shown phone's player is gone (reset) - nothing stays held, its TCP flow is forgotten.
    private func mediaPlayerReset(_ deviceID: String?) {
        if let deviceID { mediaFlowedOverTCP.remove(deviceID) }
        if mediaHeldOverBle == deviceID || deviceID == nil { mediaHeldOverBle = nil }
        if mediaUnreachable == deviceID || deviceID == nil { mediaReachableAgain() }
    }

    /// The held player's phone is reachable again (or the player is gone): no pending release.
    private func mediaReachableAgain() {
        mediaUnreachableRelease?.cancel()
        mediaUnreachableRelease = nil
        mediaUnreachable = nil
    }

    /// P5: the held phone's link dropped and nothing else reaches it. Its player stays, marked
    /// unreachable; released only if neither its session nor a link is back within the grace.
    private func mediaBecameUnreachable(_ deviceID: String) {
        mediaUnreachableRelease?.cancel()
        mediaUnreachable = deviceID
        diagnostics.record(category: "media", event: "player_unreachable", outcome: "ble_link_lost", peer: deviceID)
        let release = DispatchWorkItem { [weak self] in
            guard let self, self.mediaUnreachable == deviceID else { return }
            self.mediaUnreachableRelease = nil
            guard self.peers.connectedSession(for: deviceID) == nil, !self.bleLinkReady(deviceID) else {
                self.mediaUnreachable = nil
                return
            }
            self.mediaRemote.reset(deviceID: deviceID)
            self.mediaPlayerReset(deviceID)
            self.sessionNoLongerSuspect(deviceID)
            self.diagnostics.record(category: "media", event: "player_released", outcome: "unreachable_timeout", peer: deviceID)
        }
        mediaUnreachableRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + MediaContinuityHold.unreachableGrace, execute: release)
    }

    /// Media-key diagnostics from GlobalMediaCommandCenter (route only, never key content).
    func recordMediaDiagnostic(event: String, outcome: String) {
        diagnostics.record(category: "media", event: event, outcome: outcome, peer: mediaRemote.deviceID)
    }

    /// P5: the path media commands to this phone take now (see MediaContinuityHold.path).
    func mediaPath(for deviceID: String) -> MediaPath {
        MediaContinuityHold.path(tcpConnected: peers.connectedSession(for: deviceID) != nil,
                                 tcpSuspect: transportState(for: deviceID).sessionSuspect,
                                 bleAccepted: mediaRemote.deviceID == deviceID && acceptsMediaOverBle(deviceID))
    }

    private func acceptsMediaOverBle(_ deviceID: String) -> Bool {
        MediaContinuityHold.acceptsOverBle(sender: deviceID, held: mediaHeldOverBle, shownFrom: mediaRemote.deviceID,
                                           mediaFlowedOverTCP: mediaFlowedOverTCP.contains(deviceID),
                                           bleLinkReady: bleLinkReady(deviceID), locallyAllowed: settings.isEnabled(.media, for: deviceID))
    }

    /// P5: the shown phone reached this Mac over its link. Without a session here it is held at once;
    /// with one, that session is marked as not reaching the phone (media then goes over the link).
    private func mediaArrivedOverBle(from deviceID: String) {
        if peers.connectedSession(for: deviceID) == nil {
            if mediaHeldOverBle != deviceID {
                mediaHeldOverBle = deviceID
                diagnostics.record(category: "media", event: "player_held", outcome: "ble_message", peer: deviceID)
            }
        } else if peerReachedOverLink(deviceID) {
            mediaHeldOverBle = deviceID
            diagnostics.record(category: "media", event: "tcp_suspected", outcome: "phone_uses_ble", peer: deviceID)
        }
    }

    /// P5: a media command to the shown phone has a route right now (its session that reaches it, or
    /// its accepted BLE link). The media-key tap consumes a key only then.
    func mediaRemoteRoutable() -> Bool {
        guard let id = mediaRemote.deviceID, mediaRemote.state.hasSession else { return false }
        if peers.connectedSession(for: id) != nil && !transportState(for: id).sessionSuspect { return true }
        return acceptsMediaOverBle(id)
    }

    /// P5: what the panel shows for this device - PeerReachability plus the media path and hold.
    func connectionStatus(for deviceID: String) -> DeviceConnectionStatus {
        DeviceConnectionStatus.make(peerReachability(for: deviceID, ble: bleCentral?.statusSnapshot()),
                                    path: mediaPath(for: deviceID), tcpSuspect: transportState(for: deviceID).sessionSuspect,
                                    playerShown: mediaRemote.deviceID == deviceID && mediaRemote.state.hasSession,
                                    heldUnreachable: mediaUnreachable == deviceID)
    }

    /// P5: a media state from this phone was applied over its current BLE link (not only "held").
    func mediaFreshOverBle(_ deviceID: String) -> Bool {
        guard let link = bleCentral?.statusSnapshot().links[deviceID] else { return false }
        return bleMediaEvidence[deviceID] == link.session
    }
    /// BLE CONTROL PLANE: what each phone took in its last session; clipboard ids applied over BLE.
    private var linkCapabilities = LinkCapabilities()
    private var linkClipboardIDs = RecentLinkMessageIDs()

    /// BLE CONTROL PLANE: `feature` may use this phone's BLE link alone (BleControlPlane.swift).
    private func offeredOverLink(_ feature: TelunFeature, _ deviceID: String) -> Bool {
        linkOffered(sessionUp: peers.connectedSession(for: deviceID) != nil, linkReady: bleLinkReady(deviceID),
                    peerTookFeature: linkCapabilities.has(deviceID, feature.rawValue),
                    locallyAllowed: settings.isEnabled(feature, for: deviceID))
    }
    /// P5: the BLE link session on which a phone's media state was last APPLIED (freshness evidence).
    private var bleMediaEvidence: [String: String] = [:]

    /// BLE CONTROL PLANE (D1): whether this phone's last-session capabilities are known (persisted).
    func linkCapabilitiesKnown(_ deviceID: String) -> Bool { linkCapabilities.of(deviceID) != nil }

    private func bleLinkReady(_ deviceID: String) -> Bool { bleCentral?.statusSnapshot().links[deviceID] != nil }

    // MARK: Transport state (P4/P5) - owned here, not by a feature

    /// Phones whose TCP session still exists here but which already reach this Mac over their BLE
    /// link (their side of the session is gone): kinds the link carries skip that session. Set by
    /// `peerReachedOverLink`, cleared by anything that shows the session (or the link) is the truth.
    @Published private(set) var sessionSuspect: Set<String> = []

    /// The transport layer's view of one peer's routes: the only input `send(to:)` routes on.
    func transportState(for deviceID: String) -> PeerTransportState {
        PeerTransportState(sessionSuspect: sessionSuspect.contains(deviceID), linkReady: bleLinkReady(deviceID))
    }

    /// The peer just reached this Mac over its BLE link. A session to it that still exists here is then
    /// suspected not to reach it. True when it was newly suspected.
    @discardableResult
    private func peerReachedOverLink(_ deviceID: String) -> Bool {
        guard peers.connectedSession(for: deviceID) != nil else { return false }
        return sessionSuspect.insert(deviceID).inserted
    }

    /// Something arrived over this peer's TCP session, a new session started, the link that showed it
    /// dead is gone, or the peer is forgotten: its session is no longer suspect.
    func sessionNoLongerSuspect(_ deviceID: String) { sessionSuspect.remove(deviceID) }

    var bleTransportRunning: Bool { settings.bleTransportEnabled }

    /// Setup guide or Settings: Bluetooth turned on or off. Starts or ends the BLE link at once; Wi-Fi is not affected.
    func setBleTransportEnabled(_ enabled: Bool) {
        settings.setBleTransportEnabled(enabled)
        if enabled {
            startBleTransportIfEnabled()
        } else {
            bleCentral?.stop()
            bleCentral = nil
        }
    }

    private func startBleTransportIfEnabled() {
        guard settings.bleTransportEnabled, bleCentral == nil else { return }
        // The BLE queue calls in here; the main thread never waits for the BLE queue (no deadlock).
        func onMain<T>(_ body: @escaping @MainActor () -> T) -> T { DispatchQueue.main.sync { MainActor.assumeIsolated(body) } }
        let central = BleCentral(context: BleCentralContext(
            identity: BleIdentity(
                deviceID: deviceID,
                identityKey: { [weak self] in onMain { self?.identity.publicKey } },
                sign: { [weak self] data in onMain { self?.identity.sign(data) } }
            ),
            trustedKey: { [weak self] id in
                onMain {
                    guard let self, self.registry.trustedDeviceIDs.contains(id), self.registry.device(id)?.platform == "android" else { return nil }
                    return self.registry.identityKey(for: id)
                }
            },
            trustedAndroidIDs: { [weak self] in
                onMain { Set(self?.registry.trustedDeviceIDs.filter { self?.registry.device($0)?.platform == "android" } ?? []) }
            },
            record: { [weak self] event, outcome, peer, session, durationMs, data in
                DispatchQueue.main.async {
                    self?.diagnostics.record(category: "ble", event: event, outcome: outcome, peer: peer,
                                             durationMs: durationMs, session: session, data: data)
                }
            },
            acceptedMessageKinds: BleWire.macAcceptedMessageKinds, // the phone-to-Mac BLE table (PeerDelivery)
            onMessage: { [weak self] deviceID, kind, plaintext, session in
                DispatchQueue.main.async { self?.receiveBleMessage(deviceID: deviceID, kind: kind, plaintext: plaintext, linkSession: session) }
            },
            onLinkChanged: { [weak self] deviceID, up in
                DispatchQueue.main.async { self?.bleLinkChanged(deviceID, up: up) }
            }
        ))
        bleCentral = central
        central.setMuted(mutedLinkDeviceIDs()) // PROD-57
        central.start()
    }

    /// The explicit BLE test path (Diagnostics): pings every BLE link and reports the round trips.
    func testBleLinks() {
        guard let bleCentral else { return }
        bleCentral.testLinks { [weak self] results in MainRunLoop.perform { // TLN-0027: an alert follows
            guard let self else { return }
            let lines = results.map { result in
                let name = self.registry.device(result.deviceID)?.name ?? String(result.deviceID.prefix(8))
                return result.rttMs.map { "\(name): \($0) ms" } ?? "\(name): no answer"
            }
            let alert = NSAlert()
            alert.messageText = "BLE Link Test"
            alert.informativeText = lines.isEmpty ? "No authenticated BLE link." : lines.joined(separator: "\n")
            _ = NotchModal.runAlert(alert)
        } }
    }

    /// P5: Media Continuity messages from a phone over its authenticated BLE link. Same checks and
    /// handlers as over TCP; accepted only while that phone's player is held over BLE (MediaContinuityHold).
    /// The transport gate comes first: only a kind of the phone-to-Mac BLE table is ever dispatched
    /// (BleWire already drops the rest; this keeps the dispatcher itself table-driven).
    private func receiveBleMessage(deviceID: String, kind: String, plaintext: Data, linkSession: String) {
        guard registry.trustedDeviceIDs.contains(deviceID) else { return } // forgotten while this message was queued
        guard PeerDelivery.acceptsOverLink(kind: kind) else {
            diagnostics.record(category: "transport", event: "ble_message_ignored", outcome: "kind_not_allowed", peer: deviceID)
            return
        }
        // PROD-57: a Disconnected phone's link is muted: only the control kinds pass.
        guard ConnectionModeSync.linkAllows(kind: kind, mode: connectionModes.mode(of: deviceID)) else {
            diagnostics.record(category: "transport", event: "ble_message_ignored", outcome: "disconnected", peer: deviceID)
            return
        }
        if kind == "link.mode" {
            if parseTurnedOff(plaintext) { phoneTurnedOff(deviceID); return } // TLN-0037, review D5/L-2
            guard let state = parseConnectionMode(plaintext) else { return }
            receiveConnectionMode(state, from: deviceID)
            return
        }
        if kind == "features.link" {
            receiveLinkFeatureState(deviceID: deviceID, plaintext: plaintext, linkSession: linkSession)
            return
        }
        if kind == "net.hotspot" { // sent whatever the session does: never evidence that the session is dead
            receiveHotspotAnnouncement(deviceID: deviceID, plaintext: plaintext)
            return
        }
        if kind.hasPrefix("notifications.") {
            receiveBleNotification(deviceID: deviceID, kind: kind, plaintext: plaintext)
            return
        }
        if kind.hasPrefix("phone.") || kind == "sms.sent" {
            // Phone & Messages over the link: only the phone whose data the windows show.
            guard settings.phoneAppsEnabled, deviceID == phoneApps.boundPhone else {
                diagnostics.record(category: "phone_apps", event: "ble_message_ignored", outcome: "not_bound", peer: deviceID)
                return
            }
            peerReachedOverLink(deviceID)
            phoneApps.receive(kind: kind, data: plaintext)
            return
        }
        if !kind.hasPrefix("media.") {
            receiveBleControlMessage(deviceID: deviceID, kind: kind, plaintext: plaintext)
            return
        }
        guard acceptsMediaOverBle(deviceID) else {
            diagnostics.record(category: "media", event: "ble_message_ignored", outcome: "not_held", peer: deviceID)
            return
        }
        switch kind {
        case "media.remote.state":
            guard let payload = MediaRemoteStatePayload.parse(plaintext) else {
                diagnostics.record(category: "media", event: "ble_message_ignored", outcome: "invalid", peer: deviceID)
                return
            }
            // Received is not applied: only an applied state is evidence of fresh media state.
            // Only an APPLIED state (newer than everything shown, over TCP too) is evidence that the
            // phone uses its link - a late or stale one never marks a healthy session as dead.
            if mediaRemote.receive(payload, from: deviceID) {
                bleMediaEvidence[deviceID] = linkSession
                mediaArrivedOverBle(from: deviceID)
                if mediaUnreachable == deviceID {
                    // The phone still targets this Mac: it resent its state over the new link.
                    mediaReachableAgain()
                    diagnostics.record(category: "media", event: "player_reachable", outcome: "ble_state", peer: deviceID)
                }
            }
        case "media.remote.action.ack":
            guard deviceID == mediaRemote.deviceID, let payload = MediaRemoteActionAckPayload.parse(plaintext) else { return }
            mediaRemote.receiveAck(payload)
        default:
            return
        }
    }

    /// BLE CONTROL PLANE: `notifications.post` / `.remove` from a phone over its authenticated BLE link -
    /// the same validation and handlers as over TCP. Accepted only while this Mac shows that phone's
    /// notifications (`notificationMirror` offered: its capability and this Mac's grant for it); a call
    /// post never comes this way. The phone uses the link only without a session, so a session to it that
    /// still exists here becomes suspect. Sync, dismiss and actions stay on the TCP session.
    private func receiveBleNotification(deviceID: String, kind: String, plaintext: Data) {
        let offered = peers.connectedSession(for: deviceID) != nil
            ? applicability(of: .notificationMirror, with: deviceID, localIsSource: false) == .offered
            : linkCapabilities.has(deviceID, TelunFeature.notifications.rawValue) && settings.isEnabled(.notifications, for: deviceID)
        guard offered else {
            diagnostics.record(category: "notification", event: "ble_message_ignored", outcome: "not_offered", peer: deviceID)
            return
        }
        switch kind {
        case "notifications.post":
            guard let payload = RemoteNotificationPayload.parse(plaintext) else {
                diagnostics.record(category: "notification", event: "ble_message_ignored", outcome: "invalid", peer: deviceID)
                return
            }
            peerReachedOverLink(deviceID)
            receiveRemoteNotificationPost(payload, deviceID: deviceID) // a call drives its card, as over TCP
        case "notifications.remove":
            guard let reference = NotificationReferencePayload.parse(plaintext) else {
                diagnostics.record(category: "notification", event: "ble_message_ignored", outcome: "invalid", peer: deviceID)
                return
            }
            peerReachedOverLink(deviceID)
            receiveRemoteNotificationRemoval(reference.notificationId, deviceID: deviceID)
        default:
            return
        }
    }

    /// BLE CONTROL PLANE: clipboard, battery and find from a phone over its authenticated BLE link (the
    /// link's AEAD sequence refuses replay and reordering). Same checks and handlers as over TCP.
    private func receiveBleControlMessage(deviceID: String, kind: String, plaintext: Data) {
        peerReachedOverLink(deviceID) // the phone uses its link only without a session: that session is suspect
        switch kind {
        case "calls.started", "calls.confirmation_required", "calls.rejected":
            let json = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any]
            receiveCallAnswer(kind: kind, requestID: json?["requestId"] as? String, from: deviceID)
        case "clipboard.update", "clipboard.rich":
            guard let (messageID, body) = parseBleClipboard(plaintext) else { return }
            let senderAccepted = device(deviceID).map { ClipboardReceiveAction.acceptsSender($0.profile, receiver: localProfile) } ?? false
            guard senderAccepted, settings.isEnabled(.clipboard, for: deviceID) else {
                send(to: deviceID, kind: "clipboard.rejected", payload: Data(), messageID: messageID, deliveryClass: .smallControl)
                return
            }
            guard linkClipboardIDs.accept(deviceID, messageID) else {
                send(to: deviceID, kind: "clipboard.ack", payload: Data(), messageID: messageID, deliveryClass: .smallControl)
                return
            }
            guard let incoming = IncomingClipboard(kind: kind, body: body) else { return }
            applyIncomingClipboard(incoming, from: deviceID, route: "ble")
            send(to: deviceID, kind: "clipboard.ack", payload: Data(), messageID: messageID, deliveryClass: .smallControl)
        case "clipboard.ack", "clipboard.rejected":
            guard let messageID = parseBleClipboard(plaintext)?.messageID else { return }
            let key = ClipboardSends.Key(deviceID: deviceID, messageID: messageID)
            if kind == "clipboard.ack" {
                finishClipboardSend(key, success: true, status: "Delivered to \(displayName(deviceID))") {
                    $0.acknowledge(messageID: messageID, from: deviceID)
                }
            } else {
                finishClipboardSend(key, success: false, status: "Clipboard is turned off on \(displayName(deviceID))") {
                    $0.reject(messageID: messageID, from: deviceID)
                }
            }
        case "battery.update":
            guard settings.isEnabled(.battery, for: deviceID),
                  let payload = try? JSONDecoder().decode(BatteryPayload.self, from: plaintext),
                  (0...100).contains(payload.level) else { return }
            telemetry.update(deviceID) { $0.battery = RemoteBatteryStatus(level: payload.level, isCharging: payload.isCharging) }
        case "telemetry.update":
            guard let payload = try? JSONDecoder().decode(TelemetryPayload.self, from: plaintext),
                  applyTelemetryUpdate(payload, from: deviceID, enabled: { [settings, linkCapabilities] in
                      settings.isEnabled($0, for: deviceID) && linkCapabilities.has(deviceID, $0.rawValue)
                  }) else {
                diagnostics.record(category: "telemetry", event: "ble_message_ignored", outcome: "invalid", peer: deviceID)
                return
            }
        case "telemetry.subscribe":
            telemetrySubscribed(by: deviceID)
        case "telemetry.unsubscribe":
            telemetryUnsubscribed(by: deviceID)
        case "find.start", "find.stop":
            guard let payload = try? JSONDecoder().decode(FindDevicePayload.self, from: plaintext), payload.alertId == "active" else { return }
            handleFindCommand(from: deviceID, start: kind == "find.start")
        case "find.started", "find.stopped":
            guard let payload = try? JSONDecoder().decode(FindDevicePayload.self, from: plaintext), payload.alertId == "active" else { return }
            find.remoteReported(deviceID, ringing: kind == "find.started")
        case "attention.state":
            guard let state = AttentionStatePayload.parse(plaintext) else {
                diagnostics.record(category: "attention", event: "ble_message_ignored", outcome: "invalid", peer: deviceID)
                return
            }
            attentionReporter.receive(state, from: deviceID)
        default:
            diagnostics.record(category: "transport", event: "ble_message_ignored", outcome: "no_handler", peer: deviceID)
        }
    }

    /// No session and no BLE link to this phone any more: its clipboard sends, Find state and call card end.
    private func deviceUnreachable(_ deviceID: String) {
        // MD-4c: only this peer's telemetry, subscription and dead-band state go away.
        telemetry.remove(deviceID)
        telemetryUnsubscribed(by: deviceID)
        telemetrySubscription.sessionEnded(deviceID)
        clipboardDeviceEnded(deviceID) // MD-5
        if find.deviceEnded(deviceID) { stopMacSound() }
        // MD-9: this phone's notification call card cannot be answered without a route to it.
        if let call = remoteCall, call.source == .notification, call.deviceID == deviceID { clearRemoteCall() }
    }

    /// P5: a phone's BLE link changed. Losing it releases a player that only the link kept.
    private func bleLinkChanged(_ deviceID: String, up: Bool) {
        if up {
            bleLinkedDeviceIDs.insert(deviceID)
            hotspotLinkLostAt[deviceID] = nil
            turnedOffDeviceIDs.remove(deviceID) // review D4: a link means Telun runs there
            // Review D3: a change made while the phone was away reaches it over the link too (on a session it goes at auth).
            if peers.connectedSession(for: deviceID) == nil { sendConnectionMode(connectionModes.state(of: deviceID), to: deviceID) }
            // BLE CONTROL PLANE: a phone reachable only over its link gets this Mac's battery.
            if peers.connectedSession(for: deviceID) == nil {
                sendLinkFeatureState(to: deviceID) // PROD-36: what this Mac takes, before anything else
                attentionReporter.peerReachable(deviceID) // Phase 2: the snapshot over the link
                // D3: Clear All over the link, re-seeded after settling like a new session.
                clearAllDetector.reset()
                clearAllSettlingStartedAt = Date()
                scheduleLinkClearAllCheck()
                publishLocalBattery(force: true, to: deviceID)
                telemetrySubscription.sessionEnded(deviceID) // resubscribe over the link if the panel shows it
                applyTelemetrySubscription(telemetrySubscription.sessionStarted(deviceID))
            }
            // A held, unreachable player is NOT resumed by the link alone: only once the phone applies
            // a state over it (it may have released this Mac meanwhile) - else its grace still ends it.
            return
        }
        if !bleLinkReady(deviceID) {
            bleLinkedDeviceIDs.remove(deviceID)
            if hotspotAddresses[deviceID] != nil { hotspotLinkLostAt[deviceID] = Date() } // review S-3
            // Transition 8: without a session the link was the only route for this phone's notifications.
            if peers.connectedSession(for: deviceID) == nil { applyNotificationEvent(.routeLost(deviceID: deviceID)) }
        }
        let tcpConnected = peers.connectedSession(for: deviceID) != nil
        let linkStillReady = bleLinkReady(deviceID) // a replacement link may already be ready
        if !linkStillReady { bleMediaEvidence[deviceID] = nil }
        if MediaContinuityHold.releaseOnLinkLost(phone: deviceID, held: mediaHeldOverBle, tcpConnected: tcpConnected, linkStillReady: linkStillReady) {
            // A dropped link is a transport loss, not the end of the phone's media session.
            mediaBecameUnreachable(deviceID)
        } else if !tcpConnected && !linkStillReady {
            mediaFlowedOverTCP.remove(deviceID) // neither path left: it must flow over TCP again first
        }
        // The link that showed the session dead is gone: the session is all that is left to try.
        if !linkStillReady { sessionNoLongerSuspect(deviceID) }
        if !tcpConnected && !linkStillReady { deviceUnreachable(deviceID) } // BLE CONTROL PLANE
    }

    // MARK: - PERSISTENT DIAGNOSTICS V1 (observation only)

    /// The first resync of a feature on a session: the peer's state actually arrived here.
    private func recordResyncVerified(_ feature: String, sender: String, in current: Session) {
        guard !current.resyncVerified.contains(feature) else { return }
        current.resyncVerified.insert(feature)
        diagnostics.record(category: "feature", event: "resync_verified", outcome: feature, peer: sender,
                           session: sessionPseudonym(current.id))
    }

    /// The first media state on a session (sent by the phone after it connects; not a reply to a request).
    func recordFirstMediaState(sender: String, in current: Session) {
        guard !current.resyncVerified.contains("media") else { return }
        current.resyncVerified.insert("media")
        diagnostics.record(category: "feature", event: "first_state_received", outcome: "media", peer: sender,
                           session: sessionPseudonym(current.id))
    }

    /// Network path, sleep/wake and termination, for the persistent log. The one thing here that drives connections: a new
    /// network (its gateways changed) retries at once each paired phone without a session that announced a hotspot (HOTSPOT).
    private func startDiagnosticObservers() {
        // Reviews 2026-12-28: a code or password a crashed Telun left on the clipboard goes now.
        if sensitiveClipboardExpiry.clearLeftover() {
            clipboardAutoSendGate.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
            diagnostics.record(category: "clipboard", event: "sensitive_cleared", outcome: "leftover")
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let types = [(NWInterface.InterfaceType.wifi, "wifi"), (.wiredEthernet, "ethernet"), (.cellular, "cellular"), (.other, "other")]
                .filter { path.usesInterfaceType($0.0) }.map(\.1).joined(separator: "+")
            let status = String(describing: path.status)
            let signature = "\(status)|\(types)|v4=\(path.supportsIPv4)|v6=\(path.supportsIPv6)"
            let ipv4 = path.supportsIPv4, ipv6 = path.supportsIPv6, expensive = path.isExpensive
            let gateways = path.status == .satisfied ? path.gateways.compactMap { gateway -> String? in
                if case let .hostPort(host, _) = gateway { return "\(host)" } else { return nil }
            } : []
            DispatchQueue.main.async {
                guard let self else { return }
                if gateways != self.pathGateways {
                    self.pathGateways = gateways
                    if !gateways.isEmpty {
                        // Only a phone whose hotspot this Mac is now in (review F3: no backoff reset for one elsewhere).
                        for id in self.registry.trustedDeviceIDs where self.inHotspotSubnet(id) { self.retryNow(id) }
                        self.connectivityChanged(reason: "network_changed")
                    }
                }
                guard signature != self.lastPathSignature else { return }
                self.lastPathSignature = signature
                self.diagnostics.record(category: "net", event: "path_changed", outcome: status, data: [
                    "interfaces": types.isEmpty ? "none" : types, "ipv4": ipv4, "ipv6": ipv6, "expensive": expensive,
                ])
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.telun.diagnostics.path", qos: .utility))
        pathMonitor = monitor
        let workspace = NSWorkspace.shared.notificationCenter
        let power: [(Notification.Name, String, String)] = [
            (NSWorkspace.willSleepNotification, "system", "will_sleep"),
            (NSWorkspace.didWakeNotification, "system", "did_wake"),
            (NSWorkspace.screensDidSleepNotification, "screen", "off"),
            (NSWorkspace.screensDidWakeNotification, "screen", "on"),
        ]
        lifecycleObservers = power.map { name, event, outcome in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.diagnostics.record(category: "power", event: event, outcome: outcome)
                    if name == NSWorkspace.willSleepNotification {
                        // Reviews 2026-12-28: a code or password is not left readable on the clipboard across the sleep.
                        self?.sensitiveClipboardExpiry.clearPending()
                        self?.announceSleep()
                    }
                    if name == NSWorkspace.didWakeNotification {
                        self?.systemSleeping = false
                        // PROD-63: the retries skipped while asleep were no failures, so the backoff starts over (hardware
                        // 2026-12-28: attempt 6 after the wake, one failed first dial waited 31 s for the next).
                        self?.reconnectAttempts.removeAll()
                        self?.connectivityChanged(reason: "wake")
                    }
                }
            }
        }
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Review N3: without Telun the Control Center toggles show off, not the last state.
                self.controlCenter?.publish(.init(available: false, connected: false, bluetoothOnly: false, phoneName: nil, ringing: false))
                self.recordPresence(self.presenceDebouncer.flushAll(nowMs: Self.presenceNowMs()))
                // Reviews 2026-12-28: a received code or password does not stay on the clipboard without Telun to clear it.
                self.sensitiveClipboardExpiry.clearPending()
                // TLS-30: a Forget still waiting for its notice is not lost with the app.
                for deviceID in Array(self.pendingForgets.waiting.keys) { self.finishPendingForget(deviceID, outcome: "app_quit") }
                // Audit C-23: the phone learns at once that this Mac is gone (its sessions close, the advert is withdrawn, the
                // Bluetooth links end) instead of retrying a Mac that quit as a transient failure.
                self.tlsControl?.stop()
                self.discovery?.stop()
                self.bleCentral?.stop()
                self.diagnostics.recordStop()
            }
        })
    }

    // MARK: TLS STEP 3: the control connection over TLS

    /// The only transport to a phone since TLS step 5 (no V1 listener, no V1 dial).
    private func startTlsControl() {
        guard tlsControl == nil else { return }
        let control = TlsControlTransport(localDeviceID: deviceID, trust: registry.trustStore, identity: tlsIdentity, macIdentity: identity)
        control.record = { [weak self] event, outcome, peer in
            self?.diagnostics.record(category: "tls", event: event, outcome: outcome, peer: peer)
        }
        control.onAdopted = { [weak self] adopted in self?.adoptTlsSession(adopted) }
        // TLS STEP 4: pairing over TLS only while a QR offer exists (no offer, no pairing on the shared port).
        control.pairingAllowed = { [weak self] source in
            guard let self else { return false }
            return qrResponder.mode != nil && pairSourceLimit.allows(source)
        }
        control.onPairing = { [weak self] channel in self?.adoptPairChannel(channel) }
        control.onEnded = { [weak self] session, reason in self?.tlsSessionEnded(session, reason: reason) }
        control.onAttemptEnded = { [weak self] expectedPeer, end in
            guard let self, let expectedPeer else { return }
            diagnostics.record(category: "tls", event: "attempt_ended", outcome: String(describing: end.end), peer: expectedPeer)
            // HOTSPOT (review F2): a refusal from an announced address proves nothing about the phone (anything may answer there):
            // it is not counted as "forgotten there" and the retries go on.
            let fromHotspot = hotspotDialsInFlight.remove(expectedPeer) != nil
            let verdict = hotspotAttemptVerdict(fromHotspot: fromHotspot, authenticationFailed: end.end == .authenticationFailed,
                                                failureClass: end.failureClass, refusalsBefore: hotspotRefusals[expectedPeer, default: 0])
            if verdict.countAsRefused { dialRefused(expectedPeer) }
            hotspotRefusals[expectedPeer] = verdict.refusals == 0 || verdict.dropHotspot ? nil : verdict.refusals
            if verdict.dropHotspot {
                hotspotAddresses[expectedPeer] = nil
                diagnostics.record(category: "net", event: "hotspot_dropped", outcome: "refused", peer: expectedPeer)
            }
            // Transient: try again with the usual backoff. Permanent (no pin, revoked, pin changed): never a retry loop, except
            // from a hotspot address, which says nothing about the phone (with it dropped, the rotation goes on without it).
            let willRetry = verdict.retry && peers.connectedSession(for: expectedPeer) == nil
            // ENDPOINT REFRESH (audit C-01): a dial that never reached the phone re-resolves the service it dialled, so the retry
            // below uses the phone's current host (Android picks a new mDNS hostname after a network change; the browser says nothing).
            if let serviceName = serviceToRefresh(after: end, willRetry: willRetry, dialledHost: dialledHosts.removeValue(forKey: expectedPeer),
                                                  endpoints: registry.endpoints(for: expectedPeer).map { (host: $0.host, serviceName: $0.serviceName) }),
               let discovery {
                diagnostics.record(category: "reconnect", event: "endpoint_refresh", outcome: String(describing: end.end), peer: expectedPeer)
                discovery.refresh(serviceName: serviceName)
            }
            if willRetry { scheduleReconnect(expectedPeer) }
        }
        tlsControl = control
        tlsSessions = control.registry
        control.start()
        NSLog("TLS control connection on, port %d", Int(TlsControlTransport.port))
    }

    /// An authenticated TLS session becomes the device's connected session: no V1 handshake, the identity was proved by tls.auth and
    /// the registry checked pin, revocation and trust generation.
    private func adoptTlsSession(_ adopted: TlsControlTransport.Adopted) {
        let tls = adopted.session
        let id = tls.peerDeviceID
        guard let device = registry.device(id) else { tls.close(); return }
        // Review S-6: a dial that became a session never reports an attempt end, so its hotspot mark ends here, not with the
        // next dial's end (which would then pass as a hotspot one: not counted as forgotten there, retried though permanent).
        hotspotRefusals[id] = nil
        hotspotDialsInFlight.remove(id)
        dialledHosts[id] = nil
        let current = Session(connection: adopted.connection, peerName: device.name, tls: tls)
        current.id = tls.connectionID.map { String(format: "%02x", $0) }.joined()
        current.initiatedLocally = adopted.initiatedLocally
        current.remoteHost = Self.remoteHostString(adopted.connection)
        current.remoteDeviceID = id
        current.remoteIdentityKey = device.identityKey
        current.transportReady = true
        peers.addPending(current, initiatedLocally: adopted.initiatedLocally, expectedDeviceID: adopted.initiatedLocally ? id : nil)
        guard identify(current, as: id) else { return }
        wireHandlers(current)
        clearStatusMarks(of: id)
        peers.markConnected(current)
        sendFeatureState(to: current)
        sessionConnected(current, id: id)
        current.receive()
        refreshState()
    }

    /// TLS-30 offline case: a device that keeps refusing this Mac after the TLS handshake may have forgotten it. Only a hint; the dials go on.
    private func dialRefused(_ deviceID: String) {
        guard registry.identityKey(for: deviceID) != nil, forgottenThere.dialRefused(deviceID) else { return }
        diagnostics.record(category: "trust", event: "forgotten_there", outcome: "suspected", peer: deviceID)
        refreshState()
    }

    /// TLS-30: `trust.forgotten` over the device's own authenticated session. Nothing is deleted here: the device is shown as having forgotten
    /// this Mac and is not dialled again until it authenticates again or is forgotten here.
    private func peerForgotThisMac(_ current: Session) {
        guard let id = peers.connectedDeviceID(of: current) else { return }
        NSLog("PAIRING peer=%@ forgot this Mac; not reconnecting", String(id.prefix(8)))
        diagnostics.record(category: "trust", event: "forgotten_there", outcome: "notice", peer: id)
        _ = forgottenThere.notice(id)
        reconnectWork.removeValue(forKey: id)?.cancel()
        endSession(current, scheduleReconnect: false)
        // Its BLE link ends too (hardware 2026-12-13: it outlived the session by ~15 s and the device looked connected over Bluetooth), and no player
        // stays held for it.
        releaseMediaPlayer(of: id)
        bleLinkedDeviceIDs.remove(id)
        bleCentral?.closeDevice(id)
        let content = UNMutableNotificationContent()
        content.title = "\(displayName(id)) forgot this Mac"
        content.body = "It won't connect until you pair them again."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "telun.forgotten-there.\(id)", content: content, trigger: nil)) { [weak self] error in
            guard let error else { return }
            NSLog("PAIRING forgotten-there notification not shown: %@", String(describing: error))
            DispatchQueue.main.async { self?.diagnostics.record(category: "trust", event: "forgotten_there_notification", outcome: "failed", peer: id) }
        }
        refreshState()
    }

    private func tlsSessionEnded(_ tls: TlsSession, reason: TlsEnd) {
        guard let current = peers.identifiedSessions.first(where: { $0.tls === tls }) else { return }
        NSLog("TLS session ended peer=%@ reason=%@", String(current.remoteDeviceID.prefix(8)), String(describing: reason))
        endSession(current, scheduleReconnect: shouldRetryEndedSession(end: TlsAttemptEnd.of(reason), closeReason: current.closeReason))
    }

    // MARK: TLS STEP 4: QR pairing over TLS (pair-v1, docs/architecture/security/tls13/pairing-tls.md)

    /// The pair-v1 connection that is talking to the offer now (one at a time; others are refused by the responder as busy).
    private var pairChannel: PairTlsChannel?
    /// Bad binders per source for the current offer (reset with every new offer).
    private var pairSourceLimit = PairTls.SourceLimit()
    /// pair-v1 connections still waiting for their `pair.bind` (PV1-3).
    private var idlePairChannels = PairTls.IdleChannels<PairTlsChannel>()

    private func adoptPairChannel(_ channel: PairTlsChannel) {
        let token = ObjectIdentifier(channel)
        if let evicted = idlePairChannels.admit(channel, source: channel.source, now: QrPairingResponder.continuousNow()) {
            diagnostics.record(category: "qr", event: "tls_idle_evicted")
            evicted.close()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + PairTls.IdleChannels<PairTlsChannel>.bindTimeout + 0.05) { [weak self] in
            guard let self else { return }
            for expired in idlePairChannels.expired(now: QrPairingResponder.continuousNow()) { expired.close() }
        }
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel else { return }
            // Only the first message may be pair.bind; after it the connection is either locked or closed by the reply.
            idlePairChannels.remove(channel)
            switch message {
            case let .bind(pid, nonce, scannerID, scannerKey, scannerName, _, binder):
                let reply = qrResponder.receiveTlsBind(pid: pid, nonce: nonce, scannerID: scannerID, scannerKey: scannerKey, scannerName: scannerName,
                                                       binder: binder, exporter: channel.exporter, offererLeaf: channel.ownLeaf,
                                                       scannerLeaf: channel.peerLeaf, from: token)
                if qrResponder.lockedTlsSession == token { pairChannel = channel }
                // A wrong pid or binder (close without a reason): counted against the source; the offer survives.
                if reply == .close(nil) { pairSourceLimit.recordBadBinder(from: channel.source) }
                diagnostics.record(category: "qr", event: "tls_bind", outcome: qrResponder.lockedTlsSession == token ? "locked" : "refused")
                performTlsPairing(reply, on: channel)
            case let .scanner(signature):
                performTlsPairing(qrResponder.receiveTlsScanner(signature: signature, from: token), on: channel)
            case let .done(mac):
                let (reply, rollback) = qrResponder.receiveTlsDone(mac: mac, from: token)
                if rollback == nil, case .paired = qrResponder.phase {
                    unconfirmedPin.clear()   // pair.done was valid: the pin is confirmed
                    diagnostics.record(category: "qr", event: "paired", outcome: "tls")
                    // The phone dials the ordinary TLS listener next; this Mac may dial it too.
                }
                performTlsPairing(reply, on: channel)
                if let rollback { rollbackTlsPairingPin(rollback) }
            case .reject, .offerer, .accept:
                if let rollback = qrResponder.tlsSessionEnded(token) { rollbackTlsPairingPin(rollback) }
                channel.close()
            }
            qrPublish()
        }
        channel.onClosed = { [weak self] in
            guard let self else { return }
            idlePairChannels.remove(channel)
            if pairChannel === channel { pairChannel = nil }
            if let rollback = qrResponder.tlsSessionEnded(token) { rollbackTlsPairingPin(rollback) }
            qrPublish()
        }
        channel.start()
    }

    private func performTlsPairing(_ reply: QrPairingResponder.TlsReply, on channel: PairTlsChannel) {
        switch reply {
        case let .send(message): channel.send(message)
        case .wait: break
        case let .close(reason): channel.close(after: reason.map { .reject(reason: $0) })
        }
    }

    /// Accept over TLS: the pin is written now (compare-and-set, the QR v1 effects), then pair.accept goes out (no tentative pin).
    private func acceptTlsPairing(_ channel: PairTlsChannel) {
        guard let (_, write) = qrResponder.acceptTls() else { return qrPublish() }
        let result = registry.commitQrPin(write, endingSessionsIn: tlsSessions)   // its TLS sessions end in the same step
        switch result {
        case let .created(id), let .refreshed(id), let .replaced(id):
            if case .refreshed = result {} else { unconfirmedPin.mark(id) }   // right after the write, before any side effect; a refresh changed nothing to take back
            if let other = peers.session(for: id) { endSession(other, scheduleReconnect: false) }
            forgottenThere.clear(id)   // paired again: whatever the device said before no longer holds
            if case .replaced = result { resetDeviceState(id) } else { reconnectWork.removeValue(forKey: id)?.cancel() }
            trustedDeviceIDs = registry.trustedDeviceIDs
            bleCentral?.peersChanged()
        case .failed:
            diagnostics.record(category: "qr", event: "failed", outcome: "save_failed")
        }
        performTlsPairing(qrResponder.tlsPinWritten(result), on: channel)
        qrPublish()
    }

    /// The responder ended the pair-v1 pairing of `token` (timeout, Cancel, sleep, …): its connection closes, an unconfirmed pin goes.
    private func endTlsPairing(_ token: ObjectIdentifier, reply: QrPairingResponder.TlsReply, rollback: String?) {
        if let channel = pairChannel, ObjectIdentifier(channel) == token { performTlsPairing(reply, on: channel) }
        if let rollback { rollbackTlsPairingPin(rollback) } else { unconfirmedPin.clear() }   // nothing to take back: no pin, a refresh, or a Forget that already removed it
    }

    /// The phone never confirmed a pin this Mac wrote at Accept: it is removed again with an ordinary Forget (decisions.md "Pin lifecycle").
    private func rollbackTlsPairingPin(_ deviceID: String, outcome: String = "no_done") {
        NSLog("QR tls pairing not confirmed by the phone: removing the pin peer=%@", String(deviceID.prefix(8)))
        diagnostics.record(category: "qr", event: "pin_rolled_back", outcome: outcome, peer: deviceID)
        let outcome = trustLifecycle.forget(deviceID)
        if UnconfirmedTlsPin.mayClear(after: outcome) { unconfirmedPin.clear(ifDeviceID: deviceID) }   // .notStarted: keep it, the next start tries again
        trustedDeviceIDs = registry.trustedDeviceIDs
    }

    /// L-1: the last run ended between Accept and `pair.done` (crash, force quit, power loss): that pin was never confirmed, so it goes.
    /// Runs before the pairing listener starts, so no pairing can be in progress.
    private func rollbackPinUnconfirmedBeforeRestart() {
        guard let deviceID = unconfirmedPin.deviceID else { return }
        rollbackTlsPairingPin(deviceID, outcome: "restart")
    }

    /// Extracts the peer's dotted-quad/host string from an accepted incoming connection, for
    /// VideoChannelController to dial the dedicated video/input socket back to the same peer.
    private static func remoteHostString(_ connection: NWConnection) -> String? {
        guard case let .hostPort(host, _) = connection.endpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return "\(address)"
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }

    /// The message and failure handlers of a session, whichever transport carries it.
    private func wireHandlers(_ current: Session) {
        current.onMessage = { [weak self, weak current] message in
            guard let self, let current else { return }
            let authenticatedBefore = !current.shadowActiveReported && self.peers.phase(of: current) == .connected
            self.receive(message, in: current)
            // R3a: the first message after authentication is the evidence of an ACTIVE session.
            if authenticatedBefore {
                current.shadowActiveReported = true
                if let id = self.peers.connectedDeviceID(of: current) {
                    self.diagnostics.record(category: "session", event: "active", peer: id, attempt: current.shadowAttempt,
                                            session: sessionPseudonym(current.id))
                    self.retryShadow.active(id, attempt: current.shadowAttempt)
                }
            }
        }
        current.onFailure = { [weak self, weak current] in
            // Transport failure in any phase: only this session ends; reconnect is per device.
            guard let self, let current, self.peers.contains(current) else { return }
            let wasConnected = self.peers.phase(of: current) == .connected
            NSLog("CONNECTION lost: wasConnected=%@ peer=%@", String(wasConnected), String(current.remoteDeviceID.prefix(8)))
            self.diagnostics.record(category: "transport", event: "disconnected", outcome: "reconnecting")
            self.endSession(current, scheduleReconnect: true)
        }
    }

    /// Ends exactly one session. Other devices' sessions are untouched; single-peer feature state
    /// is reset only when this was the routed (active) session.
    private func endSession(_ current: Session, scheduleReconnect: Bool) {
        current.heartbeatWork?.cancel()
        current.timeoutWork?.cancel()
        // D3: a phone left with its BLE link alone keeps Clear All (re-seeded after settling).
        if bleLinkReady(current.remoteDeviceID) {
            clearAllDetector.reset()
            clearAllSettlingStartedAt = Date()
            DispatchQueue.main.async { [weak self] in self?.scheduleLinkClearAllCheck() }
        }
        let wasActive = current === activeSession
        // Lifecycle is bound to this session object: only the session that was started ends its
        // device (a failed pending dial or an older session never ends a newer one).
        let identifiedDeviceID = peers.deviceID(of: current)
        let wasConnected = peers.phase(of: current) == .connected
        let deviceID = peers.remove(current)
        current.close()
        let endReason = current.closeReason.map(\.token) ?? (!scheduleReconnect ? "local_close"
            : (wasConnected ? classifyTransportEnd(current.lastError) : current.lastError.map { classifyConnectFailure($0) } ?? .unknown).token)
        diagnostics.record(
            category: "session", event: wasConnected ? "lost" : "ended_before_auth", outcome: endReason,
            peer: identifiedDeviceID ?? current.expectedDeviceID,
            durationMs: Int64(Date().timeIntervalSince(current.createdAt) * 1000),
            attempt: current.shadowAttempt, session: sessionPseudonym(current.id),
            data: [
                "direction": current.initiatedLocally ? "outgoing" : "incoming",
                "sinceLastReceivedMs": Int64(Date().timeIntervalSince(current.lastReceivedAt) * 1000),
                "reconnect": scheduleReconnect ? "backoff" : "none",
            ].merging(AppStateSnapshot.facts()) { a, _ in a }
        )
        // CONNECTIVITY DIAGNOSTICS V1: only ends that reconnect are outages (pause/forget are not).
        if scheduleReconnect {
            if wasConnected, let identifiedDeviceID {
                let reason = current.closeReason ?? classifyTransportEnd(current.lastError)
                if registry.trustedDeviceIDs.contains(identifiedDeviceID) {
                    recordLink(linkOutages.disconnected(identifiedDeviceID, reason: reason))
                    retryShadow.attemptEnded(identifiedDeviceID, attempt: current.shadowAttempt)
                    retryShadow.sessionLost(identifiedDeviceID)
                }
            } else if current.initiatedLocally || identifiedDeviceID != nil,
                      let target = identifiedDeviceID ?? current.expectedDeviceID,
                      // Only trusted devices have outages (an announced id is no proof before
                      // authentication), and not while another session of it is connected.
                      registry.trustedDeviceIDs.contains(target), peers.connectedSession(for: target) == nil {
                let reason = current.closeReason ?? (current.lastError.map { classifyConnectFailure($0) } ?? .unknown)
                recordLink(linkOutages.connectFailed(target, result: reason))
                retryShadow.attemptFailed(target, reason: reason, identityMismatch: current.shadowIdentityMismatch, attempt: current.shadowAttempt)
            }
        }
        // ENDPOINT REFRESH runs on the dial's own end (onAttemptEnded, audit C-01): a session here was always ready.
        // R3a attempt journal: an attempt that lost to another connected session of the same peer.
        if !wasConnected, let attempt = current.shadowAttempt, let target = identifiedDeviceID ?? current.expectedDeviceID,
           peers.connectedSession(for: target) != nil {
            retryShadow.attemptSuperseded(target, attempt: attempt)
        }
        if wasActive { interruptFeatureTransfers() }
        recomputeActivePeer()
        if let identifiedDeviceID { peerLifecycle.sessionEnded(deviceID: identifiedDeviceID, session: current) }
        if scheduleReconnect, let deviceID, registry.trustedDeviceIDs.contains(deviceID) {
            self.scheduleReconnect(deviceID)
            bleCentral?.lookNow(reason: "session_lost") // C-13: the Bluetooth fallback matters most now
        }
    }

    /// Binds a socket to the device it announced (proved later by the identity signature).
    private func identify(_ current: Session, as remoteID: String) -> Bool {
        let (result, displaced) = peers.identify(current, as: remoteID)
        guard result == .identified else {
            NSLog("CONNECT rejecting connection for peer=%@: %@", String(remoteID.prefix(8)), String(describing: result))
            diagnostics.record(category: "session", event: "rejected", outcome: String(describing: result), peer: remoteID,
                               attempt: current.shadowAttempt, data: [
                                   "direction": current.initiatedLocally ? "outgoing" : "incoming",
                                   "existingState": String(describing: peers.state(of: remoteID)),
                                   "existingSinceLastReceivedMs": peers.connectedSession(for: remoteID).map { Int64(Date().timeIntervalSince($0.lastReceivedAt) * 1000) },
                               ])
            let identifiedDeviceID = peers.deviceID(of: current)
            peers.remove(current)
            if let identifiedDeviceID { peerLifecycle.sessionEnded(deviceID: identifiedDeviceID, session: current) }
            current.timeoutWork?.cancel()
            current.close()
            retryShadow.attemptSuperseded(remoteID, attempt: current.shadowAttempt)
            refreshState()
            return false
        }
        if let displaced {
            NSLog("CONNECT simultaneous dial with peer=%@: keeping the lower-id initiated connection", String(remoteID.prefix(8)))
            diagnostics.record(category: "session", event: "displaced", outcome: "simultaneous_dial", peer: remoteID,
                               attempt: displaced.shadowAttempt)
            displaced.heartbeatWork?.cancel()
            displaced.timeoutWork?.cancel()
            displaced.close()
            // Audit C-22: identify already took it out of the table, so no later end finds it: its per-device state ends here.
            peerLifecycle.sessionEnded(deviceID: remoteID, session: displaced)
            retryShadow.attemptSuperseded(remoteID, attempt: displaced.shadowAttempt)
        }
        return true
    }

    /// Ends in-flight call exchanges of the single-peer feature layer. File transfers are not
    /// part of it any more (MD-6): they belong to their own peer and end only with that peer.
    private func interruptFeatureTransfers() {
        clearCallStatus()
    }

    /// The routing seam: recomputes which connected device today's single-peer features use.
    private func recomputeActivePeer() {
        let next = DeviceRouting.activePeer(
            mode: settings.deviceRoutingMode,
            preferredDeviceID: settings.preferredDeviceID,
            connected: peers.connectedInOrder
        )
        guard next != activePeerID else {
            refreshState()
            return
        }
        let previous = activePeerID.flatMap { peers.session(for: $0) }
        activePeerID = next
        NSLog("ROUTING active peer -> %@", next.map { String($0.prefix(8)) } ?? "none")
        activePeerChanged(previous: previous)
        refreshState()
    }

    /// Feature layer only. Today's single-peer features restart against the newly routed session.
    /// No session, capability, trust or connection state changes, and no capability update is sent.
    private func activePeerChanged(previous: Session?) {
        // Transfers bound to the previous peer cannot complete through the feature layer any more.
        if previous != nil { interruptFeatureTransfers() }
        // MD-7: handoff cards and links belong to their own peer, not to the routed one.
        mediaController.reset()
        // Webcam: it belongs to the Mac's routed phone; a new route starts from nothing (review W2).
        if webcam != nil { endWebcam() }
        videoChannel.reset()
        screenStreamDecoder.reset()
        // MD-9: a notification call card belongs to its own phone (it goes with that phone's session
        // or notification); only the routed-only telecom card follows routing.
        if remoteCall?.source == .telecom { clearRemoteCall() }
        remoteFeatures = defaultRemoteFeatureState()
        remoteFeatureStateReceived = false
        guard let current = activeSession, peers.phase(of: current) == .connected else { return }
        clearAllDetector.reset() // a new session re-seeds from what is delivered after settling
        clearAllSettlingStartedAt = Date()
        if let capabilities = activePeerID.flatMap(peers.capabilities(for:)) { applyRemoteFeatures(capabilities) }
    }

    /// Today's single-value status (UI, menu icon, feature guards), derived from the Core.
    /// `.connected` means the routed (active) device is connected.
    private func refreshState() {
        let next: PairingState
        if let current = activeSession, peers.phase(of: current) == .connected {
            next = .connected(deviceID: current.remoteDeviceID, peerName: current.peerName)
        } else if let failureMessage {
            next = .failed(failureMessage)
        } else if let dialing = (peers.identifiedSessions + peers.pendingSessions).first(where: { $0.initiatedLocally }) {
            next = .connecting(dialing.peerName)
        } else {
            next = .idle
        }
        if state != next { state = next }
    }

    /// Protocol messages owned by the Core; everything else belongs to a feature.
    private static let coreMessageKinds: Set<String> = [
        "heartbeat.ping", "heartbeat.pong", "features.update",
        // TLS-30: the device forgot this Mac (sent just before its Forget closes the session).
        "trust.forgotten",
        // PROD-57: the phone's connection mode (the later change wins on both devices), or "off" (TLN-0037).
        "link.mode",
    ]

    /// MD-3: features that address devices explicitly; consumed from every connected session.
    private static let deviceAddressedMessageKinds: Set<String> = [
        "ping.request", "ping.ack", "find.start", "find.stop", "find.started", "find.stopped",
        "attention.state",
        // MD-4c: telemetry is per peer in both directions.
        "battery.update", "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
        // MD-5: clipboard is sent to and accepted from an explicit peer.
        "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
        // PROD-16 (security review S1): the phone the windows show answers on its own session,
        // routed or not; receivePhoneApps accepts only that phone.
        "phone.page", "phone.changed", "sms.sent", "phone.media",
        // One switch (2026-12-25): the phone's answer to "use Phone & Messages with this phone".
        "phone.enable.result",
        // User 2026-11-25: the answer to the Phone window's call, from the phone it called on.
        "calls.started", "calls.confirmation_required", "calls.rejected",
        // MD-6: file transfers belong to the peer that sends or receives them.
        "files.offer", "files.accept", "files.chunk", "files.chunk.ack", "files.complete",
        "files.complete.ack", "files.rejected", "files.cancel", "files.cancel.ack",
        // MD-7: quick actions reach any connected peer; receiveQuickPayload keeps feature "media"
        // with the routed peer (QuickPayloadGate).
        "quick.request", "quick.result",
        // MD-9: each phone mirrors its notifications to one Mac it chooses; this Mac shows them
        // from any connected phone that may mirror here, whatever this Mac routes to.
        "notifications.post", "notifications.remove", "notifications.sync",
        // MD-10: Android's player is shown from its phone whatever this Mac routes to.
        "media.remote.state", "media.remote.action.ack",
    ]

    /// UP-3: the one router the received feature messages go through first (core/messaging/macos/FeatureRouter.swift).
    private lazy var featureRouter = makeFeatureRouter()

    /// The kinds the router owns. A handler throws `PairingError.invalidMessage` for a payload it cannot use, as the
    /// cases here did; the message is then dropped and counted, the session stays (docs/protocol.md, "A message that fails its checks").
    private func makeFeatureRouter() -> FeatureRouter<Session> {
        let router = FeatureRouter<Session>(
            sessionID: { $0.id },
            connectedSender: { [weak self] in self?.peers.connectedDeviceID(of: $0) },
            acceptMessageID: { $0.acceptMessageID($1) })

        // Phase 2 attention: the phone tells this Mac whether alerts are here, the setting, and a claim's challenge.
        router.register("attention.state") { [weak self] inbound in
            guard let self, let state = AttentionStatePayload.parse(inbound.payload) else { throw PairingError.invalidMessage }
            attentionReporter.receive(state, from: inbound.sender)
        }
        router.register("ping.request",
                        gate: { [weak self] session in
                            guard let self else { return false }
                            if featureEnabled(.ping, current: session) { return true }
                            sendFeatureState()
                            return false
                        }) { [weak self] inbound in
            guard let self,
                  let ping = try? JSONDecoder().decode(PingPayload.self, from: inbound.payload),
                  ping.version == 1 else { throw PairingError.invalidMessage }
            NSSound(named: NSSound.Name("Glass"))?.play()
            setTransientPingStatus("Ping from \(inbound.session.peerName)")
            inbound.session.send(PairingMessage(kind: "ping.ack", sessionId: inbound.session.id,
                                                messageId: inbound.message.messageId))
            NSLog("PLUGIN ping received")
        }
        router.register("ping.ack", delivery: .signal) { [weak self] inbound in
            guard let self, let requestID = inbound.message.messageId,
                  pings.acknowledge(requestID: requestID, from: inbound.sender) else { return }
            setTransientPingStatus("Ping delivered to \(displayName(inbound.sender))")
        }

        router.register("find.start",
                        gate: { [weak self] in self?.featureEnabled(.findDevice, current: $0) ?? false }) { [weak self] inbound in
            try self?.handleFind(inbound, start: true)
        }
        router.register("find.stop") { [weak self] inbound in try self?.handleFind(inbound, start: false) }
        router.register("find.started") { [weak self] inbound in
            try self?.findAcknowledged(inbound, ringing: true)
        }
        router.register("find.stopped") { [weak self] inbound in
            try self?.findAcknowledged(inbound, ringing: false)
        }

        router.register("battery.update",
                        gate: { [weak self] in self?.featureEnabled(.battery, current: $0) ?? false }) { [weak self] inbound in
            guard let battery = try? JSONDecoder().decode(BatteryPayload.self, from: inbound.payload),
                  (0...100).contains(battery.level) else { throw PairingError.invalidMessage }
            self?.telemetry.update(inbound.sender) {
                $0.battery = RemoteBatteryStatus(level: battery.level, isCharging: battery.isCharging)
            }
            NSLog("PLUGIN battery received level=%d charging=%@", battery.level, String(battery.isCharging))
        }
        // Not gated by one telemetry feature: each field block checks its own toggle (MD-4c: values belong to the sender).
        router.register("telemetry.update") { [weak self] inbound in
            guard let self,
                  let telemetry = try? JSONDecoder().decode(TelemetryPayload.self, from: inbound.payload),
                  applyTelemetryUpdate(telemetry, from: inbound.sender,
                                       enabled: { self.featureEnabled($0, current: inbound.session) }) else {
                throw PairingError.invalidMessage
            }
        }
        router.register("telemetry.subscribe", delivery: .signal) { [weak self] in self?.telemetrySubscribed(by: $0.sender) }
        router.register("telemetry.unsubscribe", delivery: .signal) { [weak self] in self?.telemetryUnsubscribed(by: $0.sender) }

        // MD-9: each phone mirrors its notifications to one Mac it chooses; this Mac shows them from any connected
        // phone that may mirror here (the gate), whatever it routes to. The sender is the authenticated session's.
        let mirrorsHere: (Session) -> Bool = { [weak self] in self?.notificationSender($0) != nil }
        router.register("notifications.post", gate: mirrorsHere) { [weak self] inbound in
            guard let notification = RemoteNotificationPayload.parse(inbound.payload) else { throw PairingError.invalidMessage }
            self?.receiveRemoteNotificationPost(notification, deviceID: inbound.sender)
        }
        router.register("notifications.remove", gate: mirrorsHere) { [weak self] inbound in
            guard let reference = NotificationReferencePayload.parse(inbound.payload) else { throw PairingError.invalidMessage }
            self?.receiveRemoteNotificationRemoval(reference.notificationId, deviceID: inbound.sender)
        }
        router.register("notifications.sync", gate: mirrorsHere) { [weak self] inbound in
            guard let self,
                  let sync = try? JSONDecoder().decode(NotificationSyncPayload.self, from: inbound.payload),
                  isValidNotificationSyncPayload(sync) else { throw PairingError.invalidMessage }
            // Identity and cleanup stay scoped to the authenticated sender: an empty sync (the phone moved its
            // notifications to another Mac) removes only this phone's copies.
            guard let snapshot = notificationSyncAssembler.add(sync, deviceID: inbound.sender) else { return }
            applyNotificationEvent(.snapshot(deviceID: inbound.sender, notificationIDs: snapshot))
            // The projection follows: whatever NC still has of this phone and the domain does not show goes.
            clearDeliveredRemoteNotifications(reason: "sync") { $0 == inbound.sender }
            recordResyncVerified("notifications", sender: inbound.sender, in: inbound.session)
        }
        registerFileRoutes(on: router)
        registerClipboardRoutes(on: router)
        registerCallRoutes(on: router)
        registerMediaRoutes(on: router)
        return router
    }

    private func handleFind(_ inbound: FeatureRouter<Session>.Inbound, start: Bool) throws {
        guard let find = try? JSONDecoder().decode(FindDevicePayload.self, from: inbound.payload),
              find.alertId == "active" else { throw PairingError.invalidMessage }
        handleFindCommand(from: inbound.sender, start: start)
    }

    private func findAcknowledged(_ inbound: FeatureRouter<Session>.Inbound, ringing: Bool) throws {
        guard let reported = try? JSONDecoder().decode(FindDevicePayload.self, from: inbound.payload),
              reported.alertId == "active" else { throw PairingError.invalidMessage }
        find.remoteReported(inbound.sender, ringing: ringing)
    }

    // The one place a received feature payload is opened (the TLS session protects it). Session and state checks stay with the caller.

    /// Accepts the message id once (replay) and returns the payload; nil for a replayed id or a payload that is not valid base64.
    private func openPayload(_ message: PairingMessage, id: String, in current: Session) -> Data? {
        guard current.acceptMessageID(id) else { return nil }
        return openPlainPayload(message)
    }

    /// The one place an outgoing feature payload becomes a message.
    private func featureMessage(_ kind: String, payload: Data, in session: Session, messageID: String = UUID().uuidString.lowercased(),
                               transferID: String? = nil) -> PairingMessage? {
        plainFeatureMessage(kind, payload: payload, sessionID: session.id, messageID: messageID, transferID: transferID)
    }

    private func receive(_ message: PairingMessage, in current: Session) {
        // TLS-30: a session this Mac is forgetting carries nothing more in.
        guard !current.revoking else { return }
        // Anything over the session shows it reaches the phone: no longer suspect (as on Android, where this is
        // the first thing receive does). Only a media state used to clear it, so after one message over the link
        // the panel kept saying "Local network: not responding" while telemetry and files went over TCP.
        if peers.phase(of: current) == .connected { sessionNoLongerSuspect(current.remoteDeviceID) }
        // COMPATIBILITY SEAM: features consume only the routed session. An inactive session stays
        // connected; its feature messages are received by the Core but not consumed yet.
        guard Self.coreMessageKinds.contains(message.kind) || Self.deviceAddressedMessageKinds.contains(message.kind)
                || current === activeSession else {
            if peers.phase(of: current) == .connected {
                current.unconsumedFeatureMessages += 1
                if current.unconsumedFeatureMessages == 1 {
                    NSLog("ROUTING feature messages from inactive peer=%@ not consumed (kind=%@)", String(current.remoteDeviceID.prefix(8)), message.kind)
                    diagnostics.record(category: "routing", event: "inactive_peer_feature_message", outcome: "not_consumed")
                }
            }
            return
        }
        do {
            // UP-3: the kinds the router owns (`featureRouter.kinds`) are checked and handled there.
            switch try featureRouter.dispatch(message, in: current) {
            case .notMine: break
            case .handled, .dropped: return
            case .invalid(let reason):
                messageDropped(in: current, outcome: reason)
                return
            }
            switch message.kind {
            case "quick.request", "quick.result":
                receiveQuickPayload(message, current: current)
            case "heartbeat.ping":
                guard message.sessionId == current.id, peers.phase(of: current) == .connected else { return }
                current.heartbeatSupported = true
                current.send(PairingMessage(kind: "heartbeat.pong", sessionId: current.id, messageId: message.messageId))
            case "heartbeat.pong":
                guard message.sessionId == current.id, peers.phase(of: current) == .connected else { return }
                current.heartbeatSupported = true
            case "trust.forgotten":
                guard message.sessionId == current.id, peers.phase(of: current) == .connected else { return }
                peerForgotThisMac(current)
            case "link.mode":
                guard message.sessionId == current.id, peers.phase(of: current) == .connected,
                      let id = peers.connectedDeviceID(of: current) else { return }
                // TLN-0037: "off" = Telun is turning off on the phone: shown as such, no mode change (it connects when it is back).
                if message.status == "off" { phoneTurnedOff(id); return }
                guard let mode = ConnectionMode(rawValue: message.status ?? ""), let at = message.sequence, at >= 0 else { return }
                receiveConnectionMode(ConnectionModeState(mode: mode, changedAt: at), from: id)
            case "features.update":
                // A repeat, a stray or an unconnected one is ignored like any other kind.
                guard peers.phase(of: current) == .connected,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID) else { return }
                // Negotiation is the one message a session cannot do without: a broken one ends the session, a
                // newer version is ignored (FeatureStateMessage, docs/protocol.md).
                let capabilities: [String: Bool]
                switch openPlainPayload(message).map(FeatureStateMessage.parse) ?? .broken {
                case .valid(let parsed):
                    // Core: every session keeps its own real negotiated capabilities.
                    capabilities = parsed
                case .unknownVersion:
                    diagnostics.record(category: "protocol", event: "features_update_ignored", outcome: "unknown_version")
                    return
                case .broken:
                    NSLog("PROTOCOL broken features.update from peer=%@, closing that session", String(current.remoteDeviceID.prefix(8)))
                    if current.closeReason == nil { current.closeReason = .protocolError }
                    current.close()
                    diagnostics.record(category: "protocol", event: "negotiation_invalid", outcome: "session_closed")
                    return
                }
                let previousCapabilities = peers.capabilities(for: current.remoteDeviceID)
                peers.setCapabilities(capabilities, for: current)
                // BLE CONTROL PLANE: capabilities exist only with a session; remember them for the phone's
                // BLE link while the session is gone (BleControlPlane.swift).
                linkCapabilities.record(current.remoteDeviceID, capabilities)
                // Features: only the routed session's capabilities drive today's single-peer features.
                if current === activeSession { applyRemoteFeatures(capabilities) }
                // MD-10: this phone's player goes only when it turns media off (not on every update).
                if mediaRemoteClearedByFeatureUpdate(capabilities: capabilities, peer: current.remoteDeviceID,
                                                     shownFrom: mediaRemote.deviceID) {
                    mediaPlayerReset(mediaRemote.deviceID)
                    mediaRemote.reset()
                }
                // MD-9: this peer's mirrored notifications (and its call card) go when it turns them off.
                if previousCapabilities?[TelunFeature.notifications.rawValue] != false,
                   capabilities[TelunFeature.notifications.rawValue] == false {
                    let peerID = current.remoteDeviceID
                    removeAllRemoteNotifications(reason: "peer_feature_off") { $0 == peerID }
                }
                // MD-6: this peer's transfers stop when it turns file transfer off; others continue.
                if previousCapabilities?[TelunFeature.files.rawValue] == true,
                   capabilities[TelunFeature.files.rawValue] == false {
                    peerTurnedFilesOff(current.remoteDeviceID)
                }
                if previousCapabilities != capabilities {
                    peerLifecycle.authorizationChanged(deviceIDs: [current.remoteDeviceID])
                }
                // MD-4c: this peer's telemetry follows its own grant; it gets our battery right away.
                for metric in TelemetryMetric.allCases where capabilities[metric.feature.rawValue] == false {
                    telemetry.clear(metric, for: current.remoteDeviceID)
                }
                publishLocalBattery(force: true, to: current.remoteDeviceID)
                if telemetrySubscribers.deviceIDs.contains(current.remoteDeviceID) {
                    // A re-enabled metric must not wait for the 100 MiB dead-band.
                    telemetrySubscribers.resetDeadBand(current.remoteDeviceID)
                    publishLocalStorage()
                    publishLocalMemory()
                }
                // MD-3: Ping/Find state of exactly this device follows its own grant.
                if capabilities[TelunFeature.ping.rawValue] == false, pings.deviceEnded(current.remoteDeviceID) {
                    setTransientPingStatus("Ping is turned off on \(current.peerName)")
                }
                if capabilities[TelunFeature.findDevice.rawValue] == false, find.deviceEnded(current.remoteDeviceID) {
                    stopMacSound()
                }
            case "webcam.state":
                receiveWebcamState(message, current: current)
            case "phone.page", "phone.changed", "sms.sent", "phone.media":
                receivePhoneApps(message, current: current)
            case "phone.enable.result":
                receivePhoneEnableResult(message, current: current)
            case "screenshare.remoteStartResult":
                NSLog("REMOTE_START result from Android: %@", message.status ?? "unknown")
            case "video.offer", "video.accept", "video.reject", "video.stop",
                 "input.offer", "input.accept", "input.reject", "input.stop":
                receiveVideoChannelMessage(message, current: current)
            default:
                break
            }
        } catch {
            // Audit A/B, decided 2026-12-19 (docs/protocol.md, "A message that fails its checks"): a message that
            // fails its checks, or fails locally (a full disk), is dropped and counted; the session stays. Only the
            // transport ends a session (framing, heartbeat, forgetting). What the message belonged to ends with it.
            NSLog("PROTOCOL message kind=%@ from peer=%@ dropped", message.kind, String(current.remoteDeviceID.prefix(8)))
            messageDropped(in: current, outcome: error is PairingError || error is IncomingFileError ? "invalid" : "local_error")
        }
    }

    /// Counts a dropped message; a session that produces a burst of them is broken or hostile and ends
    /// (InvalidMessageBudget).
    private func messageDropped(in current: Session, outcome: String) {
        diagnostics.record(category: "protocol", event: "message_dropped", outcome: outcome)
        guard current.invalidMessages.spend() else { return }
        NSLog("PROTOCOL too many dropped messages from peer=%@, closing that session", String(current.remoteDeviceID.prefix(8)))
        if current.closeReason == nil { current.closeReason = .protocolError }
        current.close()
        diagnostics.record(category: "protocol", event: "message_flood", outcome: "session_closed")
    }

    /// Mirrors the routed session's capabilities into today's single-peer feature state.
    private func applyRemoteFeatures(_ capabilities: [String: Bool]) {
        remoteFeatures = Dictionary(uniqueKeysWithValues: TelunFeature.allCases.map {
            ($0, capabilities[$0.rawValue] ?? false)
        })
        remoteFeatureStateReceived = true
        mediaController.reset()
        videoChannel.reset()
        screenStreamDecoder.reset()
        mediaController.refresh()
        if remoteFeatures[.calls] == false { clearCallStatus() }
        flushPendingCallIfPossible()
    }

    /// A device's status marks, also a left-over "still paired there" card (R5 / Q-4): it authenticated again.
    private func clearStatusMarks(of id: String) {
        blockedDeviceIDs.remove(id)
        forgottenThere.clear(id)
        peerIdentityLostDeviceIDs.remove(id)
        stillPairedThere[id] = nil
        trustLifecycle.pairedAgain(deviceID: id) // A-5: by device, not by name; the list is the lifecycle's
    }

    /// Everything that follows a session becoming the device's connected one (its TLS registration).
    private func sessionConnected(_ current: Session, id: String) {
        failureMessage = nil // transient only: trust warnings are separate and untouched
        registry.recordConnection(deviceID: id, name: current.peerName, at: Date())
        diagnostics.record(category: "session", event: "authenticated", peer: id, attempt: current.shadowAttempt,
                           session: sessionPseudonym(current.id),
                           data: ["direction": current.initiatedLocally ? "outgoing" : "incoming"])
        recordLink(linkOutages.connected(id))
        retryShadow.attemptAuthenticated(id, attempt: current.shadowAttempt, session: sessionPseudonym(current.id))
        reconnectAttempts[id] = 0
        reconnectWork.removeValue(forKey: id)?.cancel()
        turnedOffDeviceIDs.remove(id) // TLN-0037
        // PROD-57: both devices tell their mode on every new session; the later change wins. A session that came although this
        // device is not Automatic ends unless the phone's newer Automatic arrives first (its user pressed Connect).
        sendConnectionMode(connectionModes.state(of: id), to: id)
        if !connectionModes.mode(of: id).usesWiFi { applyConnectionMode(of: id) }
        // Per-device last endpoint from current discovery, whichever side initiated.
        if let endpoint = registry.endpoints(for: id).first {
            lastEndpoints[id] = (endpoint.host, endpoint.port, current.peerName)
        }
        // The feature state was already sent while waiting for the device's.
        scheduleHeartbeat(for: current)
        if settings.preferredDeviceID == nil { settings.setPreferredDevice(id) }
        recomputeActivePeer()
        sessionNoLongerSuspect(id) // a new session: it reaches the phone again
        if mediaUnreachable == id { mediaReachableAgain() }
        peerLifecycle.sessionStarted(deviceID: id, session: current) { [peers] in peers.connectedSession(for: id) === current }
        NSLog("PAIRING verified peer=%@ transport=%@", String(id.prefix(8)), "tls")
    }

    // MARK: MD-1 routing foundation (see core/messaging/README.md)

    /// Read-only projection of trusted and connected devices for routing and UI. Identity and trust
    /// stay in the registry; nothing here can change them.
    var deviceDirectory: [DeviceDirectoryEntry] {
        var connectedNames: [String: String] = [:]
        for session in peers.identifiedSessions {
            if let id = peers.connectedDeviceID(of: session) { connectedNames[id] = session.peerName }
        }
        return DeviceDirectory.entries(
            trusted: registry.devices.map {
                DeviceDirectory.TrustedDevice(deviceID: $0.id, name: $0.name, platform: $0.platform, deviceType: $0.deviceType)
            },
            presence: registry.presence,
            connectedNames: connectedNames,
            state: { [peers] in peers.state(of: $0) },
            capabilities: { [peers] in peers.capabilities(for: $0) },
            routedDeviceID: activePeerID
        )
    }

    /// One device of the directory, or nil if it is neither trusted nor connected.
    func device(_ deviceID: String) -> DeviceDirectoryEntry? {
        deviceDirectory.first { $0.deviceID == deviceID }
    }

    /// Whether `feature` is offered between this Mac and `deviceID` in the given direction
    /// (applicability, the peer's capability, the local per-device grant). Unknown device: not offered.
    func applicability(
        of feature: FeatureApplicability.Feature,
        with deviceID: String,
        localIsSource: Bool
    ) -> FeatureApplicabilityResult {
        guard let peer = device(deviceID) else { return .notApplicable }
        // MD-6: Mac <-> Mac file transfers need this Mac's opt-in (off by default).
        if feature == .files,
           !FileTransferPolicy.allows(local: localProfile.platform, peer: peer.platform, macToMacEnabled: settings.macToMacFilesEnabled) {
            return .notApplicable
        }
        return FeatureApplicability.evaluate(feature, local: localProfile, peer: peer, localIsSource: localIsSource) { [settings] key in
            TelunFeature(rawValue: key).map { settings.isEnabled($0, for: deviceID) } ?? true
        }
    }

    /// UI: whether the card shows `feature` for `deviceID`. BLE CONTROL PLANE: a phone reachable only
    /// over its BLE link keeps everything it took in its last session - nothing disappears; a feature
    /// that needs the session then asks for Wi-Fi (`requireNetwork`).
    func shownOnCard(_ feature: FeatureApplicability.Feature, _ deviceID: String) -> Bool {
        guard let peer = device(deviceID) else { return false }
        guard peer.connection != .connected, bleLinkReady(deviceID) else {
            return applicability(of: feature, with: deviceID, localIsSource: true) == .offered
        }
        let linkEntry = DeviceDirectoryEntry(deviceID: peer.deviceID, name: peer.name, isTrusted: peer.isTrusted,
                                             connection: peer.connection, capabilities: linkCapabilities.of(deviceID),
                                             platform: peer.platform, kind: peer.kind, isRouted: peer.isRouted)
        return FeatureApplicability.evaluate(feature, local: localProfile, peer: linkEntry, localIsSource: true) { [settings] key in
            TelunFeature(rawValue: key).map { settings.isEnabled($0, for: deviceID) } ?? true
        } == .offered
    }

    /// True when `deviceID` has a session (the feature may go ahead). With only its BLE link up, shows
    /// the Wi-Fi alert and returns false - the feature does nothing.
    @discardableResult
    func requireNetwork(_ deviceID: String?) -> Bool {
        guard let deviceID, peers.connectedSession(for: deviceID) == nil, bleLinkReady(deviceID) else { return true }
        let alert = NSAlert()
        alert.messageText = "Connected over Bluetooth"
        alert.informativeText = wifiRequiredNotice(peerName: displayName(deviceID))
        alert.addButton(withTitle: "OK")
        _ = NotchModal.runAlert(alert)
        return false
    }

    /// Addressed messaging: sends an encrypted feature message to exactly this device's connected
    /// session, independent of the routed (active) peer. False when that device is not connected.
    /// `deliveryClass` declares what the message needs (PeerDelivery): the session when connected, else
    /// (P5, enabled media kinds only) the device's BLE link - never both, never another peer.
    /// Whether a session that already looks dead (the phone uses its link) is still chosen is decided
    /// by PeerDelivery from `transportState(for:)` - never by the feature that sends.
    @discardableResult
    func send(to deviceID: String, kind: String, payload: Data, messageID: String = UUID().uuidString.lowercased(),
              deliveryClass: DeliveryClass = .sessionOnly) -> Bool {
        // Phase 2 (OD-28): a clipboard sent, Find or Ping is the user acting on this Mac: a claim goes through its challenge.
        if Self.implicitClaimKinds.contains(kind) { attentionReporter.userActed() }
        return PeerDelivery.deliver(
            to: deviceID, kind: kind, deliveryClass: deliveryClass, peers: peers,
            transport: transportState(for: deviceID),
            viaSessionIndependent: { [weak self] in
                // BLE CONTROL PLANE: clipboard carries its messageId inside (BLE has no envelope).
                let plaintext = bleClipboardKinds.contains(kind) ? bleClipboardPlaintext(messageID: messageID, plaintext: payload) : payload
                guard let plaintext else { return false }
                return self?.bleCentral?.sendMessage(to: deviceID, kind: kind, plaintext: plaintext) ?? false
            }
        ) { session in
            guard let message = featureMessage(kind, payload: payload, in: session, messageID: messageID) else { return false }
            session.send(message)
            return true
        }
    }

    private func emitLocalAuthorizationChanges(global: [TelunFeature: Bool], perDevice: [String: [TelunFeature: Bool]]) {
        let changed = DeviceAuthorization.changedDevices(
            oldGlobal: authorizationSnapshot.global,
            newGlobal: global,
            oldPerDevice: authorizationSnapshot.perDevice,
            newPerDevice: perDevice,
            devices: registry.trustedDeviceIDs.union(peers.connectedInOrder.map(\.deviceID))
        )
        authorizationSnapshot = (global, perDevice)
        peerLifecycle.authorizationChanged(deviceIDs: changed)
    }

    /// Sends every connected session its real local feature state (per-device settings). Never
    /// depends on which device is active.
    func sendFeatureState() {
        // PROD-36: a phone reachable only over its link hears it there.
        for deviceID in bleLinkedDeviceIDs where peers.connectedSession(for: deviceID) == nil {
            sendLinkFeatureState(to: deviceID)
        }
        for current in peers.identifiedSessions where peers.phase(of: current) == .connected {
            sendFeatureState(to: current)
        }
    }

    /// PROD-36: the feature state over the authenticated BLE link while there is no session. Before
    /// this, a link knew only what the last TCP session had said: without one it carried nothing
    /// ("connect to the same Wi-Fi once") and a setting changed meanwhile never arrived.
    private func sendLinkFeatureState(to deviceID: String) {
        guard peers.connectedSession(for: deviceID) == nil, registry.trustedDeviceIDs.contains(deviceID) else { return }
        let features = PeerFeatureState.payload(for: deviceID) { [settings] in settings.isEnabled($0, for: $1) }
        guard let payload = try? JSONEncoder().encode(FeatureStatePayload(version: 1, features: features)) else { return }
        if bleCentral?.sendMessage(to: deviceID, kind: "features.link", plaintext: payload) == true {
            diagnostics.record(category: "ble", event: "features_sent", peer: deviceID)
        }
    }

    /// PROD-36: a phone's feature state over its link; the session's features.update decides while there is one.
    private func receiveLinkFeatureState(deviceID: String, plaintext: Data, linkSession: String) {
        guard peers.connectedSession(for: deviceID) == nil, registry.trustedDeviceIDs.contains(deviceID) else { return }
        // Security review 2026-11-29 F1/F2 (as L1 on TCP): only from the link that is current now. One
        // delivered before a Forget / QR replacement, or by a link a new session replaced, records nothing.
        guard bleCentral?.statusSnapshot().links[deviceID]?.session == linkSession else {
            diagnostics.record(category: "ble", event: "features_ignored", outcome: "stale_link", peer: deviceID)
            return
        }
        guard let capabilities = linkFeatureCapabilities(plaintext) else {
            diagnostics.record(category: "ble", event: "features_ignored", outcome: "invalid", peer: deviceID)
            return
        }
        let previous = linkCapabilities.of(deviceID)
        linkCapabilities.record(deviceID, capabilities)
        diagnostics.record(category: "ble", event: "features_received", peer: deviceID)
        // Transition 14: as over TCP (MD-9), this phone's notifications go when it turns them off.
        if previous?[TelunFeature.notifications.rawValue] != false, capabilities[TelunFeature.notifications.rawValue] == false {
            removeAllRemoteNotifications(reason: "peer_feature_off") { $0 == deviceID }
        }
        // As over TCP (MD-10): this phone's player goes when it turns media off.
        if mediaRemoteClearedByFeatureUpdate(capabilities: capabilities, peer: deviceID, shownFrom: mediaRemote.deviceID) {
            mediaPlayerReset(mediaRemote.deviceID)
            mediaRemote.reset()
        }
        if previous != capabilities { refreshState() }
    }

    private func sendFeatureState(to current: Session) {
        guard peers.phase(of: current) == .connected else { return }
        let features = PeerFeatureState.payload(for: current.remoteDeviceID) { [settings] in settings.isEnabled($0, for: $1) }
        guard let payload = try? JSONEncoder().encode(FeatureStatePayload(version: 1, features: features)),
              let message = featureMessage("features.update", payload: payload, in: current) else { return }
        current.send(message)
    }

    func markTransferCancelled(_ key: FileTransferKey) {
        cancelledFileTransfers.insert(key)
    }

    func updateFileTransfer(_ key: FileTransferKey, name: String, status: String, active: Bool, outgoing: Bool) {
        let previous = fileTransfers[key.rowID]
        fileTransfers[key.rowID] = FileTransferRow(
            id: key.rowID,
            name: name,
            status: status,
            active: active,
            startedAt: previous?.startedAt ?? Date(),
            retryable: !active && outgoingFileSources[key] != nil,
            deviceID: key.deviceID,
            peerName: displayName(key.deviceID),
            outgoing: outgoing
        )
        pruneTransferHistory()
        refreshFileTransferActive()
    }

    func markFileTransferFinished(_ key: FileTransferKey, status: String) {
        guard let transfer = fileTransfers[key.rowID] else { return }
        fileTransfers[key.rowID] = FileTransferRow(
            id: transfer.id,
            name: transfer.name,
            status: status,
            active: false,
            startedAt: transfer.startedAt,
            retryable: outgoingFileSources[key] != nil,
            deviceID: transfer.deviceID,
            peerName: transfer.peerName,
            outgoing: transfer.outgoing
        )
        pruneTransferHistory()
        refreshFileTransferActive()
    }

    private func refreshFileTransferActive() {
        pumpSendQueue() // TLN-0026: every place a transfer ends comes through here
        fileTransferActive = fileTransfers.values.contains(where: { $0.active }) || !filePreparations.isEmpty
    }

    private func pruneTransferHistory() {
        let active = fileTransfers.values.filter { $0.active }
        let history = fileTransfers.values.filter { !$0.active }
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(maximumTransferHistory)
        fileTransfers = Dictionary(uniqueKeysWithValues: (active + Array(history)).map { ($0.id, $0) })
    }

    /// Dials every trusted, discovered device that has no session yet (lower deviceId dials).
    private static let trustUnreadableMessage = "Paired devices can't be read from the Keychain, so none can connect. It is retried automatically."

    /// Set while the consumers of the trusted set were skipped at launch because the trust state was unreadable.
    private var trustConsumersDeferred = false

    /// The cleanup and migrations that were skipped at launch, run once the trust state is readable. While
    /// locked no session authenticates, so no capability record or dismissal was created meanwhile and
    /// rebuilding from disk loses nothing; if a replica exists anyway the dismissals stay on disk untouched.
    private func runDeferredTrustConsumers() {
        guard trustConsumersDeferred, let trusted = registry.knownTrustedDeviceIDs else { return }
        trustConsumersDeferred = false
        settings.migratePreferredDevice(trustedDeviceIDs: trusted)
        linkCapabilities = LinkCapabilities(defaults: .standard, trustedDeviceIDs: trusted)
        if notificationDomain.replicas.isEmpty {
            notificationDomain = NotificationDomain(intents: dismissIntentStore.load(trustedDeviceIDs: trusted), now: Date())
        }
    }

    private func connectTrustedPeersIfNeeded() {
        // N4: while the trust state or the revocation record is unreadable no device is trusted and nothing is
        // written. Each discovery pass retries the read; the error stays visible until it succeeds.
        switch trustLifecycle.recoverTrustIfLocked() {
        case .notLocked, .recovered:
            break
        case .stillLocked:
            if failureMessage != Self.trustUnreadableMessage { failureMessage = Self.trustUnreadableMessage; refreshState() }
            return
        }
        recordReconnectDecisions(trigger: RetryTrigger.presence.rawValue)
        // C-06: a phone at a new address replaces a pending retry aimed at its old one and is dialled there now (one dial per
        // device still: TlsControlTransport skips a second one in flight). Review S-1: keyed by host (the Mac always dials the
        // fixed port), at most once per `newEndpointBypassWindow` per device, and counted as an attempt, so adverts that come and
        // go cannot replace the backoff or starve the rotation.
        let endpointsNow = registry.presence.mapValues { Set($0.endpoints.map(\.host)) }
        let fresh = newlyDiscoveredEndpoints(previous: discoveredEndpoints, current: endpointsNow)
        discoveredEndpoints = endpointsNow
        for (id, _) in fresh where reconnectWork[id] != nil && registry.trustedDeviceIDs.contains(id)
            && peers.connectedSession(for: id) == nil && !peers.isBusy(id)
            && newEndpointBypassAllowed(lastBypassAt: newEndpointBypassAt[id], now: Date()) {
            guard let endpoint = registry.presence[id]?.endpoints.first(where: { fresh[id]?.contains($0.host) == true }) else { continue }
            newEndpointBypassAt[id] = Date()
            reconnectAttempts[id, default: 0] += 1
            reconnectWork.removeValue(forKey: id)?.cancel()
            diagnostics.record(category: "reconnect", event: "retry_now", outcome: "new_endpoint", peer: id,
                               data: ["endpointKind": classifyEndpoint(endpoint.host)])
            dial(host: endpoint.host, port: endpoint.port, peerName: registry.presence[id]?.name ?? "\(ProductName.display) device",
                 expectedDeviceID: id, trigger: .presence)
        }
        let targets = ReconnectPlanner.discoveryDialTargets(
            localDeviceID: deviceID,
            trustedDeviceIDs: registry.trustedDeviceIDs,
            presence: registry.presence,
            endpointIndex: { [reconnectAttempts] in reconnectAttempts[$0, default: 0] },
            isBusy: { [peers, reconnectWork] in peers.isBusy($0) || reconnectWork[$0] != nil }
        )
        for target in targets {
            let name = registry.presence[target.deviceID]?.name ?? "\(ProductName.display) device"
            NSLog("RECONNECT discovery match peer=%@", String(target.deviceID.prefix(8)))
            dial(host: target.endpoint.host, port: target.endpoint.port, peerName: name, expectedDeviceID: target.deviceID, trigger: .presence)
        }
        armPeerDialsFallback()
    }

    /// The trusted peers whose ONLY reason not to be dialled now is `peer_dials` (discovered, with
    /// endpoints, no session, no attempt, no handshake, no backoff pending).
    private func peerDialsOnlyPeers() -> Set<String> {
        Set(registry.trustedDeviceIDs.filter { id in
            reconnectSkipReason(localDeviceID: deviceID, peerID: id, trusted: true, state: peers.state(of: id),
                                sessionBusy: peers.isBusy(id), backoffPending: reconnectWork[id] != nil,
                                presence: registry.presence[id]) == "peer_dials"
        })
    }

    /// PEER_DIALS FALLBACK (see `peerDialsFallbackGrace`): one grace timer per such peer; when it
    /// fires, the peer is re-checked and dialled once only if it is still in exactly that state.
    private func armPeerDialsFallback() {
        for peer in peerDialsFallback.arm(peerDialsOnlyPeers(), fire: { [weak self] peer in
            MainActor.assumeIsolated { self?.firePeerDialsFallback(peer) }
        }) {
            diagnostics.record(category: "reconnect", event: "fallback_armed", outcome: "peer_dials", peer: peer,
                               data: ["graceMs": Int64(peerDialsFallbackGrace * 1000)])
        }
    }

    private func firePeerDialsFallback(_ peer: String) {
        let reason = reconnectSkipReason(localDeviceID: deviceID, peerID: peer, trusted: registry.trustedDeviceIDs.contains(peer),
                                         state: peers.state(of: peer), sessionBusy: peers.isBusy(peer),
                                         backoffPending: reconnectWork[peer] != nil, presence: registry.presence[peer])
        guard reason == "peer_dials", let presence = registry.presence[peer], !presence.endpoints.isEmpty else {
            // Connected, handshaking, already retrying, no longer discovered or trusted: nothing to do.
            diagnostics.record(category: "reconnect", event: "fallback_skipped", outcome: reason ?? "dialled_normally", peer: peer)
            return
        }
        let endpoint = presence.endpoints[reconnectAttempts[peer, default: 0] % presence.endpoints.count]
        NSLog("RECONNECT peer_dials fallback: peer=%@ did not connect within %.0fs", String(peer.prefix(8)), peerDialsFallbackGrace)
        diagnostics.record(category: "reconnect", event: "fallback_dial", outcome: "peer_dials_grace_expired", peer: peer,
                           data: ["endpointKind": classifyEndpoint(endpoint.host)])
        dial(host: endpoint.host, port: endpoint.port, peerName: presence.name, expectedDeviceID: peer, trigger: .presence)
    }

    /// RECONNECT DIAGNOSTICS: why each trusted peer is (not) dialled by the discovery pass, recorded
    /// only when a peer's reason changes. Read-only - computed independently of the planner call.
    private func recordReconnectDecisions(trigger: String) {
        var reasons: [String: String?] = [:]
        for id in registry.trustedDeviceIDs {
            reasons[id] = .some(reconnectSkipReason(
                localDeviceID: deviceID, peerID: id, trusted: true, state: peers.state(of: id),
                sessionBusy: peers.isBusy(id), backoffPending: reconnectWork[id] != nil, presence: registry.presence[id]
            ))
        }
        for (peer, reason) in reconnectDecisions.changes(reasons) {
            diagnostics.record(category: "reconnect", event: "skipped", outcome: reason, peer: peer,
                               data: ["trigger": trigger, "reconnectAttempts": reconnectAttempts[peer, default: 0]])
        }
    }

    /// HOTSPOT: a paired phone says where its own hotspot is (an empty list: off). Kept for the reconnect candidates only.
    private func receiveHotspotAnnouncement(deviceID: String, plaintext: Data) {
        guard registry.trustedDeviceIDs.contains(deviceID), let addresses = parseHotspotAnnouncement(plaintext) else {
            diagnostics.record(category: "net", event: "hotspot_ignored", peer: deviceID)
            return
        }
        let changed = hotspotAddresses[deviceID] != (addresses.isEmpty ? nil : addresses)
        hotspotAddresses[deviceID] = addresses.isEmpty ? nil : addresses
        hotspotLinkLostAt[deviceID] = nil
        if changed { hotspotRefusals[deviceID] = nil }
        diagnostics.record(category: "net", event: "hotspot_received", outcome: addresses.isEmpty ? "off" : "on", peer: deviceID)
        // A new address is a new way in: try it now. The same one again (each new link resends it) keeps a pending retry.
        if !addresses.isEmpty { if changed { retryNow(deviceID) } else { retryIfIdle(deviceID) } }
    }

    /**
     * HOTSPOT: a retry right away, with the backoff reset and a pending retry replaced: a pending one was aimed before the new
     * address or network was known and would first dial the old one (up to ~75 s before the hotspot was tried). Still at most one
     * dial per device in flight (TlsControlTransport.dialing), so a flapping network gets one dial per device per change.
     */
    private func retryNow(_ deviceID: String) {
        guard peers.connectedSession(for: deviceID) == nil, !peers.isBusy(deviceID) else { return }
        reconnectWork.removeValue(forKey: deviceID)?.cancel()
        // A dial still aimed at the old address (the phone's old hostname) would hold the slot for up to 15 s (hardware 2026-12-26).
        // Only from inside the hotspot's subnet (elsewhere the dial in flight may be the right one), only a dial to another host
        // than the one preferred now, and at most once per `abandonDialWindow` (review L-1: a flapping announcement or network
        // must not drive the dial rate or end the hotspot dial itself).
        if inHotspotSubnet(deviceID), let inFlight = dialledHosts[deviceID], inFlight != reconnectTargets(deviceID).first?.host,
           abandonDialAllowed(lastAbandonAt: lastAbandonAt[deviceID], now: Date()),
           tlsControl?.abandonDial(deviceID: deviceID) == true {
            lastAbandonAt[deviceID] = Date()
        }
        reconnectAttempts[deviceID] = 0
        diagnostics.record(category: "reconnect", event: "retry_now", outcome: "hotspot", peer: deviceID)
        scheduleReconnect(deviceID)
    }

    /// A retry of a paired device that has no session, no dial and no retry pending; the backoff state is kept.
    private func retryIfIdle(_ deviceID: String) {
        guard peers.connectedSession(for: deviceID) == nil, reconnectWork[deviceID] == nil, !peers.isBusy(deviceID) else { return }
        scheduleReconnect(deviceID)
    }

    /// This Mac's IPv4 addresses on its up interfaces (HOTSPOT: a hotspot address is dialled only from its own subnet).
    private func localIPv4Addresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), (entry.ifa_flags & UInt32(IFF_UP)) != 0,
                  (entry.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            // A tunnel (VPN) subnet is not where a phone's hotspot is (review S-3).
            let name = String(cString: entry.ifa_name)
            if ["utun", "ipsec", "ppp", "gif", "stf"].contains(where: name.hasPrefix) { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result.append(String(cString: host))
            }
        }
        return result
    }

    /// The reconnect rotation of [deviceID] now: discovered endpoints (or the last one) and, from its own subnet, its hotspot.
    private func reconnectTargets(_ deviceID: String) -> [(host: String, port: Int)] {
        if let lost = hotspotLinkLostAt[deviceID], Date().timeIntervalSince(lost) > hotspotLinkGrace { // review S-3
            hotspotAddresses[deviceID] = nil
            hotspotLinkLostAt[deviceID] = nil
            diagnostics.record(category: "net", event: "hotspot_dropped", outcome: "link_gone", peer: deviceID)
        }
        let announced = hotspotAddresses[deviceID] ?? []
        return reconnectCandidates(discovered: registry.endpoints(for: deviceID).map { (host: $0.host, port: $0.port) },
                                   last: lastEndpoints[deviceID].map { (host: $0.host, port: $0.port) },
                                   announced: announced, localIPv4: announced.isEmpty ? [] : localIPv4Addresses(),
                                   port: Int(TlsControlTransport.port))
    }

    /// Whether this Mac is now in the /24 of an address [deviceID] announced.
    private func inHotspotSubnet(_ deviceID: String) -> Bool {
        guard let announced = hotspotAddresses[deviceID], !announced.isEmpty else { return false }
        let local = localIPv4Addresses()
        return announced.contains { address in local.contains { sameIPv4Subnet24($0, address) } }
    }

    /// A dial target that only the phone's announcement gave (not also discovery or the last endpoint): review F2 applies to it.
    private func isHotspotTarget(_ deviceID: String, _ host: String) -> Bool {
        hotspotAddresses[deviceID]?.contains(host) == true && lastEndpoints[deviceID]?.host != host
            && !registry.endpoints(for: deviceID).contains { $0.host == host }
    }

    /**
     * Audit C-07: this Mac woke or joined another network. Each connected session is asked for a sign of life and ends if none
     * comes within `sessionProbeTimeout` (it used to live on until the 30 s heartbeat, hardware 2026-12-26 after a switch to the
     * phone's hotspot); each paired phone without a session is dialled now instead of after the rest of its backoff (the attempt
     * count is kept, so the backoff still grows); the Bluetooth link is looked for now (C-13).
     */
    private func connectivityChanged(reason: String) {
        // A wake comes with one or more network changes (Ethernet + Wi-Fi, gateways [] then [x]): they are handled once,
        // a second later, so a burst gives one dial per device and one attempt, not one per event (QA RR1, review S-2).
        let first = pendingConnectivityReasons.isEmpty
        if !pendingConnectivityReasons.contains(reason) { pendingConnectivityReasons.append(reason) }
        guard first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + connectivityChangeSettle) { [weak self] in
            guard let self else { return }
            let reasons = self.pendingConnectivityReasons.joined(separator: "+")
            self.pendingConnectivityReasons = []
            self.handleConnectivityChange(reason: reasons)
        }
    }

    private func handleConnectivityChange(reason: String) {
        diagnostics.record(category: "net", event: "connectivity_changed", outcome: reason)
        bleCentral?.lookNow(reason: reason)
        for current in peers.identifiedSessions where peers.phase(of: current) == .connected {
            let askedAt = Date()
            current.send(PairingMessage(kind: "heartbeat.ping", sessionId: current.id, messageId: UUID().uuidString.lowercased()))
            DispatchQueue.main.asyncAfter(deadline: .now() + sessionProbeTimeout) { [weak self, weak current] in
                guard let self, let current, self.peers.phase(of: current) == .connected,
                      sessionProbeFailed(askedAt: askedAt, lastReceivedAt: current.lastReceivedAt) else { return }
                NSLog("CONNECTION lost: no answer after %@ peer=%@", reason, String(current.remoteDeviceID.prefix(8)))
                self.diagnostics.record(category: "heartbeat", event: "probe_failed", outcome: reason, peer: current.remoteDeviceID,
                                        session: sessionPseudonym(current.id))
                current.closeReason = .networkLost
                current.close()
            }
        }
        // A device with a dial in flight (e.g. the hotspot retryNow of the same network change) keeps it.
        for id in registry.trustedDeviceIDs where peers.connectedSession(for: id) == nil && !peers.isBusy(id) && dialledHosts[id] == nil {
            reconnectWork.removeValue(forKey: id)?.cancel()
            scheduleReconnect(id, soon: true)
        }
    }

    /// Per-device reconnect backoff. One device's retries never affect another device. `soon`: this attempt goes out now
    /// (with the jitter only), the attempt count still grows (C-07).
    private func scheduleReconnect(_ deviceID: String, soon: Bool = false) {
        guard connectionModes.mode(of: deviceID).usesWiFi else { return } // PROD-57: Bluetooth only / Disconnected
        let attempt = reconnectAttempts[deviceID, default: 0]
        // Retries rotate through a device's endpoints, so a stale advert cannot pin every attempt (HOTSPOT: and its hotspot).
        let candidates = reconnectTargets(deviceID)
        guard !candidates.isEmpty else {
            NSLog("RECONNECT skipped: no known endpoint for peer=%@", String(deviceID.prefix(8)))
            // Nothing else retries this peer until discovery sees it again.
            diagnostics.record(category: "reconnect", event: "stopped", outcome: "no_known_endpoint", peer: deviceID,
                               data: ["reconnectAttempts": attempt])
            return
        }
        // A `soon` attempt (a new network, a wake) takes the preferred candidate, the hotspot from its own subnet first: the
        // rotation would pick by the grown attempt count (hardware 2026-12-26: a second network-change burst replaced the
        // hotspot retry and dialled the old hostname, which hangs 15 s on the hotspot).
        let index = soon ? 0 : attempt
        let endpoint = candidates[index % candidates.count]
        let viaHotspot = isHotspotTarget(deviceID, endpoint.host)
        reconnectWork[deviceID]?.cancel()
        // Jitter is added here (not inside reconnectDelay, which stays a pure, tested function)
        // so two devices racing to reconnect at the same moment don't stay in lockstep and keep
        // colliding on every subsequent retry.
        let delay = (soon ? 0 : reconnectDelay(attempt: attempt)) + TimeInterval.random(in: 0..<1)
        reconnectAttempts[deviceID] = attempt + 1
        let name = registry.device(deviceID)?.name ?? lastEndpoints[deviceID]?.name ?? "\(ProductName.display) device"
        NSLog("RECONNECT scheduling attempt to peer=%@ kind=%@ in %.1fs", String(deviceID.prefix(8)), classifyEndpoint(endpoint.host), delay)   // audit S-5: no address in the log
        diagnostics.record(category: "reconnect", event: "scheduled", peer: deviceID, attempts: attempt,
                           data: ["delayMs": Int64(delay * 1000), "endpointKind": classifyEndpoint(endpoint.host), "hotspot": viaHotspot])
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reconnectWork[deviceID] = nil
            guard !self.peers.isBusy(deviceID), self.registry.trustedDeviceIDs.contains(deviceID) else {
                self.diagnostics.record(category: "reconnect", event: "skipped",
                                        outcome: self.peers.isBusy(deviceID) ? "session_exists" : "not_trusted", peer: deviceID,
                                        data: ["trigger": RetryTrigger.backoff.rawValue, "reconnectAttempts": attempt])
                return
            }
            // Picked again now: discovery or the announced hotspot may have changed while this waited.
            let current = self.reconnectTargets(deviceID)
            let target = current.isEmpty ? endpoint : current[index % current.count]
            NSLog("RECONNECT attempting peer=%@ kind=%@", String(deviceID.prefix(8)), classifyEndpoint(target.host))   // audit S-5: no address in the log
            self.diagnostics.record(category: "reconnect", event: "attempt", peer: deviceID, attempts: attempt)
            self.dial(host: target.host, port: target.port, peerName: name, expectedDeviceID: deviceID, trigger: .backoff,
                      fromHotspot: self.isHotspotTarget(deviceID, target.host))
        }
        reconnectWork[deviceID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - NOTIFICATION CLICK ACTIONS (see NotificationActionRouting.swift)

    private func handleNotificationClick(_ notificationID: String, deviceID: String, content: UNNotificationContent) {
        let identifier = remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: notificationID)
        // macOS removes a clicked notification from Notification Center without a dismiss callback;
        // it must never count towards an inferred Clear All.
        clearAllDetector.noteExplainedRemoval([identifier], at: Date())
        let phoneOpenToken = notificationCategories.category(withIdentifier: content.categoryIdentifier)?.actions
            .first(where: { $0.title == "Open" })?.identifier
        let context = NotificationClickContext(
            androidPackage: content.userInfo["androidPackage"] as? String,
            conversationID: content.userInfo["androidConversationId"] as? String,
            canOpenOnPhone: phoneOpenToken != nil && notificationCommandSession(for: deviceID) != nil
        )
        let decision = notificationActions.route(context)
        NSLog("PLUGIN notification click package=%@ decision=%@", context.androidPackage ?? "-", String(describing: decision))
        switch decision {
        case .doNothing:
            finishNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID, content: content, clear: false)
        case let .openOnPhone(clear):
            if let phoneOpenToken {
                performAndroidNotificationAction(notificationID, deviceID: deviceID, actionToken: phoneOpenToken, replyText: nil)
            }
            finishNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID, content: content, clear: clear)
        case .openApplication, .openURL:
            openNotificationClickTarget(decision) { [weak self] success, detail in
                NSLog("PLUGIN notification click open success=%@ detail=%@", String(success), detail)
                // A failed open never clears: the notification stays where it is.
                self?.finishNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID,
                                              content: content, clear: success && decision.clears)
            }
        case let .ask(clear):
            // TLN-0027: the choice is modal; opened from the run loop, not inside this main-actor job.
            MainRunLoop.perform { [weak self] in
                self?.askNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID, content: content,
                                           context: context, phoneOpenToken: phoneOpenToken, clear: clear)
            }
        }
    }

    /// The `ask` action: a small native choice, optionally remembered as a per-app rule.
    private func askNotificationClick(identifier: String, notificationID: String, deviceID: String, content: UNNotificationContent,
                                      context: NotificationClickContext, phoneOpenToken: String?, clear: Bool) {
        let package = context.androidPackage
        let appName = package.flatMap { notificationActions.seenApps[$0] } ?? content.title
        let alert = NSAlert()
        alert.messageText = "Open notification from \(appName)"
        alert.informativeText = "Choose what \(ProductName.display) should do with this notification. Rules can be changed in Settings → Notification click actions."
        alert.addButton(withTitle: "Choose Mac app…")
        if context.canOpenOnPhone { alert.addButton(withTitle: "Open on phone") }
        alert.addButton(withTitle: "Cancel")
        if package != nil {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Always do this for \(appName)"
        }
        NSApp.activate(ignoringOtherApps: true)
        // TLN-0005: the notch's panel sits above the menu bar and, open on the same screen, took the
        // alert's clicks (the keyboard still worked). The alert goes above it.
        alert.window.level = NotchLevels.aboveNotch
        let response = NotchModal.run { alert.runModal() }
        let remember = alert.suppressionButton?.state == .on
        let clearBehavior: NotificationClearBehavior = clear ? .clear : .keep
        switch response {
        case .alertFirstButtonReturn:
            guard let app = NotificationActionSettings.chooseMacApplication() else {
                return finishNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID, content: content, clear: false)
            }
            if remember, let package {
                notificationActions.upsert(NotificationActionRule(androidPackage: package, displayName: appName, action: .openNativeApp,
                                                                  macAppBundleIdentifier: app.bundleIdentifier, macAppName: app.name,
                                                                  url: nil, clearBehavior: clearBehavior))
            }
            let decision = NotificationClickDecision.openApplication(bundleIdentifier: app.bundleIdentifier, clear: clear)
            openNotificationClickTarget(decision) { [weak self] success, detail in
                NSLog("PLUGIN notification click open success=%@ detail=%@", String(success), detail)
                self?.finishNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID,
                                              content: content, clear: success && clear)
            }
        case .alertSecondButtonReturn where context.canOpenOnPhone:
            if remember, let package {
                notificationActions.upsert(NotificationActionRule(androidPackage: package, displayName: appName, action: .openOnPhone,
                                                                  macAppBundleIdentifier: nil, macAppName: nil, url: nil, clearBehavior: clearBehavior))
            }
            if let phoneOpenToken {
                performAndroidNotificationAction(notificationID, deviceID: deviceID, actionToken: phoneOpenToken, replyText: nil)
            }
            finishNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID, content: content, clear: clear)
        default:
            finishNotificationClick(identifier: identifier, notificationID: notificationID, deviceID: deviceID, content: content, clear: false)
        }
    }

    /// Clear = exactly what closing the notification does (a dismissal: hidden here, dismissed on the
    /// phone now or, while it cannot hear it, when it re-posts it - a DismissIntent).
    /// Keep = the notification stays on both: macOS drops a clicked notification from Notification
    /// Center, so Telun re-adds the same request silently (without the icon attachment, which
    /// macOS already consumed).
    private func finishNotificationClick(identifier: String, notificationID: String, deviceID: String,
                                         content: UNNotificationContent, clear: Bool) {
        let center = UNUserNotificationCenter.current()
        if clear {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            dismissRemoteNotifications([NotificationIdentity(deviceID: deviceID, notificationID: notificationID)])
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            center.getDeliveredNotifications { delivered in
                guard !delivered.contains(where: { $0.request.identifier == identifier }),
                      let copy = content.mutableCopy() as? UNMutableNotificationContent else { return }
                copy.attachments = []
                copy.sound = nil
                copy.interruptionLevel = .passive
                copy.userInfo["resync"] = true
                DispatchQueue.main.async {
                    self?.notificationPostedAt[identifier] = Date()
                    center.add(UNNotificationRequest(identifier: identifier, content: copy, trigger: nil)) { error in
                        NSLog("PLUGIN notification click keep: re-added error=%@", error.map { String(describing: $0) } ?? "none")
                    }
                }
            }
        }
    }

    // MARK: - MEDIA CONTINUITY PER PHONE (MD-10)

    /// The phone a `media.remote.*` message on `current` comes from, when it may show its player on
    /// this Mac (connected, Android -> Mac, its media capability and this Mac's grant for it).
    func mediaRemoteSender(_ current: Session) -> String? {
        guard let sender = peers.connectedDeviceID(of: current),
              applicability(of: .mediaRemote, with: sender, localIsSource: false) == .offered else { return nil }
        return sender
    }

    /// The session of the phone whose player is shown, while media may still flow with it.
    private func mediaRemoteSession(for deviceID: String) -> Session? {
        guard applicability(of: .mediaRemote, with: deviceID, localIsSource: false) == .offered else { return nil }
        return peers.connectedSession(for: deviceID)
    }

    // MARK: - NOTIFICATIONS PER PHONE (MD-9)

    /// The phone a notification message on `current` comes from, when it may mirror notifications
    /// to this Mac (connected, Android -> Mac, its capability and this Mac's grant for it).
    private func notificationSender(_ current: Session) -> String? {
        guard let sender = peers.connectedDeviceID(of: current),
              applicability(of: .notificationMirror, with: sender, localIsSource: false) == .offered else { return nil }
        return sender
    }

    /// Connected phones whose notifications this Mac shows, in connection order.
    private var notificationPhoneIDs: [String] {
        peers.connectedInOrder.map(\.deviceID).filter {
            applicability(of: .notificationMirror, with: $0, localIsSource: false) == .offered
        }
    }

    /// D3 (HW 2026-11-17): phones whose notifications this Mac shows over their BLE link alone.
    private var linkNotificationPhoneIDs: [String] {
        bleLinkedDeviceIDs.filter { offeredOverLink(.notifications, $0) }.sorted()
    }

    private var linkClearAllWork: DispatchWorkItem?

    /// D3: Clear All rides a notification phone's session heartbeat; with only BLE-linked notification
    /// phones it is checked on its own 10 s beat instead, which stops once none is left.
    private func scheduleLinkClearAllCheck() {
        guard linkClearAllWork == nil, !linkNotificationPhoneIDs.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.linkClearAllWork = nil
            guard !self.linkNotificationPhoneIDs.isEmpty else { return }
            if self.notificationPhoneIDs.isEmpty { self.checkNotificationClearAll() }
            self.scheduleLinkClearAllCheck()
        }
        linkClearAllWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    /// Dismiss / action / reply / Clear All go to the phone the notification came from - its own
    /// session, never the routed peer and never another device. Nil when it cannot take them now.
    private func notificationCommandSession(for deviceID: String) -> Session? {
        guard applicability(of: .notificationActions, with: deviceID, localIsSource: true) == .offered else { return nil }
        return peers.connectedSession(for: deviceID)
    }

    /// BLE CONTROL PLANE (D3, HW 2026-11-17): a dismissal reaches the phone over its session, else over
    /// its authenticated BLE link when it took notifications in its last session and this Mac grants them.
    private func notificationCommandReachable(_ deviceID: String) -> Bool {
        notificationCommandSession(for: deviceID) != nil || offeredOverLink(.notifications, deviceID)
    }

    // MARK: - TELUN NOTIFICATION++ macOS CLEAR ALL (see NotificationClearAllDetector.swift)

    private var clearAllDetector = NotificationClearAllDetector()
    /// Start of the current settling window: new session or notification-permission change. Posts
    /// extend it through notificationPostedAt.
    private var clearAllSettlingStartedAt = Date.distantPast
    private var clearAllNotificationsAuthorized: Bool?

    private func checkNotificationClearAll() {
        let forwardingAvailable = !notificationPhoneIDs.isEmpty || !linkNotificationPhoneIDs.isEmpty
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            // Turning Telun notifications off in System Settings also empties Notification Center;
            // that must never look like a user Clear All.
            let authorized = settings.authorizationStatus == .authorized && settings.notificationCenterSetting == .enabled
            center.getDeliveredNotifications { delivered in
                var entries: [String: ClearAllSnapshotEntry] = [:]
                for notification in delivered {
                    let userInfo = notification.request.content.userInfo
                    guard let itemDeviceID = userInfo["androidDeviceId"] as? String,
                          let notificationID = userInfo["androidNotificationId"] as? String else { continue }
                    entries[notification.request.identifier] = ClearAllSnapshotEntry(deviceID: itemDeviceID, notificationID: notificationID)
                }
                DispatchQueue.main.async {
                    self?.applyNotificationClearAll(entries, active: forwardingAvailable, authorized: authorized)
                }
            }
        }
    }

    private func applyNotificationClearAll(_ current: [String: ClearAllSnapshotEntry], active: Bool, authorized: Bool) {
        let now = Date()
        if clearAllNotificationsAuthorized != authorized {
            clearAllNotificationsAuthorized = authorized
            clearAllSettlingStartedAt = now
        }
        let lastPost = notificationPostedAt.values.max() ?? .distantPast
        let settling = now.timeIntervalSince(lastPost) < NotificationClearAllDetector.settlingInterval ||
            now.timeIntervalSince(clearAllSettlingStartedAt) < NotificationClearAllDetector.settlingInterval
        let previous = clearAllDetector.snapshot.count
        let action = clearAllDetector.observe(current: current, active: active && authorized, settling: settling, now: now)
        switch action {
        case .inactive, .settling, .update:
            break
        case .zeroPending:
            NSLog("PLUGIN notification clear_all zero_pending previous=%d", previous)
        case .explained:
            NSLog("PLUGIN notification clear_all explained_by_telun previous=%d", previous)
        case .dismissMany(let entries):
            // MD-9: each phone gets exactly its own notifications (the domain splits them); a phone that
            // cannot hear it now keeps its part as DismissIntents (transition 7).
            let byDevice = notificationDismissManyByDevice(entries)
            NSLog("PLUGIN notification clear_all detected previous=%d dismissing=%d devices=%d", previous, entries.count, byDevice.count)
            let identities = entries.sorted().map { NotificationIdentity(deviceID: $0.deviceID, notificationID: $0.notificationID) }
            applyNotificationEvent(.clearAll(identities, reachable: notificationReachableDevices(identities)))
        }
    }

    private func sendNotificationDismissMany(_ notificationIDs: [String], deviceID: String) {
        guard !notificationIDs.isEmpty, notificationCommandReachable(deviceID) else {
            NSLog("PLUGIN notification clear_all dropped: phone not available")
            return
        }
        // The session, else the phone's BLE link (D3): every part fits one BLE message.
        for plaintext in notificationDismissManyPayloads(notificationIDs) {
            send(to: deviceID, kind: "notifications.dismissMany", payload: plaintext, deliveryClass: .smallControl)
        }
        diagnostics.record(category: "notification", event: "dismiss_many_sent")
    }

    /// Per-session heartbeat; a timeout ends only this session.
    private func scheduleHeartbeat(for current: Session) {
        current.heartbeatWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.peers.phase(of: current) == .connected else { return }
            let sinceLastReceived = Date().timeIntervalSince(current.lastReceivedAt)
            if heartbeatExpired(supported: current.heartbeatSupported, lastReceivedAt: current.lastReceivedAt) {
                NSLog("CONNECTION lost: heartbeat timed out (sinceLastReceived=%.1fs) peer=%@", sinceLastReceived, String(current.remoteDeviceID.prefix(8)))
                self.diagnostics.record(category: "heartbeat", event: "timeout", peer: current.remoteDeviceID, attempt: current.shadowAttempt,
                                        session: sessionPseudonym(current.id), data: [
                                            "sinceLastReceivedMs": Int64(sinceLastReceived * 1000),
                                            "heartbeatSupported": current.heartbeatSupported,
                                        ].merging(AppStateSnapshot.facts()) { a, _ in a })
                current.closeReason = .heartbeat
                current.close()
                return
            }
            current.send(PairingMessage(
                kind: "heartbeat.ping",
                sessionId: current.id,
                messageId: UUID().uuidString.lowercased()
            ))
            self.publishLocalBattery(to: current.remoteDeviceID) // MD-4c: every peer's own heartbeat
            if current === self.activeSession {
                self.mediaController.refresh()
            }
            // Piggybacks on the existing heartbeat, no new timer. MD-9: one notification phone's
            // heartbeat drives it, whatever this Mac routes to.
            let notificationPhones = self.notificationPhoneIDs
            if notificationPhones.isEmpty && self.linkNotificationPhoneIDs.isEmpty {
                self.clearAllDetector.reset() // nothing mirrored here: nothing to infer a Clear All from
            } else if notificationPhones.first == self.peers.connectedDeviceID(of: current) {
                self.checkNotificationClearAll()
            }
            self.scheduleHeartbeat(for: current)
        }
        current.heartbeatWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    /// The Notification Center projection of one replica (`.show`). [alert]: the domain's I9 decision.
    private func postNotification(_ payload: RemoteNotificationPayload, deviceID: String, alert: Bool) {
        if payload.callType == nil {
            notificationActions.observe(androidPackage: payload.packageName, displayName: payload.applicationName)
        }
        let identifier = remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: payload.notificationId)
        let now = Date()
        notificationPostedAt = notificationPostedAt.filter { now.timeIntervalSince($0.value) < 120 }
        notificationPostedAt[identifier] = now
        // A new message that alerts (not a silent update, a resync, or a call) is also a notch moment.
        if alert && payload.callType == nil {
            notificationArrival = NotificationArrival(count: (notificationArrival?.count ?? 0) + 1,
                                                      appName: payload.applicationName, sender: payload.title)
        }
        // User decision 2026-11-20: with the notch on, the notch tells you everything and nothing goes
        // to Notification Center (the moment above, history if it is on). Calls ring in the notch.
        // Nothing already delivered is removed here: that would read as a Clear All and dismiss the
        // phone's notifications.
        if notchShowsMoments { return }
        let content = NotificationCenterContent.make(payload, deviceID: deviceID, alert: alert,
                                                     category: notificationCategories.identifier(for: payload, deviceID: deviceID))
        if let attachment = NotificationCenterContent.iconAttachment(for: payload) { content.attachments = [attachment] }
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        let attachmentFile = content.attachments.first?.url
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                // On success the system has moved the copy; on failure it is ours to clean up.
                if let attachmentFile { try? FileManager.default.removeItem(at: attachmentFile) }
                NSLog("PLUGIN notification delivery failed package=%@ error=%@", payload.packageName, String(describing: error))
            } else {
                NSLog("PLUGIN notification received package=%@", payload.packageName)
            }
        }
    }

    // performRemoteCallAction / hideCallOverlay / updateRemoteCall are defined in Calls.swift.

    func clearNotificationHistory() {
        notificationHistoryStore.clear()
        notificationHistory = []
    }

    // MARK: - REMOTE NOTIFICATION DOMAIN ADAPTER (plan spec remote-notification-model.md)

    /// The one way mirrored-notification state changes on this Mac: the domain decides, then its effects
    /// are carried out on the projections (Notification Center, notch stack, call card) and the phone.
    /// [payload]: the post being applied, so Notification Center gets its icon and actions.
    private func applyNotificationEvent(_ event: NotificationDomainEvent, payload: RemoteNotificationPayload? = nil) {
        let effects = notificationDomain.apply(event, now: Date())
        for effect in effects {
            switch effect {
            case .show(let identity, let alert):
                showRemoteNotification(identity, alert: alert, payload: payload)
            case .hide(let identity):
                hideRemoteNotification(identity)
            case .missed(let identity):
                if let content = notificationDomain.replicas[identity]?.content {
                    noteMissedNotification(app: content.applicationName, sender: content.title)
                }
            case .sendDismiss(let deviceID, let notificationIDs, let bulk):
                if bulk {
                    sendNotificationDismissMany(notificationIDs, deviceID: deviceID)
                } else {
                    notificationIDs.forEach { dismissAndroidNotification($0, deviceID: deviceID) }
                }
            case .discard(let identity):
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [
                    remoteNotificationRequestIdentifier(deviceID: identity.deviceID, notificationID: identity.notificationID),
                ])
            case .intentsChanged(let deviceIDs):
                for deviceID in deviceIDs { dismissIntentStore.save(notificationDomain.intents(of: deviceID), for: deviceID) }
            case .intentsDropped(let deviceID, let reason, let count):
                // Count only (I10): never ids or content.
                diagnostics.record(category: "notification", event: "dismiss_intent_dropped", outcome: reason.rawValue,
                                   peer: deviceID, data: ["count": count])
            }
        }
        let stack = NotificationStack(projecting: notificationDomain)
        if stack != notificationStack { notificationStack = stack }
    }

    /// `notifications.post` over the session or the link (one validation, RemoteNotificationPayload.parse).
    private func receiveRemoteNotificationPost(_ payload: RemoteNotificationPayload, deviceID: String) {
        let identity = NotificationIdentity(deviceID: deviceID, notificationID: payload.notificationId)
        let actions = (payload.actions ?? [])
            .filter { $0.actionToken.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }
            .map { RemoteNotificationAction(token: $0.actionToken, title: $0.title, allowsReply: $0.allowsReply) }
        applyNotificationEvent(.post(NotificationPost(
            identity: identity,
            kind: payload.callType == nil ? .message : .call,
            content: RemoteNotificationContent(
                packageName: String(payload.packageName.prefix(256)),
                applicationName: String(payload.applicationName.prefix(128)),
                title: String(payload.title.prefix(1_024)),
                text: String(payload.text.prefix(8_192)),
                conversationID: payload.conversationId
            ),
            revision: payload.timestamp,
            actions: actions,
            hasSound: payload.hasSound ?? true,
            resync: payload.resync == true,
            missed: payload.missed == true,
            reachable: notificationCommandReachable(deviceID)
        )), payload: payload)
        // Covered by a DismissIntent: dismissed on the phone, shown nowhere (transition 1b).
        guard notificationDomain.isVisible(identity) else { return }
        recordNotificationHistory(payload, deviceID: deviceID)
        updateRemoteCall(payload, deviceID: deviceID) // the call card: a call's own projection (Calls.swift)
    }

    /// The user closed these here (Notification Center, a click with Clear, the notch): transitions 4 and 5.
    func dismissRemoteNotifications(_ identities: [NotificationIdentity]) {
        let reachable = notificationReachableDevices(identities)
        for deviceID in Set(identities.map(\.deviceID)).subtracting(reachable).sorted() {
            diagnostics.record(category: "notification", event: "dismiss_queued", peer: deviceID)
        }
        applyNotificationEvent(.dismiss(identities, reachable: reachable))
    }

    private func notificationReachableDevices(_ identities: [NotificationIdentity]) -> Set<String> {
        Set(identities.map(\.deviceID)).filter(notificationCommandReachable)
    }

    /// `.show`: Notification Center gets the post itself; anything else (an intent ended) is rebuilt
    /// from the replica, silently and without the icon. The notch stack is rebuilt by the caller.
    private func showRemoteNotification(_ identity: NotificationIdentity, alert: Bool, payload: RemoteNotificationPayload?) {
        guard let replica = notificationDomain.replicas[identity] else { return }
        if let payload, payload.notificationId == identity.notificationID {
            if shouldUseSystemNotification(callType: payload.callType) { postNotification(payload, deviceID: identity.deviceID, alert: alert) }
            return
        }
        guard replica.kind == .message else { return }
        let content = replica.content
        postNotification(RemoteNotificationPayload(
            packageName: content.packageName, applicationName: content.applicationName, notificationId: identity.notificationID,
            title: content.title, text: content.text, timestamp: replica.revision ?? 0,
            actions: replica.actions.map { RemoteNotificationActionPayload(actionToken: $0.token, title: $0.title, allowsReply: $0.allowsReply) },
            applicationIcon: nil, callType: nil, hasSound: false, availableAudioRoutes: nil, bluetoothRouteName: nil,
            resync: true, missed: nil, conversationId: content.conversationID
        ), deviceID: identity.deviceID, alert: false)
    }

    /// Transition 11: Notification Center leftovers of the phones this Mac may mirror become
    /// Unverified replicas (once, at launch); the others leave Notification Center.
    private func adoptDeliveredNotifications() {
        UNUserNotificationCenter.current().getDeliveredNotifications { [weak self] delivered in
            let items: [AdoptedNotification] = delivered.compactMap { notification in
                let content = notification.request.content
                let info = content.userInfo
                guard let deviceID = info["androidDeviceId"] as? String,
                      let notificationID = info["androidNotificationId"] as? String,
                      notification.request.identifier == remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: notificationID)
                else { return nil }
                return AdoptedNotification(
                    identity: NotificationIdentity(deviceID: deviceID, notificationID: notificationID),
                    kind: info["androidKind"] as? String == "call" ? .call : .message,
                    content: RemoteNotificationContent(
                        packageName: info["androidPackage"] as? String ?? "",
                        applicationName: content.title, title: content.subtitle, text: content.body,
                        conversationID: info["androidConversationId"] as? String
                    )
                )
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let allowed = self.registry.trustedDeviceIDs.filter {
                    self.settings.isEnabled(.notifications, for: $0) && self.linkCapabilities.has($0, TelunFeature.notifications.rawValue)
                }
                self.applyNotificationEvent(.adopt(items, allowed: allowed))
                NSLog("PLUGIN notification adopted at launch delivered=%d", items.count)
            }
        }
    }

    /// A reconciliation re-posts everything at once; the missed ones are said once, when it settles.
    private func noteMissedNotification(app: String, sender: String) {
        missedBurst.append((app: app, sender: sender))
        missedBurstWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let missed = self.missedBurst
            self.missedBurst = []
            guard let moment = missedNotificationMoment(missed) else { return }
            NSLog("PLUGIN notification missed while offline count=%d", missed.count)
            self.notificationArrival = NotificationArrival(count: (self.notificationArrival?.count ?? 0) + 1,
                                                           appName: moment.app, sender: moment.sender)
        }
        missedBurstWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// PROD-10 notch stack: Dismiss here also clears it on the phone (one message or a whole group).
    /// TLN-0017: one dismiss each - the user's own dismiss, never the inferred Clear All
    /// (notifications.dismissMany); a phone that cannot hear it now gets it when it re-posts them.
    func dismissPhoneNotifications(_ items: [PhoneNotification]) {
        dismissRemoteNotifications(items.map { NotificationIdentity(deviceID: $0.deviceID, notificationID: $0.notificationID) })
    }

    /// A click on a message in the notch stack: what a click in Notification Center does (HW
    /// 2026-11-24) - the app's rule in Settings ▸ Notification click actions (a Mac app, a URL, the
    /// phone, ask), with the same "clear" behaviour.
    func clickPhoneNotification(_ item: PhoneNotification) {
        let content = UNMutableNotificationContent()
        content.title = item.applicationName
        var info: [String: Any] = ["androidPackage": item.packageName]
        if let conversation = item.conversationID, !conversation.isEmpty { info["androidConversationId"] = conversation }
        content.userInfo = info
        let context = NotificationClickContext(
            androidPackage: item.packageName,
            conversationID: item.conversationID,
            canOpenOnPhone: item.openToken != nil && notificationCommandSession(for: item.deviceID) != nil
        )
        let decision = notificationActions.route(context)
        NSLog("PLUGIN notch click package=%@ decision=%@", item.packageName, String(describing: decision))
        switch decision {
        case .doNothing:
            return
        case let .openOnPhone(clear):
            openPhoneNotification(item)
            if clear { dismissPhoneNotifications([item]) }
        case .openApplication, .openURL:
            openNotificationClickTarget(decision) { [weak self] success, detail in
                NSLog("PLUGIN notch click open success=%@ detail=%@", String(success), detail)
                if success && decision.clears { self?.dismissPhoneNotifications([item]) }
            }
        case let .ask(clear):
            // HW 2026-11-25: run inside the notch's click (a non-activating panel), the alert took the
            // keyboard but never a mouse click. It opens once the click is over, with Telun active
            // (TLN-0027: from the run loop, so sessions keep running while it is open).
            MainRunLoop.perform { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                self?.askNotificationClick(identifier: item.id, notificationID: item.notificationID, deviceID: item.deviceID,
                                           content: content, context: context, phoneOpenToken: item.openToken, clear: clear)
            }
        }
    }

    func openPhoneNotification(_ item: PhoneNotification) {
        guard let token = item.openToken else { return }
        performAndroidNotificationAction(item.notificationID, deviceID: item.deviceID, actionToken: token, replyText: nil)
    }

    func replyToPhoneNotification(_ item: PhoneNotification, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = item.replyToken, !text.isEmpty else { return }
        performAndroidNotificationAction(item.notificationID, deviceID: item.deviceID, actionToken: token, replyText: text)
    }

    private func recordNotificationHistory(_ payload: RemoteNotificationPayload, deviceID: String) {
        guard settings.notificationHistoryEnabled else { return }
        let item = NotificationHistoryItem(
            id: remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: payload.notificationId),
            packageName: String(payload.packageName.prefix(256)),
            applicationName: String(payload.applicationName.prefix(128)),
            title: String(payload.title.prefix(1_024)),
            text: String(payload.text.prefix(8_192)),
            receivedAt: Date(),
            deviceId: deviceID
        )
        notificationHistory = notificationHistoryStore.record(item, in: notificationHistory)
    }

    private func dismissAndroidNotification(_ notificationID: String, deviceID: String) {
        guard notificationCommandReachable(deviceID),
              let plaintext = PhoneNotificationCommands.dismiss(notificationID) else { return }
        // The session, else the phone's BLE link (D3).
        if send(to: deviceID, kind: "notifications.dismiss", payload: plaintext, deliveryClass: .smallControl) {
            diagnostics.record(category: "notification", event: "dismiss_sent")
        }
    }

    // Called from performRemoteCallAction in Calls.swift, hence not `private`.
    func performAndroidNotificationAction(
        _ notificationID: String,
        deviceID: String,
        actionToken: String,
        replyText: String?,
        route: String? = nil
    ) {
        // BLE CONTROL PLANE: a call's own action (answer / decline / hang up) goes through PeerDelivery -
        // the session, else the phone's BLE link. Any other action and every reply stay on the session.
        guard let plaintext = PhoneNotificationCommands.action(notificationID: notificationID, actionToken: actionToken,
                                                              replyText: replyText, route: route) else { return }
        if replyText == nil, let call = remoteCall, call.notificationID == notificationID, call.deviceID == deviceID {
            if send(to: deviceID, kind: "notifications.action", payload: plaintext, deliveryClass: .smallControl) {
                diagnostics.record(category: "notification", event: "action_sent")
            }
            return
        }
        guard let current = notificationCommandSession(for: deviceID),
              let message = featureMessage("notifications.action", payload: plaintext, in: current) else { return }
        current.send(message)
        diagnostics.record(category: "notification", event: replyText == nil ? "action_sent" : "reply_sent")
    }

    /// `.hide`: the replica left the domain or was dismissed - out of Notification Center, and its call
    /// card ends. The notch stack is rebuilt by applyNotificationEvent.
    private func hideRemoteNotification(_ identity: NotificationIdentity) {
        if let call = remoteCall, call.notificationID == identity.notificationID, call.deviceID == identity.deviceID {
            scheduleRemoteCallFinish(call)
        }
        let identifier = remoteNotificationRequestIdentifier(deviceID: identity.deviceID, notificationID: identity.notificationID)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        clearAllDetector.noteExplainedRemoval([identifier], at: Date()) // Telun-initiated, not a user Clear All
    }

    /// `notifications.remove` over the session or the link: transition 3.
    private func receiveRemoteNotificationRemoval(_ notificationID: String, deviceID: String) {
        applyNotificationEvent(.remove(NotificationIdentity(deviceID: deviceID, notificationID: notificationID)))
        diagnostics.record(category: "notification", event: "removed_remotely")
    }

    /// The Notification Center projection catches up with the domain (I8): whatever it still has of the
    /// selected phones that the domain does not show goes. Decided on the main actor, after the domain.
    private func clearDeliveredRemoteNotifications(reason: String, forDevice isAffected: @escaping @MainActor (String) -> Bool) {
        removeDeliveredRemoteNotifications(reason: reason) { [weak self] delivered in
            delivered.compactMap { item in
                guard let self, let deviceID = item.androidDeviceID, let notificationID = item.androidNotificationID,
                      isAffected(deviceID),
                      !self.notificationDomain.isVisible(NotificationIdentity(deviceID: deviceID, notificationID: notificationID))
                else { return nil }
                return item.requestIdentifier
            }
        }
    }

    /// Reads Notification Center's delivered list, lets [select] choose request identifiers to
    /// remove (on the main actor), and removes exactly those. Non-Telun notifications carry no
    /// Android userInfo and are never selected by the callers' pure selectors.
    private func removeDeliveredRemoteNotifications(
        reason: String,
        select: @escaping @MainActor ([DeliveredRemoteNotification]) -> [String]
    ) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let items = delivered.map { notification in
                DeliveredRemoteNotification(
                    requestIdentifier: notification.request.identifier,
                    androidDeviceID: notification.request.content.userInfo["androidDeviceId"] as? String,
                    androidNotificationID: notification.request.content.userInfo["androidNotificationId"] as? String
                )
            }
            DispatchQueue.main.async {
                let identifiers = select(items)
                if !identifiers.isEmpty {
                    center.removeDeliveredNotifications(withIdentifiers: identifiers)
                    self.clearAllDetector.noteExplainedRemoval(identifiers, at: Date()) // Telun-initiated, not a user Clear All
                }
                NSLog("PLUGIN notification reconcile reason=%@ delivered=%d removed=%d", reason, items.count, identifiers.count)
            }
        }
    }

    /// Transition 14 (mirroringRevoked): notification forwarding is off for the selected devices (here,
    /// on the phone, or globally) - their replicas, dismissals and projections all go.
    private func removeAllRemoteNotifications(reason: String, forDevice isAffected: @escaping @MainActor (String) -> Bool) {
        for deviceID in notificationDomain.deviceIDs.filter(isAffected).sorted() {
            applyNotificationEvent(.mirroringRevoked(deviceID: deviceID))
        }
        if let call = remoteCall, call.source == .notification, isAffected(call.deviceID) {
            hideRemoteNotification(NotificationIdentity(deviceID: call.deviceID, notificationID: call.notificationID))
        }
        clearDeliveredRemoteNotifications(reason: reason, forDevice: isAffected)
    }

    // clearRemoteCall / callOverlayIdentity are defined in Calls.swift.

}

final class Session {
    let connection: NWConnection
    // Used by VideoChannelController to dial the dedicated video/input socket to the same peer this
    // control session is already talking to.
    var remoteHost: String?
    var peerName: String
    var remoteDeviceID = ""
    var remoteIdentityKey: String?
    var initiatedLocally = false
    var id = ""
    var lastReceivedAt = Date()
    var heartbeatSupported = false
    /// CONNECTIVITY DIAGNOSTICS V1: why this session ended (set where the cause is known), the
    /// transport's last error and whether the TCP connection ever became ready.
    var closeReason: LinkReason?
    var lastError: NWError?
    var transportReady = false
    /// R3a shadow policy: the first post-authentication message was seen / the pinned key differed.
    var shadowActiveReported = false
    var shadowIdentityMismatch = false
    /// R3a attempt journal: the outgoing attempt that opened this session (nil for inbound).
    var shadowAttempt: Int?
    /// PERSISTENT DIAGNOSTICS V1: session age and the features already verified as resynced.
    let createdAt = Date()
    /// The last NWConnection state seen (diagnostics only: where a connect attempt stopped).
    var lastTransportState = "setup"
    var resyncVerified: Set<String> = []
    // Per-session lifecycle (multi-device Core): each device's session owns its own timers.
    var heartbeatWork: DispatchWorkItem?
    var timeoutWork: DispatchWorkItem?
    /// The device an outgoing dial targets (discovery hint) until the peer identifies itself.
    var expectedDeviceID: String?
    var unconsumedFeatureMessages = 0
    var onMessage: ((PairingMessage) -> Void)?
    var onFailure: (() -> Void)?
    private var buffer = Data()
    private var seenMessageIDs = Set<String>()
    var quickSequence = QuickRequestSequence()
    var invalidMessages = InvalidMessageBudget()

    /// The authenticated TLS session that carries this session's lines (the only transport since TLS step 5). `connection` is
    /// the TLS connection underneath, kept for path diagnostics only: nothing is written to it directly (the registry's use
    /// gate sits in `tls.send`).
    let tls: TlsSession

    init(connection: NWConnection, peerName: String, tls: TlsSession) {
        self.connection = connection
        self.peerName = peerName
        self.tls = tls
    }

    /// TLS-30: this Mac is forgetting the device; only `trust.forgotten` goes out, and nothing received is handled.
    var revoking = false

    func send(_ message: PairingMessage) {
        guard !revoking || message.kind == "trust.forgotten" else { return }
        guard let encoded = try? JSONEncoder().encode(message) else { return }
        if !tls.send(encoded + Data([0x0A])) { NSLog("TRANSPORT tls send refused kind=%@", message.kind) }
    }

    func sendAndWait(_ message: PairingMessage) -> Bool {
        guard !revoking || message.kind == "trust.forgotten" else { return false }
        guard let encoded = try? JSONEncoder().encode(message) else { return false }
        // The send is accepted (or refused by the use gate) synchronously; flow control stays with the file acks.
        return tls.send(encoded + Data([0x0A]))
    }

    func receive() {
        // Pushed by the registry (in order, on the main thread) only while the session passes the use gate.
        tls.setReceiver { [weak self] data, _ in MainThreadConfinement.perform { self?.ingest(data, complete: false, error: nil) } }
    }

    /// One received chunk: whole lines are decoded and handed on in order. False once the session stopped reading.
    @discardableResult
    private func ingest(_ data: Data?, complete: Bool, error: NWError?) -> Bool {
        if let data { self.buffer.append(data) }
        while let newline = self.buffer.firstIndex(of: 0x0A) {
            let line = self.buffer[..<newline]
            self.buffer.removeSubrange(...newline)
            do {
                let message = try decodeProtocolMessage(Data(line))
                self.lastReceivedAt = Date()
                self.onMessage?(message)
                // A broken line closes the session: drop whatever else was buffered.
                if self.isClosed { return false }
            } catch {
                NSLog("TRANSPORT invalid message error=%@", String(describing: error))
                if self.closeReason == nil { self.closeReason = .protocolError }
                self.close()
                self.onFailure?()
                return false
            }
        }
        guard self.buffer.count <= maximumProtocolFrameBytes else {
            NSLog("TRANSPORT protocol frame exceeded size limit")
            if self.closeReason == nil { self.closeReason = .protocolError }
            self.close()
            self.onFailure?()
            return false
        }
        if let error { self.lastError = error }
        if complete || error != nil { self.onFailure?(); return false }
        return true
    }

    /// Set once the session is closed; the receive loop stops handing it buffered lines.
    private(set) var isClosed = false

    func close() {
        isClosed = true
        tls.close()
    }

    func acceptMessageID(_ id: String) -> Bool {
        guard seenMessageIDs.insert(id).inserted else { return false }
        if seenMessageIDs.count > 256 { seenMessageIDs.remove(seenMessageIDs.first!) }
        return true
    }
}

struct PairingMessage: Codable {
    let kind: String
    let sessionId: String
    var deviceId: String? = nil
    var deviceName: String? = nil
    var messageId: String? = nil
    var transferId: String? = nil
    var sequence: Int64? = nil
    var status: String? = nil
    /// The feature payload, base64, carried as is: the TLS session protects it (the V1 per-message AES-GCM is gone, TLS step 5).
    var payload: String? = nil
}

enum PairingError: Error { case invalidMessage, cancelled }

/// An outgoing feature payload as a message: carried as is (TLS protects it).
func plainFeatureMessage(_ kind: String, payload: Data, sessionID: String, messageID: String = UUID().uuidString.lowercased(),
                         transferID: String? = nil, sequence: Int64? = nil) -> PairingMessage {
    PairingMessage(kind: kind, sessionId: sessionID, messageId: messageID, transferId: transferID, sequence: sequence,
                   payload: payload.base64EncodedString())
}

/// The payload of a received message; nil without a valid `payload`.
func openPlainPayload(_ message: PairingMessage) -> Data? {
    message.payload.flatMap { Data(base64Encoded: $0) }
}

/// The message for `session`, also off the main actor.
private func featureMessage(_ kind: String, payload: Data, for session: Session, transferID: String? = nil,
                            sequence: Int64? = nil) -> PairingMessage? {
    plainFeatureMessage(kind, payload: payload, sessionID: session.id, transferID: transferID, sequence: sequence)
}

/// This Mac's long-term identity key. R1: the identity must never silently change because of a
/// Keychain error - only a confirmed "nothing stored yet" (errSecItemNotFound for BOTH stores)
/// creates a key. Any other failure leaves the identity unavailable (nothing is signed or presented)
/// until a later reload succeeds, so peers never see a new key for this deviceId.
///
/// Two stores, never migrated into each other (an existing identity keeps its public key, so every
/// pin stays valid):
/// - `p256-signing-v1`: the software key every identity before hardware-backed keys has.
/// - `p256-secure-enclave-v1`: a Secure Enclave reference (SecureEnclaveIdentityKey), created for a
///   first identity on a Mac that has a Secure Enclave.
/// A Mac without a Secure Enclave creates a software key and reports `protection == .software`.
/// A Mac that has one but fails to create a key stays unavailable: it never falls back silently.
/// Both stores present is a conflict: neither key is used and neither is deleted.
final class MacIdentity {
    enum Status: Equatable {
        case available
        /// Keychain could not be read (locked, interaction not allowed, I/O, ...). Retried later.
        case unavailable(OSStatus)
        /// A key is stored but cannot be decoded. Never overwritten automatically.
        case unreadable
        /// Both a software key and a Secure Enclave reference are stored (e.g. an older build created
        /// a software key after the enclave one). Which one peers pin is unknown, so neither is used.
        case conflict
        /// Nothing is stored, but this Mac already had an identity (its deviceId exists): the key was
        /// lost. A new one is not created silently; that is the user's explicit Reset Identity.
        case lost
    }

    /// Why this Mac's own identity cannot continue. Derived only from this Mac's Keychain, never from
    /// anything a peer sends; only these states allow Reset Identity.
    var recoveryReason: Status? {
        switch status {
        case .lost, .unreadable, .conflict: return status
        case .available, .unavailable: return nil
        }
    }

    /// The Keychain operations identity needs, injectable for tests.
    struct KeychainAccess {
        let copy: (_ account: String) -> (OSStatus, Data?)
        let add: (_ account: String, Data) -> OSStatus
        /// Only Reset Identity deletes, and only in a recovery state.
        var delete: (_ account: String) -> OSStatus = { _ in errSecUnimplemented }

        static func system(service: String) -> KeychainAccess {
            KeychainAccess(
                copy: { account in
                    var query = baseQuery(service: service, account: account)
                    query[kSecReturnData as String] = true
                    query[kSecMatchLimit as String] = kSecMatchLimitOne
                    var item: CFTypeRef?
                    let status = SecItemCopyMatching(query as CFDictionary, &item)
                    return (status, item as? Data)
                },
                add: { account, data in
                    var item = baseQuery(service: service, account: account)
                    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                    item[kSecValueData as String] = data
                    return SecItemAdd(item as CFDictionary, nil)
                },
                delete: { account in SecItemDelete(baseQuery(service: service, account: account) as CFDictionary) }
            )
        }
    }

    /// The Secure Enclave operations identity needs, injectable for tests.
    struct EnclaveAccess {
        let isAvailable: () -> Bool
        let generate: () throws -> SecureEnclaveIdentityKey
        let load: (Data) throws -> SecureEnclaveIdentityKey

        static let system = EnclaveAccess(
            isAvailable: { SecureEnclaveIdentityKey.isAvailable },
            generate: { try SecureEnclaveIdentityKey.generate() },
            load: { try SecureEnclaveIdentityKey(storedRepresentation: $0) }
        )
    }

    static let defaultService = "dev.telun.identity"
    static let defaultAccount = "p256-signing-v1"
    static let enclaveAccount = "p256-secure-enclave-v1"

    private let keychain: KeychainAccess
    private let enclave: EnclaveAccess
    /// True only when this Mac has no deviceId yet: then an empty Keychain is a first launch.
    private let firstInstall: Bool
    private var key: TelunIdentityKey?
    private(set) var status: Status = .unavailable(errSecNotAvailable)

    convenience init(service: String = MacIdentity.defaultService, firstInstall: Bool = true) {
        self.init(keychain: .system(service: service), firstInstall: firstInstall)
    }

    init(keychain: KeychainAccess, enclave: EnclaveAccess = .system, firstInstall: Bool = true) {
        self.keychain = keychain
        self.enclave = enclave
        self.firstInstall = firstInstall
        load()
    }

    var isAvailable: Bool { status == .available }

    /// How the loaded key is protected, or nil while the identity is unavailable.
    var protection: IdentityProtection? { key?.protection }

    /// Base64 X9.63 public key, or nil while the identity is unavailable.
    var publicKey: String? { key?.publicKey.base64EncodedString() }

    /// DER ECDSA signature, or nil while the identity is unavailable.
    func sign(_ data: Data) -> String? {
        guard let key else { return nil }
        return try? key.signature(for: data).base64EncodedString()
    }

    /// One non-interactive signing attempt for tls.auth: never shows a dialog, never retries, never creates, replaces or falls back to another key,
    /// never touches the Keychain. Without a loaded key the outcome says why, from this Mac's own state only.
    func signNonInteractive(_ data: Data) -> IdentitySignOutcome {
        guard let key else {
            switch status {
            case .unavailable: return .temporarilyUnavailable(.notYetAvailable)
            case .lost, .available: return .permanentFailure(.keyMissing)
            case .unreadable, .conflict: return .permanentFailure(.keyInvalidated)
            }
        }
        return IdentitySigning.sign(data, with: key)
    }

    /// Retries a failed load (e.g. Keychain locked at launch). Never replaces an existing key.
    @discardableResult
    func reloadIfUnavailable() -> Bool {
        if !isAvailable { load() }
        return isAvailable
    }

    private func load() {
        let (copyStatus, data) = keychain.copy(Self.defaultAccount)
        switch copyStatus {
        case errSecSuccess:
            guard let data, let stored = try? SoftwareIdentityKey(rawRepresentation: data) else {
                fail(.unreadable, "IDENTITY stored key is unreadable; not replacing it")
                return
            }
            let enclaveStatus = keychain.copy(Self.enclaveAccount).0
            switch enclaveStatus {
            case errSecItemNotFound:
                use(stored)
            case errSecSuccess:
                fail(.conflict, "IDENTITY both a software and a Secure Enclave key are stored; using neither")
            default:
                fail(.unavailable(enclaveStatus), "IDENTITY Keychain unavailable (status=\(enclaveStatus)); identity kept, will retry")
            }
        case errSecItemNotFound:
            loadEnclaveIdentity()
        default:
            fail(.unavailable(copyStatus), "IDENTITY Keychain unavailable (status=\(copyStatus)); identity kept, will retry")
        }
    }

    private func loadEnclaveIdentity() {
        let (copyStatus, data) = keychain.copy(Self.enclaveAccount)
        switch copyStatus {
        case errSecSuccess:
            do {
                use(try enclave.load(data ?? Data()))
            } catch IdentityKeyError.malformed {
                fail(.unreadable, "IDENTITY stored Secure Enclave reference is unreadable; not replacing it")
            } catch {
                // Not replaced either: the same reference may work on a later attempt.
                fail(.unavailable(errSecNotAvailable), "IDENTITY Secure Enclave refused the stored key; identity kept, will retry")
            }
        case errSecItemNotFound:
            guard firstInstall else {
                fail(.lost, "IDENTITY no key stored for this Mac's existing deviceId; recovery needed, not creating one")
                return
            }
            createFirstIdentity()
        default:
            fail(.unavailable(copyStatus), "IDENTITY Keychain unavailable (status=\(copyStatus)); identity kept, will retry")
        }
    }

    /// Reset Identity: the user's explicit choice after this Mac lost its key or cannot use it. Removes
    /// what is stored (only in a recovery state) and creates a new identity. Every pin a peer holds for
    /// this deviceId stops matching; the caller removes this Mac's pairings, which are paired again.
    @discardableResult
    func resetForRecovery() -> Bool {
        guard recoveryReason != nil else { return false }
        for account in [Self.defaultAccount, Self.enclaveAccount] {
            let deleted = keychain.delete(account)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
                NSLog("IDENTITY reset could not remove the old key (status=%d)", deleted)
                return false
            }
        }
        NSLog("IDENTITY reset by the user; creating a new identity")
        createFirstIdentity()
        return isAvailable
    }

    /// First launch or Reset Identity: the only cases in which a new identity may be created.
    private func createFirstIdentity() {
        if enclave.isAvailable() {
            guard let generated = try? enclave.generate() else {
                fail(.unavailable(errSecNotAvailable), "IDENTITY Secure Enclave could not create a key; no software fallback, will retry")
                return
            }
            persist(generated, account: Self.enclaveAccount, data: generated.storedRepresentation)
        } else {
            let generated = SoftwareIdentityKey(P256.Signing.PrivateKey())
            NSLog("IDENTITY this Mac has no Secure Enclave; creating a software identity key")
            persist(generated, account: Self.defaultAccount, data: generated.rawRepresentation)
        }
    }

    private func persist(_ generated: TelunIdentityKey, account: String, data: Data) {
        let addStatus = keychain.add(account, data)
        guard addStatus == errSecSuccess else {
            fail(.unavailable(addStatus), "IDENTITY could not persist a new identity (status=\(addStatus))")
            return
        }
        use(generated)
    }

    private func use(_ loaded: TelunIdentityKey) {
        key = loaded
        status = .available
        NSLog("IDENTITY loaded protection=%@", loaded.protection.rawValue)
    }

    private func fail(_ newStatus: Status, _ message: String) {
        key = nil
        status = newStatus
        NSLog("%@", message)
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func deleteForTesting(service: String) {
        for account in [defaultAccount, enclaveAccount] {
            SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        }
    }

    /// Test-only: stores a legacy software identity the way builds before hardware-backed keys did.
    static func storeSoftwareKeyForTesting(_ key: P256.Signing.PrivateKey, service: String) -> OSStatus {
        KeychainAccess.system(service: service).add(defaultAccount, key.rawRepresentation)
    }
}


/// Bridges per-device lifecycle events to the coordinator's device-addressed features (MD-3).
private final class FeatureLifecycleHandler: PeerLifecycleObserver {
    private let started: (String) -> Void
    private let ended: (String) -> Void
    private let changed: (String) -> Void
    init(started: @escaping (String) -> Void, ended: @escaping (String) -> Void, authorizationChanged: @escaping (String) -> Void) {
        self.started = started
        self.ended = ended
        self.changed = authorizationChanged
    }
    func sessionStarted(deviceID: String) { started(deviceID) }
    func sessionEnded(deviceID: String) { ended(deviceID) }
    func authorizationChanged(deviceID: String) { changed(deviceID) }
}
