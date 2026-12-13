import AppKit
import Combine
import CryptoKit
import Foundation
import Network
import Security
import Carbon
import UserNotifications
import UniformTypeIdentifiers

enum PairingState: Equatable {
    case idle
    case connecting(String)
    case verification(peerName: String, code: String)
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
    /// BRIDGEY NOTIFICATION++ RECONCILIATION: `true` = a re-post of an existing notification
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

private struct NotificationActionCommandPayload: Codable {
    let notificationId: String
    let actionToken: String
    let replyText: String?
    let route: String?
}

private struct FileOfferPayload: Codable {
    let transferId: String
    let name: String
    let mimeType: String
    let size: Int64
    let sha256: String
    var assetKey: String? = nil
    /// A file from a sent folder: its folder path ("Holiday/Day 1") and the folder's batch id, so
    /// the phone rebuilds the folder and shows it as one batch. Older phones ignore both.
    var folder: String? = nil
    var folderBatch: String? = nil
}

private struct FileCompletePayload: Codable {
    let transferId: String
    let sha256: String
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

/// BRIDGEY KVM KEYBOARD V1 (switch shortcut): fire-and-forget, no consent/negotiation needed (unlike
/// Remote Screen Share) - an old Android peer that doesn't understand "kvm.switchKeyboard" simply
/// ignores the unknown `kind`, the same backward-compatible fallback every other command kind gets.
private struct SwitchKeyboardPayload: Codable {
    let version: Int
}

private struct FeatureStatePayload: Codable {
    let version: Int
    let features: [String: Bool]
}

private func defaultRemoteFeatureState() -> [BridgeyFeature: Bool] {
    Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map { ($0, featureEnabledByLegacyPeer($0)) })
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
    /// Paired here, but the device says it no longer has the pairing (PairingAgreement): listed with
    /// "forget it here to pair again". Unauthenticated, so it only explains why nothing connects.
    @Published private(set) var forgottenThereDeviceIDs: Set<String> = []
    /// Paired here, but the device says it lost its own security key (`identity_lost`): listed with
    /// "open Bridgey on it". Unauthenticated, so it only explains why nothing connects.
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
    @Published private(set) var fileTransferStatus: String? = nil
    /// PROD-30: the latest failed send; fileTransferStatus alone is read by no UI.
    @Published private(set) var fileSendFailure: FileSendFailure?
    private var fileSendFailureClearWorkItem: DispatchWorkItem?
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
    @Published private(set) var pingStatus: String?
    let quickActions = QuickActions()
    let mediaController = MediaController()
    let mediaRemote = MediaRemoteController()
    let shortcuts = ShortcutSettings()
    let notificationActions = NotificationActionSettings()
    /// CALLS MVP A: per-app "Show calls from this app" (features/calls/macos/CallAppSettings.swift).
    let callApps = CallAppSettings()
    // M1: transport/security/lifecycle foundation only - no BridgeyFeature gate yet (that's M3), no
    // encoder/decoder/KVM consumer wired up yet (M2/M4/M5).
    lazy var videoChannel = VideoChannelController(
        available: { [weak self] in
            guard let self else { return false }
            if case .connected = self.state { return true }
            return false
        },
        send: { [weak self] kind, payload in self?.sendQuickPayload(kind: kind, payload: payload) == true },
        pairingKeyProvider: { [weak self] in self?.activeSession?.pairingKey },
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
    private let settings: BridgeySettings
    private let identity: MacIdentity
    // MULTI-DEVICE CORE (DeviceCore.swift): trust + presence per deviceId and one independent
    // PeerSession per device. Nothing below the routing seam is limited to a single peer.
    private let registry: DeviceRegistry
    private let peers: PeerSessionManager<Session>
    private var listener: NWListener?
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
    private let localProfile: DeviceProfile
    private var authorizationSnapshot: (global: [BridgeyFeature: Bool], perDevice: [String: [BridgeyFeature: Bool]])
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
            // TLS sessions of a forgotten device end in the same step as its V1 session (TlsConnectionRegistry also refuses them at its use gate).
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
    private var notificationIntentTimer: Timer?
    private var reconnectWork: [String: DispatchWorkItem] = [:]
    /// TLS STEP 3: the TLS control connection, only while the developer switch is on (V1 keeps running beside it until it is removed).
    private var tlsControl: TlsControlTransport?
    private var reconnectAttempts: [String: Int] = [:]
    private var lastEndpoints: [String: (host: String, port: Int, name: String)] = [:]
    private var callRequestID: String?
    /// S4 (security review 2026-11-25): the phone the call request went to; only it answers.
    private var callRequestPhone: String?
    private var callTimeoutWorkItem: DispatchWorkItem?
    private var callStatusClearWorkItem: DispatchWorkItem?
    private var pingStatusClearWorkItem: DispatchWorkItem?
    private var pendingCallNumber: String?
    private var pendingCallExpiryWorkItem: DispatchWorkItem?
    private var remoteFeatureStateReceived = false
    /// MD-5: clipboard sends per (deviceId, messageId).
    @Published private(set) var clipboardSends = ClipboardSends()
    /// BRIDGEY KVM COPY/PASTE INTEGRATION: lets a caller of `sendClipboard(completion:)` (namely
    /// Command+V during KVM - see `onPasteRequested`) know once the sync has definitely either
    /// succeeded or failed, so it can safely follow up with a KEY(Ctrl+V) forward to Android without
    /// racing the clipboard update across the separate control/input TCP channels. MD-5: one
    /// completion per send, keyed like the send itself.
    private var clipboardCompletions: [ClipboardSends.Key: (Bool) -> Void] = [:]
    private let notificationPresenter = NotificationPresenter()
    private var remoteNotificationCategories: [String: UNNotificationCategory] = [:]
    private let notificationSyncAssembler = NotificationSyncAssembler()
    // When each Bridgey request identifier was last (re)posted to Notification Center - Clear All
    // inference settles after posts (getDeliveredNotifications lags behind add()).
    private var notificationPostedAt: [String: Date] = [:]
    // MD-6: every transfer belongs to one peer and is keyed (deviceId, transferId).
    private var incomingFiles = FileTransferTable<IncomingFileTransfer>()
    /// Devices whose last received file finished while more of their files were still coming.
    private var receivingMore: Set<String> = []
    private var incomingSyncAssets: [FileTransferKey: (assetKey: String, isVideo: Bool)] = [:]
    /// M1: the latest received-files notification, extended while files keep arriving from one device.
    private var receivedFilesBatch: ReceivedFilesBatch?
    private var outgoingFiles = FileTransferTable<OutgoingFileTransfer>()
    /// The source of each outgoing transfer, kept for Retry (to the same peer).
    private var outgoingFileSources: [FileTransferKey: URL] = [:]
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
    private var cancelledFileTransfers = CancelledFileTransfers()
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
    // ~/Library/Application Support/Bridgey/Diagnostics.
    private let diagnostics = BridgeyDiagnostics(log: DiagnosticLog())
    /// Observation only (never drives connections): network path and sleep/wake for diagnostics.
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?
    private var lifecycleObservers: [NSObjectProtocol] = []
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
                               kind: BridgeyDiagnosticEvent.kindPrediction)
        },
        onAttempt: { [diagnostics] entry in
            diagnostics.record(category: "attempt", event: entry.event, outcome: entry.result, peer: entry.peer,
                               durationMs: entry.durationMs, attempt: entry.n, session: entry.session, data: entry.facts)
        }
    )
    private let notificationHistoryStore: NotificationHistoryStore

    init(local: LocalDevice, settings: BridgeySettings) {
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
                                                                        devicesWithState: { MacTrustRegistry.deviceIDsWithGrants(in: .standard) }))   // BridgeySettings reads and writes `.standard`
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
        let remoteNotificationCategory = UNNotificationCategory(
            identifier: "bridgey.android.notification",
            actions: [],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        remoteNotificationCategories[remoteNotificationCategory.identifier] = remoteNotificationCategory
        for category in ReceivedFilesBatch.categories { remoteNotificationCategories[category.identifier] = category }
        UNUserNotificationCenter.current().setNotificationCategories(Set(remoteNotificationCategories.values))
        UNUserNotificationCenter.current().delegate = notificationPresenter
        refreshNotificationAuthorization()
        diagnostics.recordStart(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            platformVersion: "macos_\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)_\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion)"
        )
        startDiagnosticObservers()
        startQrObservers()
        startBleTransportIfEnabled()
        #if DEBUG
        startBlePocTrigger()
        #endif
        startListener()
        startTlsControlIfEnabled()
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
        notificationCenter.requestAuthorization(options: [.alert, .sound]) { granted, error in
            DispatchQueue.main.async { [weak self] in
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
        if peers.isBusy(peerID) {
            refreshState()
            return
        }
        dial(host: host, port: port, peerName: peerName, expectedDeviceID: peerID, trigger: .user)
    }

    /// Opens one outgoing session. Never touches any other device's session.
    private func dial(host: String, port: Int, peerName: String, expectedDeviceID: String?, trigger: RetryTrigger) {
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
        reconnectWork.removeValue(forKey: expectedDeviceID)?.cancel()
        if let tlsControl {
            // TLS STEP 3: with the switch on, a paired device is dialled over TLS only (never V1 for it).
            lastEndpoints[expectedDeviceID] = (host, port, peerName)
            NSLog("CONNECT tls attempting %@ peer=%@", host, peerName)
            tlsControl.dial(host: host, deviceID: expectedDeviceID)
            return
        }
        let trusted = true
        let endpoints = registry.endpoints(for: expectedDeviceID)
        let index = endpoints.firstIndex { $0.host == host && $0.port == port }
        let shadowAttempt: Int? = retryShadow.attemptStarted(expectedDeviceID, trigger: trigger, endpointKind: classifyEndpoint(host),
                                                             endpointIndex: index, endpointCount: index.map { _ in endpoints.count })
        diagnostics.record(category: "connect", event: "attempt_started", outcome: trigger.rawValue, peer: expectedDeviceID,
                           attempt: shadowAttempt, data: ["endpointKind": classifyEndpoint(host), "trusted": trusted])
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            failureMessage = "Invalid peer port"
            refreshState()
            return
        }
        lastEndpoints[expectedDeviceID] = (host, port, peerName)
        NSLog("CONNECT attempting %@:%d peer=%@", host, port, peerName)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: .tcp)
        let current = Session(connection: connection, peerName: peerName)
        current.remoteHost = host
        current.initiatedLocally = true
        current.expectedDeviceID = expectedDeviceID
        current.shadowAttempt = shadowAttempt
        current.id = UUID().uuidString.lowercased()
        current.privateKey = P256.KeyAgreement.PrivateKey()
        current.localEphemeralKey = current.privateKey!.publicKey.x963Representation.base64EncodedString()
        peers.addPending(current, initiatedLocally: true, expectedDeviceID: expectedDeviceID)
        scheduleConnectionTimeout(for: current)
        refreshState()
        configure(current) { [weak self, weak current] in
            guard let self, let current, current.privateKey != nil else { return }
            current.send(PairingMessage(
                kind: "pairing.offer",
                sessionId: current.id,
                deviceId: self.deviceID,
                deviceName: self.deviceName,
                publicKey: current.localEphemeralKey,
                paired: current.expectedDeviceID.map { self.registry.identityKey(for: $0) != nil } ?? false
            ))
        }
    }

    func confirm() {
        guard let current = peers.verifyingSession else { return }
        confirm(current)
    }

    private func confirm(_ current: Session) {
        guard !current.localConfirmed else { return }
        // R1: without a readable identity nothing is presented - never a substitute key.
        guard identity.reloadIfUnavailable(), let identityKey = identity.publicKey,
              let signature = identity.sign(authTranscript(current)) else {
            NSLog("IDENTITY unavailable; closing session instead of presenting an identity")
            identityRecovery = identity.recoveryReason
            // A lost or unusable key is shown as a recovery card; only a Keychain error is temporary.
            if identityRecovery == nil {
                failureMessage = "This Mac's identity is temporarily unavailable (Keychain). Try again after unlocking."
            }
            endSession(current, scheduleReconnect: identityRecovery == nil)
            return
        }
        current.localConfirmed = true
        current.send(PairingMessage(
            kind: "pairing.confirm",
            sessionId: current.id,
            deviceId: deviceID,
            identityKey: identityKey,
            proof: confirmationProof(
                key: current.pairingKey!,
                sessionID: current.id,
                deviceID: deviceID,
                identityKey: identityKey
            ),
            signature: signature
        ))
        completeIfConfirmed(current)
    }

    /// Cancels the pairing being verified and clears a shown failure. Connected devices are not
    /// affected.
    func cancel() {
        failureMessage = nil
        if let verifying = peers.verifyingSession {
            verifying.send(PairingMessage(kind: "pairing.cancel", sessionId: verifying.id))
            endSession(verifying, scheduleReconnect: false)
        }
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
        guard let current = peers.session(for: deviceID) else { return }
        failureMessage = nil
        reconnectWork.removeValue(forKey: deviceID)?.cancel()
        reconnectAttempts[deviceID] = 0
        // P5: the user ended it - the player is not kept over BLE.
        releaseMediaPlayer(of: deviceID)
        endSession(current, scheduleReconnect: false)
    }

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
        blockedDeviceIDs.remove(deviceID)
        forgottenThereDeviceIDs.remove(deviceID)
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
        pendingCallNumber = number
        pendingCallExpiryWorkItem?.cancel()
        if flushPendingCallIfPossible() { return }
        callStatusClearWorkItem?.cancel()
        callStatusClearWorkItem = nil
        callStatus = "Waiting for Android connection…"
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, self.pendingCallNumber == number else { return }
            self.pendingCallNumber = nil
            self.pendingCallExpiryWorkItem = nil
            self.setTransientCallStatus("Android did not connect in time")
        }
        pendingCallExpiryWorkItem = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: expiry)
    }

    /// [phone]: the Phone window's phone (user 2026-11-25), over its session or else its BLE link;
    /// nil: the routed phone, as before (clipboard, the menu).
    func sendCall(_ value: String, subID: Int? = nil, to phone: String? = nil) {
        callStatusClearWorkItem?.cancel()
        callStatusClearWorkItem = nil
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
              let message = sealedMessage("calls.request", payload: plaintext, in: current, messageID: messageID) else {
            setTransientCallStatus("Android is not connected")
            return
        }
        callRequestID = messageID
        callRequestPhone = current.remoteDeviceID
        callStatus = "Sending call request…"
        current.send(message)
        waitForCallAnswer(messageID)
    }

    private func waitForCallAnswer(_ messageID: String) {
        callTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard self?.callRequestID == messageID else { return }
            self?.callRequestID = nil
            self?.setTransientCallStatus("Android did not confirm the call request")
        }
        callTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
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
        callRequestID = messageID
        callRequestPhone = phone
        callStatus = "Sending call request…"
        waitForCallAnswer(messageID)
    }

    /// A call request's answer, over the session (its envelope id) or the BLE link (`requestId`).
    private func receiveCallAnswer(kind: String, requestID: String?, from phone: String) {
        guard let requestID, requestID == callRequestID, phone == callRequestPhone else { return }
        callRequestPhone = nil
        callTimeoutWorkItem?.cancel()
        callTimeoutWorkItem = nil
        callRequestID = nil
        switch kind {
        case "calls.started": setTransientCallStatus("Call started on Android")
        case "calls.confirmation_required": setTransientCallStatus("Confirm the call from the Android notification")
        default: setTransientCallStatus("Android rejected the call request")
        }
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
              let message = sealedMessage("calls.action", payload: plaintext, in: current) else { return }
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
    func clearCallStatus() {
        callTimeoutWorkItem?.cancel()
        callTimeoutWorkItem = nil
        callStatusClearWorkItem?.cancel()
        callStatusClearWorkItem = nil
        callRequestID = nil
        callStatus = nil
    }

    @discardableResult
    private func flushPendingCallIfPossible() -> Bool {
        let isConnected: Bool
        if case .connected = state { isConnected = true } else { isConnected = false }
        guard let number = pendingCallNumber,
              pendingPhoneCallCanDispatch(
                isConnected: isConnected,
                featureStateReceived: remoteFeatureStateReceived
              ) else { return false }
        pendingCallNumber = nil
        pendingCallExpiryWorkItem?.cancel()
        pendingCallExpiryWorkItem = nil
        sendCall(number)
        return true
    }

    private func clearPendingCall() {
        pendingCallNumber = nil
        pendingCallExpiryWorkItem?.cancel()
        pendingCallExpiryWorkItem = nil
    }

    // Called from updateRemoteCallFromTelecom in Calls.swift, hence not `private`.
    func setTransientCallStatus(_ status: String) {
        callStatusClearWorkItem?.cancel()
        callStatus = status
        let work = DispatchWorkItem { [weak self] in
            self?.callStatus = nil
            self?.callStatusClearWorkItem = nil
        }
        callStatusClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func featureEnabled(_ feature: BridgeyFeature, current: Session? = nil) -> Bool {
        let id = (current ?? activeSession)?.remoteDeviceID
        return settings.isEnabled(feature, for: id?.isEmpty == false ? id : nil)
    }

    func isFeatureAvailable(_ feature: BridgeyFeature) -> Bool {
        effectiveFeatureAvailable(
            localEnabled: featureEnabled(feature),
            remoteEnabled: remoteFeatures[feature] != false
        )
    }

    /// BRIDGEY KVM COPY/PASTE INTEGRATION: Command+V during KVM syncs the clipboard to the peer the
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
    private func finishClipboardSend(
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
        pingStatusClearWorkItem?.cancel()
        pingStatus = "Pinging \(name)…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.pings.timeOut(deviceID: deviceID, requestID: requestID) else { return }
            self.setTransientPingStatus("\(name) did not acknowledge the ping")
        }
    }

    private func receivePingAcknowledgement(_ message: PairingMessage, in current: Session) {
        guard let sender = peers.connectedDeviceID(of: current),
              message.sessionId == current.id,
              let requestID = message.messageId,
              pings.acknowledge(requestID: requestID, from: sender) else { return }
        setTransientPingStatus("Ping delivered to \(displayName(sender))")
    }

    private func receivePing(_ message: PairingMessage, in current: Session) throws {
        guard featureEnabled(.ping, current: current) else {
            sendFeatureState()
            return
        }
        guard peers.connectedDeviceID(of: current) != nil,
              message.sessionId == current.id,
              let messageID = message.messageId,
              let plaintext = openPayload(message, id: messageID, in: current),
              let payload = try? JSONDecoder().decode(PingPayload.self, from: plaintext),
              payload.version == 1 else { throw PairingError.invalidMessage }
        NSSound(named: NSSound.Name("Glass"))?.play()
        setTransientPingStatus("Ping from \(current.peerName)")
        current.send(PairingMessage(kind: "ping.ack", sessionId: current.id, messageId: messageID))
        NSLog("PLUGIN ping received")
    }

    private func setTransientPingStatus(_ value: String) {
        pingStatusClearWorkItem?.cancel()
        pingStatus = value
        let work = DispatchWorkItem { [weak self] in
            self?.pingStatus = nil
            self?.pingStatusClearWorkItem = nil
        }
        pingStatusClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func clearPingStatus() {
        pings.reset()
        pingStatusClearWorkItem?.cancel()
        pingStatusClearWorkItem = nil
        pingStatus = nil
    }

    /// MD-7: one quick-action message on exactly `deviceID`'s session (handoff links), never the
    /// routed peer's.
    private func sendQuickPayload(kind: String, payload: [String: Any], to deviceID: String) -> Bool {
        guard let current = peers.connectedSession(for: deviceID),
              let data = try? JSONSerialization.data(withJSONObject: payload), data.count <= 32768,
              let message = sealedMessage(kind, payload: data, in: current) else { return false }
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
              let message = sealedMessage(kind, payload: data, in: current) else { return false }
        current.send(message)
        return true
    }

    /// Dedicated control-channel dispatch for the video/input channel negotiation family
    /// (video.offer/accept/reject/stop, input.offer/accept/reject/stop) - decrypts and hands the
    /// plain JSON payload to VideoChannelController, which owns all negotiation/establishment logic.
    private func receiveVideoChannelMessage(_ message: PairingMessage, current: Session) {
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
    private func applyTelemetryUpdate(_ payload: TelemetryPayload, from sender: String, enabled: (BridgeyFeature) -> Bool) -> Bool {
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

    private func receiveFindCommand(_ message: PairingMessage, in current: Session, start: Bool) throws {
        if start && !featureEnabled(.findDevice, current: current) { return }
        guard let sender = peers.connectedDeviceID(of: current),
              message.sessionId == current.id,
              let messageID = message.messageId,
              let plaintext = openPayload(message, id: messageID, in: current),
              let payload = try? JSONDecoder().decode(FindDevicePayload.self, from: plaintext),
              payload.alertId == "active" else { throw PairingError.invalidMessage }
        handleFindCommand(from: sender, start: start)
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

    private func receiveFindAcknowledgement(
        _ message: PairingMessage,
        in current: Session,
        started: Bool
    ) throws {
        guard let sender = peers.connectedDeviceID(of: current),
              message.sessionId == current.id,
              let messageID = message.messageId,
              let plaintext = openPayload(message, id: messageID, in: current),
              let payload = try? JSONDecoder().decode(FindDevicePayload.self, from: plaintext),
              payload.alertId == "active" else { throw PairingError.invalidMessage }
        find.remoteReported(sender, ringing: started)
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
    private static let linkFeatures: [FeatureApplicability.Feature: BridgeyFeature] = [
        .clipboard: .clipboard,
        .findDevice: .findDevice,
    ]

    private func displayName(_ deviceID: String) -> String {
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

    /// MD-6: one file to `deviceID` (the card's picker and Finder's "Send to Bridgey…").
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
        case .verification: stateName = "verification"
        case .connected: stateName = "connected"
        case .failed: stateName = "failed"
        }
        let localFeatures = Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map {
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

    private func noteClipboardArrival(from deviceID: String) {
        clipboardArrival = ClipboardArrival(count: (clipboardArrival?.count ?? 0) + 1, deviceName: displayName(deviceID))
    }

    /// M1: a received file is announced with a notification (Show in Finder / Open) instead of
    /// opening Finder and taking focus.
    private func notifyReceivedFile(_ url: URL, from deviceID: String) {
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
                    NSApp.activate(ignoringOtherApps: true)
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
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
                    guard let current = self.peers.connectedSession(for: deviceID), current.isTls || current.pairingKey != nil else {
                        self.fileSendFailed(FileTransferText.notConnected(peerName), to: deviceID)
                        self.refreshFileTransferActive()
                        return
                    }
                    let key = FileTransferKey(deviceID: deviceID, transferID: transfer.transferID)
                    do {
                        let payload = try JSONEncoder().encode(transfer.offer)
                        guard let message = self.sealedMessage("files.offer", payload: payload, in: current, transferID: transfer.transferID) else {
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
    private func cancelFileTransfer(_ key: FileTransferKey) {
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
    private func fileSendFailed(_ text: String, to deviceID: String) {
        fileTransferStatus = text
        fileSendFailure = FileSendFailure(deviceID: deviceID, text: text)
        fileSendFailureClearWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.fileSendFailure = nil
            self?.fileSendFailureClearWorkItem = nil
        }
        fileSendFailureClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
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
        let choices = phoneAppsChoices()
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
        guard settings.phoneAppsEnabled else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Phone & Messages is off"
            alert.informativeText = "Turn it on in Telun Settings ▸ Labs on this Mac, and in Telun ▸ Settings ▸ Labs on your phone."
            alert.runModal()
            return
        }
        switch link {
        case .phone: showPhoneApp()
        case let .messages(to): showMessagesApp(address: to)
        }
    }

    /// Turned off here: the windows close and nothing of the phone's stays in memory.
    func phoneAppsTurnedOff() {
        phoneAppsWindowsStorage?.closeAll()
        phoneApps.reset()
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
                    // BRIDGEY KVM TOUCHPAD GESTURES V1: same authenticated/encrypted "input" channel
                    // as every other InputEvent - no new socket, no new trust mechanism.
                    videoChannel.offerInput(direction: "mac_to_android")
                    _ = videoChannel.sendInputEvent(.gesture(action: action))
                },
                onKeyboardEvent: { [weak self] event in
                    guard let self else { return }
                    // BRIDGEY KVM KEYBOARD V1: same authenticated/encrypted "input" channel as every
                    // other InputEvent - no new socket, no new trust mechanism.
                    videoChannel.offerInput(direction: "mac_to_android")
                    _ = videoChannel.sendInputEvent(event)
                },
                onSwitchKeyboardRequested: { [weak self] in
                    self?.sendSwitchKeyboard()
                },
                onPasteRequested: { [weak self] in
                    guard let self else { return }
                    // BRIDGEY KVM COPY/PASTE INTEGRATION: reuses the EXISTING, unmodified Clipboard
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

    /// Advanced Screen Continuity - Remote Start (Case A/B). Reuses the same authenticated,
    /// AES-GCM-encrypted session as every other Bridgey command (ping, find-device, ...) - no
    /// separate pairing/handshake needed, since only a peer that already completed the real
    /// ECDH+SAS-verified handshake holds the pairingKey this payload must decrypt with. A no-op if
    /// the phone hasn't opted in (isFeatureAvailable(.remoteScreenShare) false) or nothing is paired.
    private func sendRemoteScreenShareStart() {
        guard let current = activeSession, case .connected = state, isFeatureAvailable(.remoteScreenShare) else { return }
        guard let plaintext = try? JSONEncoder().encode(RemoteScreenSharePayload(version: 1)),
              let message = sealedMessage("screenshare.remoteStart", payload: plaintext, in: current) else { return }
        current.send(message)
        NSLog("REMOTE_START request sent to Android")
    }

    private func sendRemoteScreenShareStop() {
        guard let current = activeSession, case .connected = state, isFeatureAvailable(.remoteScreenShare) else { return }
        guard let plaintext = try? JSONEncoder().encode(RemoteScreenSharePayload(version: 1)),
              let message = sealedMessage("screenshare.remoteStop", payload: plaintext, in: current) else { return }
        current.send(message)
        NSLog("REMOTE_STOP request sent to Android")
    }

    /// BRIDGEY KVM KEYBOARD V1 (switch shortcut): Command+K while the Screen Share window is key asks
    /// Android to toggle its active keyboard to/from "Bridgey KVM Keyboard" - see
    /// PairingCoordinator.receiveSwitchKeyboard / KvmKeyboardSwitcher.kt for what happens on the phone.
    /// No feature-negotiation gate (unlike Remote Screen Share): a peer that doesn't understand this
    /// command kind just ignores it, same fallback every other unrecognized `kind` already gets.
    private func sendSwitchKeyboard() {
        guard let current = activeSession, case .connected = state else { return }
        guard let plaintext = try? JSONEncoder().encode(SwitchKeyboardPayload(version: 1)),
              let message = sealedMessage("kvm.switchKeyboard", payload: plaintext, in: current) else { return }
        current.send(message)
        NSLog("KVM switchKeyboard request sent to Android")
    }

    private func beginFileTransferUI() {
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
    /// The session that locked the offer (at most one session in mode `qr`, §7.3).
    private var qrLockedSession: Session?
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
        if let channel = pairChannel, qrResponder.lockedTlsSession == ObjectIdentifier(channel) { return acceptTlsPairing(channel) }
        guard let locked = qrLockedSession, ObjectIdentifier(locked) == qrResponder.lockedSession, peers.contains(locked),
              let (_, reply) = qrResponder.accept() else { return qrPublish() }
        performQr(reply, on: locked, handshakeID: locked.id)
    }

    func declineQrPairing() {
        if let channel = pairChannel, qrResponder.lockedTlsSession == ObjectIdentifier(channel) {
            if let (_, reply) = qrResponder.declineTls() { performTlsPairing(reply, on: channel) }
            return qrPublish()
        }
        guard let locked = qrLockedSession, ObjectIdentifier(locked) == qrResponder.lockedSession,
              let (_, reply) = qrResponder.decline() else { return qrPublish() }
        performQr(reply, on: locked, handshakeID: locked.id)
    }

    /// Cancel, Done or the window closed: whatever is running ends, then IDLE.
    func closeQrPairing() {
        qrInvalidate(.cancelled)
        qrResponder.reset()
        qrCompareCode = false
        qrPublish()
    }

    private func qrInvalidate(_ reason: QrPairingResponder.Invalidation) {
        let active = qrResponder.mode != nil || qrLockedSession != nil
        let result = qrResponder.invalidate(reason)
        if active { diagnostics.record(category: "qr", event: "offer_invalid", outcome: String(describing: reason)) }
        performQrInvalidation(result)
    }

    /// A locked V1 session gets its reject; a locked pair-v1 connection is closed and a pin written at Accept is rolled back (PV1-1).
    private func performQrInvalidation(_ result: QrPairingResponder.Invalidated?) {
        if let tls = result?.tls { endTlsPairing(tls.token, reply: tls.reply, rollback: tls.rollback) }
        if let reply = result?.reply, let locked = qrLockedSession { performQr(reply, on: locked, handshakeID: locked.id) } else { qrPublish() }
    }

    /// A strictly decoded qrpair.* message. §7.1: M1 only on an incoming session in mode `none` that
    /// has not identified; everything else only on the locked session; any other case closes.
    private func receiveQr(_ message: QrPairingMessage, in current: Session) {
        guard QrSessionRules.acceptsMessage(closing: current.qrClosing, registered: peers.contains(current)) else { return }
        let reply: QrPairingResponder.Reply
        if current.qrMode {
            reply = qrResponder.receive(message, from: ObjectIdentifier(current))
        } else if case .initiate = message,
                  QrSessionRules.acceptsInit(qrMode: current.qrMode, initiatedLocally: current.initiatedLocally,
                                             identified: peers.deviceID(of: current) != nil || !current.remoteDeviceID.isEmpty,
                                             hasKey: current.pairingKey != nil || current.privateKey != nil) {
            reply = qrResponder.receiveInit(message, from: ObjectIdentifier(current))
            if case .send = reply {
                // §6.3 step 8: LOCKED; the generic 8 s timer no longer applies (§6.2).
                current.qrMode = true
                current.id = message.handshakeID
                current.timeoutWork?.cancel()
                qrLockedSession = current
                diagnostics.record(category: "qr", event: "offer_locked", session: sessionPseudonym(current.id))
            }
        } else {
            reply = .close(nil)
        }
        performQr(reply, on: current, handshakeID: message.handshakeID)
    }

    private func performQr(_ reply: QrPairingResponder.Reply, on current: Session, handshakeID: String) {
        switch reply {
        case let .send(messages):
            messages.forEach(current.sendQr)
        case let .close(reason):
            if qrLockedSession === current {
                qrLockedSession = nil
                qrResponder.sessionEnded(ObjectIdentifier(current))
            }
            if current.closeReason == nil { current.closeReason = .authError }
            if let reason, QrPairingMessage.isLowercaseUUID(handshakeID), !current.qrClosing {
                current.qrClosing = true
                current.sendQrThenFinish(.reject(handshakeID: handshakeID, reason: reason)) { [weak self, weak current] in
                    guard let self, let current, self.peers.contains(current) else { return }
                    self.endSession(current, scheduleReconnect: false)
                }
            } else {
                endSession(current, scheduleReconnect: false)
            }
        case let .write(write):
            completeQrPairing(write, on: current)
        }
        qrPublish()
    }

    /// PAIRED (§7.2): in this one main-queue step the pin is written (compare-and-set), every other
    /// session of the device ends, the device's state is reset on a replacement, and the QR session
    /// is identified and connected with the v1 session key; its first v1 message is features.update.
    private func completeQrPairing(_ write: QrPinWrite, on current: Session) {
        let effects = QrTrustEffects(
            pinWritten: { [unowned self] in qrLockedSession = nil },
            endOtherSessions: { [unowned self, unowned current] id in
                tlsSessions?.abort(peer: id)   // a pin written or replaced by QR ends the device's TLS sessions too (the trust generation also invalidates them)
                for other in peers.pendingSessions where other !== current
                    && other.expectedDeviceID.map({ QrPairingResponder.sameUUID($0, id) }) == true {
                    endSession(other, scheduleReconnect: false)
                }
                if let other = peers.session(for: id), other !== current { endSession(other, scheduleReconnect: false) }
            },
            resetDeviceState: { [unowned self] id in resetDeviceState(id) },
            cancelReconnect: { [unowned self] id in reconnectWork.removeValue(forKey: id)?.cancel() },
            trustChanged: { [unowned self] in
                trustedDeviceIDs = registry.trustedDeviceIDs
                bleCentral?.peersChanged()
            })
        guard let (id, result) = QrCompletion.commitPin(write, registry: registry, responder: qrResponder, effects: effects) else {
            diagnostics.record(category: "qr", event: "failed", outcome: "save_failed")
            performQr(.close(.failed), on: current, handshakeID: current.id)
            return
        }
        current.qrMode = false
        current.qrPaired = true
        current.id = write.sessionID
        current.pairingKey = write.sessionKey
        current.remoteDeviceID = id
        current.peerName = write.name
        current.remoteIdentityKey = write.identityKey
        current.localConfirmed = true
        current.remoteConfirmed = true
        // The phone's M6 is its acceptance: no CompletionGate hold for a QR session (Q-3).
        _ = current.completion.peerFeatureState()
        diagnostics.record(category: "qr", event: "paired", outcome: String(describing: result).components(separatedBy: "(")[0],
                           peer: id, session: sessionPseudonym(current.id))
        guard identify(current, as: id) else { return }
        completeIfConfirmed(current)
        refreshState()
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
            if let (token, reply) = self.qrResponder.tick(), let locked = self.qrLockedSession, ObjectIdentifier(locked) == token {
                self.performQr(reply, on: locked, handshakeID: locked.id)
            } else if let (token, reply, rollback) = self.qrResponder.tlsTick() {
                self.endTlsPairing(token, reply: reply, rollback: rollback)
                self.qrPublish()
            } else {
                self.qrPublish()
            }
        }
        qrTickWork = work
        // Wall-clock deadline: keeps counting while the Mac sleeps (N9); tick() re-checks the clock.
        let delay = max(0, deadline - QrPairingResponder.continuousNow()) + 0.05
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: work)
    }

    static let qrNotificationID = "bridgey.qr.pairing"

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
    private func startQrObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, reason) in [(NSWorkspace.willSleepNotification, QrPairingResponder.Invalidation.sleep),
                               (NSWorkspace.screensDidSleepNotification, .sleep)] {
            lifecycleObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.qrInvalidate(reason)
            })
        }
        lifecycleObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.qrInvalidate(.screenLocked) })
    }

    /// §7.3 (N4): at most 16 unidentified incoming sessions in mode `none`, 4 per remote address. A new
    /// one evicts the oldest such session of the address holding the most (never a `qr` or legacy one).
    private func admitIncoming(from host: String?) {
        let idle = peers.pendingSessions.filter { !$0.initiatedLocally && !$0.qrMode && $0.remoteDeviceID.isEmpty && $0.pairingKey == nil }
        let index = QrSessionRules.evictionIndex(idleHosts: idle.map(\.remoteHost), newHost: host,
                                                 maxTotal: Self.maxIncomingUnidentified, maxPerAddress: Self.maxIncomingPerAddress)
        if let index {
            let victim = idle[index]
            diagnostics.record(category: "connect", event: "incoming_evicted")
            endSession(victim, scheduleReconnect: false)
        }
    }

    static let maxIncomingUnidentified = 16
    static let maxIncomingPerAddress = 4

    // MARK: - BLE TRANSPORT (Phase B1, BleCentral.swift; off by default)

    // Created only when `settings.transport.ble.enabled` is set: otherwise no CBCentralManager exists
    // (no Bluetooth prompt, no scanning). A separate authenticated channel to trusted phones - never a
    // session, never routed to by any feature. Read-only access to identity and trust, on the main thread.
    private var bleCentral: BleCentral?
    /// P5: phones whose media state was applied over their TCP session (MD-10 source + media offered).
    private var mediaFlowedOverTCP: Set<String> = []
    /// P5: the phone whose player is kept over its BLE link while its TCP session is gone (at most one).
    private var mediaHeldOverBle: String?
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
    private func offeredOverLink(_ feature: BridgeyFeature, _ deviceID: String) -> Bool {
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
    private func sessionNoLongerSuspect(_ deviceID: String) { sessionSuspect.remove(deviceID) }

    /// Read once at launch, like the flag itself (shows the Diagnostics test button).
    var bleTransportRunning: Bool { settings.bleTransportEnabled }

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
            acceptedMessageKinds: BleWire.macAcceptedMessageKinds, // P5: media only
            onMessage: { [weak self] deviceID, kind, plaintext, session in
                DispatchQueue.main.async { self?.receiveBleMessage(deviceID: deviceID, kind: kind, plaintext: plaintext, linkSession: session) }
            },
            onLinkChanged: { [weak self] deviceID, up in
                DispatchQueue.main.async { self?.bleLinkChanged(deviceID, up: up) }
            }
        ))
        bleCentral = central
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
            alert.runModal()
        } }
    }

    /// P5: Media Continuity messages from a phone over its authenticated BLE link. Same checks and
    /// handlers as over TCP; accepted only while that phone's player is held over BLE (MediaContinuityHold).
    /// The transport gate comes first: only a kind of the phone-to-Mac BLE table is ever dispatched
    /// (BleWire already drops the rest; this keeps the dispatcher itself table-driven).
    private func receiveBleMessage(deviceID: String, kind: String, plaintext: Data, linkSession: String) {
        guard PeerDelivery.acceptsOverLink(kind: kind) else {
            diagnostics.record(category: "transport", event: "ble_message_ignored", outcome: "kind_not_allowed", peer: deviceID)
            return
        }
        if kind == "features.link" {
            receiveLinkFeatureState(deviceID: deviceID, plaintext: plaintext, linkSession: linkSession)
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
            : linkCapabilities.has(deviceID, BridgeyFeature.notifications.rawValue) && settings.isEnabled(.notifications, for: deviceID)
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
            let text: String
            var html: String?
            if kind == "clipboard.rich" {
                guard let payload = try? JSONDecoder().decode(RichClipboardContent.self, from: body),
                      let content = payload.validated() else { return }
                text = content.text
                html = content.html
            } else {
                guard let decoded = String(data: body, encoding: .utf8), !decoded.isEmpty, clipboardTextFits(decoded) else { return }
                text = decoded
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            if let html { NSPasteboard.general.setData(Data(html.utf8), forType: .html) }
            diagnostics.record(category: "clipboard", event: html == nil ? "text_received" : "rich_received", outcome: "ble")
            noteClipboardArrival(from: deviceID)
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
            // BLE CONTROL PLANE: a phone reachable only over its link gets this Mac's battery.
            if peers.connectedSession(for: deviceID) == nil {
                sendLinkFeatureState(to: deviceID) // PROD-36: what this Mac takes, before anything else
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

    #if DEBUG
    // MARK: - BLE TRANSPORT POC (experiments/ble-transport-poc; DEBUG builds only)

    // Inert unless `defaults write dev.bridgey.mac experiment.blePoc.enabled -bool true`. The POC gets
    // read-only access: this Mac's identity signature, the identity keys it already trusts and the
    // discovered endpoints of trusted Android peers. It never touches sessions, pairing or reconnect.
    private var blePocRunner: BlePocRunner?
    private var blePocObserver: NSObjectProtocol?

    private func startBlePocTrigger() {
        guard UserDefaults.standard.bool(forKey: "experiment.blePoc.enabled") else { return }
        blePocObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.bridgey.blepoc.run"), object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.blePocRunner == nil {
                    // Every lookup is live and runs on the main thread (the POC calls from its own queue;
                    // the main thread never waits for that queue, so this cannot deadlock).
                    func onMain<T>(_ body: @escaping @MainActor () -> T) -> T { DispatchQueue.main.sync { MainActor.assumeIsolated(body) } }
                    self.blePocRunner = BlePocRunner(context: BlePocContext(
                        localID: self.deviceID,
                        sign: { [weak self] data in onMain { self?.identity.sign(data) } },
                        trustedKey: { [weak self] id in onMain { self?.registry.identityKey(for: id) } },
                        trustedAndroidIDs: { [weak self] in
                            onMain { Set(self?.registry.trustedDeviceIDs.filter { self?.registry.device($0)?.platform == "android" } ?? []) }
                        },
                        androidPeers: { [weak self] in
                            onMain {
                                guard let self else { return [] }
                                return self.registry.presence.values
                                    .filter { self.registry.trustedDeviceIDs.contains($0.deviceID) && $0.platform == "android" }
                                    .map { (id: $0.deviceID, hosts: $0.endpoints.map(\.host)) }
                            }
                        }
                    ))
                }
                self.blePocRunner?.run(note.object as? String ?? "A")
            }
        }
    }
    #endif

    // MARK: - PERSISTENT DIAGNOSTICS V1 (observation only)

    /// The first resync of a feature on a session: the peer's state actually arrived here.
    private func recordResyncVerified(_ feature: String, sender: String, in current: Session) {
        guard !current.resyncVerified.contains(feature) else { return }
        current.resyncVerified.insert(feature)
        diagnostics.record(category: "feature", event: "resync_verified", outcome: feature, peer: sender,
                           session: sessionPseudonym(current.id))
    }

    /// The first media state on a session (sent by the phone after it connects; not a reply to a request).
    private func recordFirstMediaState(sender: String, in current: Session) {
        guard !current.resyncVerified.contains("media") else { return }
        current.resyncVerified.insert("media")
        diagnostics.record(category: "feature", event: "first_state_received", outcome: "media", peer: sender,
                           session: sessionPseudonym(current.id))
    }

    /// Network path, sleep/wake and termination, for the persistent log. Nothing here drives
    /// connections or reconnects.
    private func startDiagnosticObservers() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let types = [(NWInterface.InterfaceType.wifi, "wifi"), (.wiredEthernet, "ethernet"), (.cellular, "cellular"), (.other, "other")]
                .filter { path.usesInterfaceType($0.0) }.map(\.1).joined(separator: "+")
            let status = String(describing: path.status)
            let signature = "\(status)|\(types)|v4=\(path.supportsIPv4)|v6=\(path.supportsIPv6)"
            let ipv4 = path.supportsIPv4, ipv6 = path.supportsIPv6, expensive = path.isExpensive
            DispatchQueue.main.async {
                guard let self, signature != self.lastPathSignature else { return }
                self.lastPathSignature = signature
                self.diagnostics.record(category: "net", event: "path_changed", outcome: status, data: [
                    "interfaces": types.isEmpty ? "none" : types, "ipv4": ipv4, "ipv6": ipv6, "expensive": expensive,
                ])
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.bridgey.diagnostics.path", qos: .utility))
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
                self?.diagnostics.record(category: "power", event: event, outcome: outcome)
            }
        }
        lifecycleObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.recordPresence(self.presenceDebouncer.flushAll(nowMs: Self.presenceNowMs()))
            self.diagnostics.recordStop()
        })
    }

    // MARK: TLS STEP 3: the control connection over TLS

    private func startTlsControlIfEnabled() {
        guard tlsControl == nil, UserDefaults.standard.bool(forKey: TlsControlTransport.switchKey) else { return }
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
            // Transient: try again with the usual backoff. Permanent (no pin, revoked, pin changed): never a retry loop.
            if end.failureClass == .transient, peers.connectedSession(for: expectedPeer) == nil { scheduleReconnect(expectedPeer) }
        }
        tlsControl = control
        tlsSessions = control.registry
        control.start()
        NSLog("TLS control connection on (developer switch), port %d", Int(TlsControlTransport.port))
    }

    /// An authenticated TLS session becomes the device's connected session: no V1 handshake, the identity was proved by tls.auth and
    /// the registry checked pin, revocation and trust generation.
    private func adoptTlsSession(_ adopted: TlsControlTransport.Adopted) {
        let tls = adopted.session
        let id = tls.peerDeviceID
        guard let device = registry.device(id) else { tls.close(); return }
        let current = Session(connection: adopted.connection, peerName: device.name, tls: tls)
        current.id = tls.connectionID.map { String(format: "%02x", $0) }.joined()
        current.initiatedLocally = adopted.initiatedLocally
        current.remoteHost = Self.remoteHostString(adopted.connection)
        current.remoteDeviceID = id
        current.remoteIdentityKey = device.identityKey
        current.localConfirmed = true
        current.remoteConfirmed = true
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

    private func tlsSessionEnded(_ tls: TlsSession, reason: TlsEnd) {
        guard let current = peers.identifiedSessions.first(where: { $0.tls === tls }) else { return }
        NSLog("TLS session ended peer=%@ reason=%@", String(current.remoteDeviceID.prefix(8)), String(describing: reason))
        let transient = TlsAttemptEnd.of(reason).failureClass == .transient
        endSession(current, scheduleReconnect: transient)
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
        let result = registry.replacePin(deviceID: write.deviceID, expected: write.expected, identityKey: write.identityKey, name: write.name,
                                         verifiedPlatform: write.verifiedPlatform)
        switch result {
        case let .created(id), let .refreshed(id), let .replaced(id):
            tlsSessions?.abort(peer: id)   // nothing authenticated with an older pin continues
            if let other = peers.session(for: id) { endSession(other, scheduleReconnect: false) }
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
        if let rollback { rollbackTlsPairingPin(rollback) }
    }

    /// The phone never confirmed a pin this Mac wrote at Accept: it is removed again with an ordinary Forget (decisions.md "Pin lifecycle").
    private func rollbackTlsPairingPin(_ deviceID: String) {
        NSLog("QR tls pairing not confirmed by the phone: removing the pin peer=%@", String(deviceID.prefix(8)))
        diagnostics.record(category: "qr", event: "pin_rolled_back", outcome: "no_done", peer: deviceID)
        _ = trustLifecycle.forget(deviceID)
        trustedDeviceIDs = registry.trustedDeviceIDs
    }

    private func startListener() {
        diagnostics.record(category: "transport", event: "listener_started")
        do {
            let listener = try NWListener(using: .tcp, on: 42_458)
            listener.newConnectionHandler = { [weak self] connection in
                DispatchQueue.main.async { self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] newState in
                if case let .failed(error) = newState {
                    NSLog("PAIRING listener failed error=%@", String(describing: error))
                    DispatchQueue.main.async {
                        self?.diagnostics.record(category: "link", event: "listener_down", outcome: LinkReason.localError.token)
                        self?.retryShadow.localFault()
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            diagnostics.record(category: "link", event: "listener_down", outcome: LinkReason.localError.token)
            retryShadow.localFault()
            failureMessage = "Could not start pairing listener"
            refreshState()
        }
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

    private func accept(_ connection: NWConnection) {
        // A new socket is pending until it says which device it is (pairing.offer). Duplicate
        // protection is then applied per deviceId, so it can never displace another device's session.
        NSLog("CONNECT accepting incoming connection")
        diagnostics.record(category: "connect", event: "incoming_accepted")
        let current = Session(connection: connection, peerName: "\(ProductName.display) device")
        current.remoteHost = Self.remoteHostString(connection)
        current.initiatedLocally = false
        admitIncoming(from: current.remoteHost)
        peers.addPending(current, initiatedLocally: false, expectedDeviceID: nil)
        scheduleConnectionTimeout(for: current)
        configure(current, onReady: {})
    }

    private func configure(_ current: Session, onReady: @escaping () -> Void) {
        wireHandlers(current)
        configureConnection(current, onReady: onReady)
    }

    /// The message and failure handlers of a session, whichever transport carries it.
    private func wireHandlers(_ current: Session) {
        current.onQrMessage = { [weak self, weak current] message in
            guard let self, let current else { return }
            self.receiveQr(message, in: current)
        }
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

    /// The V1 socket's state machine (a TLS session arrives authenticated and has none).
    private func configureConnection(_ current: Session, onReady: @escaping () -> Void) {
        current.connection.stateUpdateHandler = { [weak self, weak current] newState in
            DispatchQueue.main.async {
                guard let self, let current else { return }
                current.lastTransportState = transportStateToken(newState)
                switch newState {
                case .ready:
                    NSLog("TRANSPORT connected")
                    current.transportReady = true
                    if current.initiatedLocally {
                        self.diagnostics.record(category: "connect", event: "tcp_connected", peer: current.expectedDeviceID,
                                                attempt: current.shadowAttempt,
                                                data: ["route": attemptRoute(current.connection.currentPath, evidence: "connected_path").type])
                    }
                    if let peer = current.expectedDeviceID, let attempt = current.shadowAttempt {
                        self.retryShadow.attemptTransport(peer, attempt: attempt)
                        self.retryShadow.attemptRoute(peer, attempt: attempt, route: attemptRoute(current.connection.currentPath, evidence: "connected_path"))
                    }
                    current.receive()
                    onReady()
                case let .failed(error):
                    NSLog("TRANSPORT connection failed error=%@", String(describing: error))
                    current.lastError = error
                    // A failed TCP connect is not a protocol error and not the loss of a session.
                    // Only our own dial that never connected is a TCP connect failure; an accepted
                    // (incoming) connection or an established one failing is a transport failure.
                    let connectFailure = current.initiatedLocally && !current.transportReady
                    self.diagnostics.record(category: connectFailure ? "connect" : "transport",
                                            event: connectFailure ? "tcp_failed" : (current.initiatedLocally ? "failed" : "incoming_failed"),
                                            outcome: classifyConnectFailure(error).token, peer: current.expectedDeviceID,
                                            attempt: current.shadowAttempt, data: ["error": nwErrorToken(error)])
                    if let peer = current.expectedDeviceID, let attempt = current.shadowAttempt, !current.transportReady {
                        self.retryShadow.attemptRoute(peer, attempt: attempt, route: attemptRoute(current.connection.currentPath, evidence: "attempt_path"))
                    }
                    current.onFailure?()
                case .cancelled:
                    NSLog("TRANSPORT connection cancelled")
                    current.onFailure?()
                case let .waiting(error) where localNetworkPermissionDenied(error):
                    guard self.peers.contains(current) else { return }
                    self.failureMessage = "Local Network access is off. Enable \(ProductName.display) in System Settings → Privacy & Security → Local Network."
                    self.endSession(current, scheduleReconnect: false)
                    self.diagnostics.record(category: "transport", event: "local_network_denied", outcome: "permission_required")
                case let .waiting(error):
                    // CONNECTIVITY DIAGNOSTICS V1: keep why the connect is waiting (e.g. host
                    // unreachable) so a later connection timeout reports the real cause.
                    if current.lastError.map(nwErrorToken) != nwErrorToken(error) {
                        self.diagnostics.record(category: "connect", event: "waiting", outcome: classifyConnectFailure(error).token,
                                                peer: current.expectedDeviceID, attempt: current.shadowAttempt,
                                                data: ["error": nwErrorToken(error)])
                    }
                    current.lastError = error
                    if let peer = current.expectedDeviceID, let attempt = current.shadowAttempt, !current.transportReady {
                        self.retryShadow.attemptRoute(peer, attempt: attempt, route: attemptRoute(current.connection.currentPath, evidence: "attempt_path"))
                    }
                    NSLog("TRANSPORT connection state=%@", String(describing: newState))
                default:
                    // DIAGNOSTIC (temporary, logging only): otherwise-unlogged NWConnection state
                    // transitions (.setup, .preparing, other .waiting cases), to see whether the
                    // connection lingers in an intermediate state around a phone screen lock.
                    NSLog("TRANSPORT connection state=%@", String(describing: newState))
                }
            }
        }
        current.connection.start(queue: .main)
    }

    /// Ends exactly one session. Other devices' sessions are untouched; single-peer feature state
    /// is reset only when this was the routed (active) session.
    private func endSession(_ current: Session, scheduleReconnect: Bool) {
        if qrLockedSession === current {
            qrLockedSession = nil
            qrResponder.sessionEnded(ObjectIdentifier(current))
            qrPublish()
        }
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
            ]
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
        // ENDPOINT REFRESH: our own dial ended before TCP connected (e.g. stuck resolving a hostname
        // the peer no longer uses - Android picks a new mDNS hostname after a network change and the
        // browser reports nothing). Discovery resolves that service again, so the next attempt the
        // existing backoff makes uses the current host. Retry timing and selection are unchanged.
        if shouldRefreshEndpoint(scheduleReconnect: scheduleReconnect, initiatedLocally: current.initiatedLocally,
                                 transportReady: current.transportReady),
           let target = identifiedDeviceID ?? current.expectedDeviceID,
           let serviceName = registry.endpoints(for: target).first(where: { $0.host == current.remoteHost })?.serviceName,
           let discovery {
            diagnostics.record(category: "reconnect", event: "endpoint_refresh", outcome: endReason, peer: target,
                               attempt: current.shadowAttempt, data: ["nwState": current.lastTransportState])
            discovery.refresh(serviceName: serviceName)
        }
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
        if let verifying = peers.verifyingSession, let code = verifying.code {
            next = .verification(peerName: verifying.peerName, code: code)
        } else if let current = activeSession, peers.phase(of: current) == .connected {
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

    /// F15: how long a verification code stays on screen before the pairing attempt is dropped.
    static let verificationTimeout: TimeInterval = 120
    /// UX only (CompletionGate): how long a verified device gets to send its feature state.
    static let featureStateGrace: TimeInterval = 3
    /// `pairing.cancel` status: the sender lost its own security key (it is in recovery). Only a hint
    /// for the other device's list; it changes no trust.
    static let identityLostStatus = "identity_lost"

    /// Protocol messages owned by the Core; everything else belongs to a feature.
    private static let coreMessageKinds: Set<String> = [
        "pairing.offer", "pairing.answer", "pairing.confirm", "pairing.cancel",
        "heartbeat.ping", "heartbeat.pong", "features.update",
    ]

    /// MD-3: features that address devices explicitly; consumed from every connected session.
    private static let deviceAddressedMessageKinds: Set<String> = [
        "ping.request", "ping.ack", "find.start", "find.stop", "find.started", "find.stopped",
        // MD-4c: telemetry is per peer in both directions.
        "battery.update", "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
        // MD-5: clipboard is sent to and accepted from an explicit peer.
        "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
        // PROD-16 (security review S1): the phone the windows show answers on its own session,
        // routed or not; receivePhoneApps accepts only that phone.
        "phone.page", "phone.changed", "sms.sent", "phone.media",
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

    // TLS STEP 2 (plan/tls-clean-roadmap.md): the one place a received feature payload is opened. Today it is the V1
    // AES-GCM payload under the session key; with TLS it becomes the plain payload and no handler changes. Session and
    // state checks stay with the caller, in the order they had.

    /// Accepts the message id once (replay) and returns the payload; nil without a session key, for a replayed id or for
    /// a payload that does not open.
    private func openPayload(_ message: PairingMessage, id: String, in current: Session) -> Data? {
        guard current.isTls || current.pairingKey != nil, current.acceptMessageID(id) else { return nil }
        return decryptPayload(message, in: current)
    }

    /// The payload alone, for the callers that accept the message id themselves (clipboard retransmission, file chunks).
    private func decryptPayload(_ message: PairingMessage, in current: Session) -> Data? {
        current.isTls ? openPlainPayload(message) : openFeaturePayload(message, key: current.pairingKey)
    }

    /// The one place an outgoing feature payload becomes a message (V1: sealed with the session key). Nil without a session
    /// key or when sealing fails.
    private func sealedMessage(_ kind: String, payload: Data, in session: Session, messageID: String = UUID().uuidString.lowercased(),
                               transferID: String? = nil) -> PairingMessage? {
        if session.isTls { return plainFeatureMessage(kind, payload: payload, sessionID: session.id, messageID: messageID, transferID: transferID) }
        guard let key = session.pairingKey else { return nil }
        return sealFeatureMessage(kind, payload: payload, sessionID: session.id, key: key, messageID: messageID, transferID: transferID)
    }

    private func receive(_ message: PairingMessage, in current: Session) {
        // QR Pairing v1 §7.1, checked before HandshakeGate and routing: a session in mode `qr` accepts
        // only qrpair.* messages, and a qrpair.* line the strict decoder refused is never handled.
        if current.qrMode || message.kind.hasPrefix("qrpair.") {
            NSLog("PAIRING qr mode rule: closing session (kind=%@)", String(message.kind.prefix(24)))
            // §6.3 step 2: a refused qrpair line gets `reject: failed` (not counted); a legacy message in
            // mode `qr` fails the locked session the same way.
            performQr(.close(current.qrMode || current.remoteDeviceID.isEmpty ? .failed : nil), on: current,
                      handshakeID: current.qrMode ? current.id : message.sessionId)
            return
        }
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
            case "pairing.offer":
                // F12: never on a session that is already identified (no re-keying after authentication).
                guard handshakeVerdict(message, in: current) == .accept,
                      HandshakeGate.hasRequiredFields(kind: message.kind, deviceId: message.deviceId, publicKey: message.publicKey),
                      let publicKey = message.publicKey,
                      let remoteDeviceID = message.deviceId else { throw PairingError.invalidMessage }
                // QR §8.2 item 1: a legacy offer is only the reconnect of a pinned device. A new pairing
                // exists only over QR: refused here, before identify, a key or an answer, whatever
                // platform the peer claims (item 3).
                guard registry.identityKey(for: remoteDeviceID) != nil else {
                    NSLog("PAIRING legacy offer from an unpaired device refused (pair over QR)")
                    current.closeReason = .authError
                    endSession(current, scheduleReconnect: false)
                    return
                }
                // Without its own key this Mac presents nothing; it only says why, so the device can tell
                // its user instead of retrying in silence.
                if identity.recoveryReason != nil {
                    current.send(PairingMessage(kind: "pairing.cancel", sessionId: message.sessionId, status: Self.identityLostStatus))
                    endSession(current, scheduleReconnect: false)
                    return
                }
                current.id = message.sessionId
                current.peerName = message.deviceName ?? "\(ProductName.display) device"
                guard identify(current, as: remoteDeviceID) else { return }
                current.remoteDeviceID = remoteDeviceID
                current.remoteEphemeralKey = publicKey
                current.peerSaysPaired = message.paired
                let key = P256.KeyAgreement.PrivateKey()
                current.privateKey = key
                current.localEphemeralKey = key.publicKey.x963Representation.base64EncodedString()
                let material = try pairingMaterial(privateKey: key, remoteKey: publicKey, sessionID: current.id)
                current.code = material.code
                current.pairingKey = material.key
                current.send(PairingMessage(
                    kind: "pairing.answer",
                    sessionId: current.id,
                    deviceId: deviceID,
                    deviceName: deviceName,
                    publicKey: current.localEphemeralKey,
                    paired: registry.identityKey(for: remoteDeviceID) != nil
                ))
                authenticateOrPrompt(current)
            case "pairing.answer":
                guard handshakeVerdict(message, in: current) == .accept,
                      HandshakeGate.hasRequiredFields(kind: message.kind, deviceId: message.deviceId, publicKey: message.publicKey),
                      let key = current.privateKey,
                      let publicKey = message.publicKey,
                      let remoteDeviceID = message.deviceId else { throw PairingError.invalidMessage }
                // QR §8.2 / L10: the answer comes from exactly the pinned device this Mac dialled.
                guard registry.identityKey(for: remoteDeviceID) != nil, current.expectedDeviceID == remoteDeviceID else {
                    NSLog("PAIRING legacy answer from another or an unpaired device refused")
                    current.closeReason = .authError
                    endSession(current, scheduleReconnect: false)
                    return
                }
                guard identify(current, as: remoteDeviceID) else { return }
                current.peerName = message.deviceName ?? current.peerName
                current.remoteDeviceID = remoteDeviceID
                current.remoteEphemeralKey = publicKey
                current.peerSaysPaired = message.paired
                let material = try pairingMaterial(privateKey: key, remoteKey: publicKey, sessionID: current.id)
                current.code = material.code
                current.pairingKey = material.key
                authenticateOrPrompt(current)
            case "pairing.confirm":
                switch handshakeVerdict(message, in: current) {
                case .accept: break
                case .ignore: return
                case .reject: throw PairingError.invalidMessage
                }
                guard let pairingKey = current.pairingKey,
                      let remoteID = message.deviceId,
                      let identityKey = message.identityKey,
                      let proof = message.proof,
                      let signature = message.signature else {
                    current.closeReason = .authError
                    throw PairingError.invalidMessage
                }
                let authenticated = verifyConfirmationProof(proof, key: pairingKey, sessionID: current.id,
                                                            deviceID: remoteID, identityKey: identityKey)
                    && verifySignature(signature, identityKey: identityKey, data: authTranscript(current))
                switch ConfirmGate.decide(sessionDeviceID: current.remoteDeviceID, confirmDeviceID: remoteID,
                                          evaluation: registry.evaluate(deviceID: remoteID, identityKey: identityKey),
                                          authenticated: authenticated) {
                case .accept:
                    break
                case .reject:
                    current.closeReason = .authError
                    throw PairingError.invalidMessage
                case .blocked:
                    // A pin never changes over the network: the device stays blocked until the user
                    // forgets it here. Nothing it sends can lead to a prompt or a replacement.
                    current.closeReason = .authError
                    current.shadowIdentityMismatch = true // R3a: a proven pinned-key mismatch
                    NSLog("IDENTITY peer=%@ proved a key other than its pin; blocked", String(remoteID.prefix(8)))
                    if blockedDeviceIDs.insert(remoteID).inserted { refreshState() }
                    throw PairingError.invalidMessage
                }
                current.remoteIdentityKey = identityKey
                current.remoteConfirmed = true
                completeIfConfirmed(current)
            case "pairing.cancel":
                // The paired device this Mac dialled lost its own key: a hint for the list, no trust change.
                if message.status == Self.identityLostStatus, current.initiatedLocally, message.sessionId == current.id,
                   let peer = current.expectedDeviceID, registry.identityKey(for: peer) != nil, peers.phase(of: current) != .connected {
                    NSLog("PAIRING peer=%@ says it lost its security key", String(peer.prefix(8)))
                    if peerIdentityLostDeviceIDs.insert(peer).inserted { refreshState() }
                    endSession(current, scheduleReconnect: true)
                    return
                }
                // F14: a cancel ends only a handshake in progress, never a connected session.
                guard handshakeVerdict(message, in: current) == .accept else { return }
                endSession(current, scheduleReconnect: false)
                refreshState()
            case "features.update":
                // Before .connected only while waiting for exactly this (CompletionGate).
                guard peers.phase(of: current) == .connected || current.completion.holding,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = try? JSONDecoder().decode(FeatureStatePayload.self, from: plaintext),
                      payload.version == 1,
                      BridgeyFeature.allCases.filter(featureEnabledByLegacyPeer).allSatisfy({ payload.features[$0.rawValue] != nil }) else {
                    throw PairingError.invalidMessage
                }
                if current.completion.peerFeatureState() { completeIfConfirmed(current) }
                // Core: every session keeps its own real negotiated capabilities.
                let capabilities = Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map {
                    ($0.rawValue, payload.features[$0.rawValue] ?? false)
                })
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
                if previousCapabilities?[BridgeyFeature.notifications.rawValue] != false,
                   capabilities[BridgeyFeature.notifications.rawValue] == false {
                    let peerID = current.remoteDeviceID
                    removeAllRemoteNotifications(reason: "peer_feature_off") { $0 == peerID }
                }
                // MD-6: this peer's transfers stop when it turns file transfer off; others continue.
                if previousCapabilities?[BridgeyFeature.files.rawValue] == true,
                   capabilities[BridgeyFeature.files.rawValue] == false {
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
                if capabilities[BridgeyFeature.ping.rawValue] == false, pings.deviceEnded(current.remoteDeviceID) {
                    setTransientPingStatus("Ping is turned off on \(current.peerName)")
                }
                if capabilities[BridgeyFeature.findDevice.rawValue] == false, find.deviceEnded(current.remoteDeviceID) {
                    stopMacSound()
                }
            case "webcam.state":
                receiveWebcamState(message, current: current)
            case "phone.page", "phone.changed", "sms.sent", "phone.media":
                receivePhoneApps(message, current: current)
            case "screenshare.remoteStartResult":
                NSLog("REMOTE_START result from Android: %@", message.status ?? "unknown")
            case "ping.request":
                try receivePing(message, in: current)
            case "ping.ack":
                receivePingAcknowledgement(message, in: current)
            case "clipboard.update", "clipboard.rich":
                // MD-5: accepted from any connected peer the clipboard is offered with (direction and
                // its own grant, checked below); the sender is the session it arrived on, never the
                // routed peer. Unauthenticated sessions get no clipboard.rejected reply.
                guard let senderID = peers.connectedDeviceID(of: current),
                      message.sessionId == current.id,
                      let messageID = message.messageId else {
                    throw PairingError.invalidMessage
                }
                let senderAccepted = device(senderID).map {
                    ClipboardReceiveAction.acceptsSender($0.profile, receiver: localProfile)
                } ?? false
                guard senderAccepted, featureEnabled(.clipboard, current: current) else {
                    current.send(PairingMessage(
                        kind: "clipboard.rejected",
                        sessionId: current.id,
                        messageId: messageID
                    ))
                    sendFeatureState()
                    return
                }
                // A retransmission (the sender retried before our ack arrived) is acknowledged again,
                // not applied twice and not treated as a protocol error.
                guard ClipboardReceiveAction.forMessage(isNewMessageID: current.acceptMessageID(messageID)) == .apply else {
                    current.send(PairingMessage(kind: "clipboard.ack", sessionId: current.id, messageId: messageID))
                    return
                }
                guard let plaintext = decryptPayload(message, in: current) else {
                    throw PairingError.invalidMessage
                }
                let text: String
                let html: String?
                if message.kind == "clipboard.rich" {
                    guard let payload = try? JSONDecoder().decode(RichClipboardContent.self, from: plaintext),
                          let content = payload.validated() else { throw PairingError.invalidMessage }
                    text = content.text
                    html = content.html
                } else {
                    guard let decoded = String(data: plaintext, encoding: .utf8),
                          clipboardTextFits(decoded) else { throw PairingError.invalidMessage }
                    text = decoded
                    html = nil
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                if let html { NSPasteboard.general.setData(Data(html.utf8), forType: .html) }
                diagnostics.record(category: "clipboard", event: html == nil ? "text_received" : "rich_received")
                NSLog("PLUGIN clipboard received")
                noteClipboardArrival(from: senderID)
                current.send(PairingMessage(kind: "clipboard.ack", sessionId: current.id, messageId: messageID))
            case "clipboard.ack":
                guard let sender = peers.connectedDeviceID(of: current), let messageID = message.messageId else { return }
                finishClipboardSend(ClipboardSends.Key(deviceID: sender, messageID: messageID), success: true,
                                    status: "Delivered to \(displayName(sender))") {
                    $0.acknowledge(messageID: messageID, from: sender)
                }
                NSLog("PLUGIN clipboard acknowledged")
            case "clipboard.rejected":
                guard let sender = peers.connectedDeviceID(of: current), let messageID = message.messageId else { return }
                finishClipboardSend(ClipboardSends.Key(deviceID: sender, messageID: messageID), success: false,
                                    status: "Clipboard is turned off on \(displayName(sender))") {
                    $0.reject(messageID: messageID, from: sender)
                }
            case "find.start":
                try receiveFindCommand(message, in: current, start: true)
            case "find.stop":
                try receiveFindCommand(message, in: current, start: false)
            case "find.started":
                try receiveFindAcknowledgement(message, in: current, started: true)
            case "find.stopped":
                try receiveFindAcknowledgement(message, in: current, started: false)
            case "battery.update":
                guard featureEnabled(.battery, current: current) else { return }
                guard let sender = peers.connectedDeviceID(of: current),
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = try? JSONDecoder().decode(BatteryPayload.self, from: plaintext),
                      (0...100).contains(payload.level) else {
                    throw PairingError.invalidMessage
                }
                telemetry.update(sender) { $0.battery = RemoteBatteryStatus(level: payload.level, isCharging: payload.isCharging) }
                NSLog("PLUGIN battery received level=%d charging=%@", payload.level, String(payload.isCharging))
            case "telemetry.update":
                // Not gated by a single telemetry feature here - each field block below
                // independently checks its own Settings toggle. MD-4c: values belong to the sender.
                guard let sender = peers.connectedDeviceID(of: current),
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = try? JSONDecoder().decode(TelemetryPayload.self, from: plaintext) else {
                    throw PairingError.invalidMessage
                }
                guard applyTelemetryUpdate(payload, from: sender, enabled: { featureEnabled($0, current: current) }) else {
                    throw PairingError.invalidMessage
                }
            case "telemetry.subscribe":
                guard let sender = peers.connectedDeviceID(of: current), message.sessionId == current.id else { return }
                telemetrySubscribed(by: sender)
            case "telemetry.unsubscribe":
                guard let sender = peers.connectedDeviceID(of: current), message.sessionId == current.id else { return }
                telemetryUnsubscribed(by: sender)
            case "notifications.post":
                guard let sender = notificationSender(current) else { return }
                guard message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = RemoteNotificationPayload.parse(plaintext) else {
                    throw PairingError.invalidMessage
                }
                receiveRemoteNotificationPost(payload, deviceID: sender)
            case "notifications.remove":
                guard let sender = notificationSender(current),
                      let reference = try receiveNotificationReference(message, in: current) else { return }
                receiveRemoteNotificationRemoval(reference.notificationId, deviceID: sender)
            case "notifications.sync":
                guard let sender = notificationSender(current) else { return }
                guard message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = try? JSONDecoder().decode(NotificationSyncPayload.self, from: plaintext),
                      isValidNotificationSyncPayload(payload) else {
                    throw PairingError.invalidMessage
                }
                // Identity and cleanup stay scoped to the authenticated sender: an empty sync (the
                // phone moved its notifications to another Mac) removes only this phone's copies.
                if let snapshot = notificationSyncAssembler.add(payload, deviceID: sender) {
                    applyNotificationEvent(.snapshot(deviceID: sender, notificationIDs: snapshot))
                    // The projection follows: whatever NC still has of this phone and the domain does not show goes.
                    clearDeliveredRemoteNotifications(reason: "sync") { $0 == sender }
                    recordResyncVerified("notifications", sender: sender, in: current)
                }
            case "calls.started", "calls.confirmation_required", "calls.rejected":
                receiveCallAnswer(kind: message.kind, requestID: message.messageId, from: current.remoteDeviceID)
            case "calls.state":
                guard featureEnabled(.calls, current: current) else { return }
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = try? JSONDecoder().decode(CallStatePayload.self, from: plaintext),
                      payload.version == 1,
                      UUID(uuidString: payload.callId) != nil,
                      isKnownRemoteCallState(payload.state),
                      payload.callerName.utf8.count <= 128,
                      payload.callerNumber.utf8.count <= 64 else {
                    throw PairingError.invalidMessage
                }
                updateRemoteCallFromTelecom(payload, deviceID: current.remoteDeviceID)
            case "calls.action.ack":
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = try? JSONDecoder().decode(CallActionAckPayload.self, from: plaintext),
                      payload.version == 1 else {
                    throw PairingError.invalidMessage
                }
                // Only surface a failure for the call currently displayed; an ack for a call
                // that already ended or was replaced is a normal race, not worth reporting.
                if !payload.accepted, remoteCall?.notificationID == payload.callId {
                    setTransientCallStatus("Android could not \(payload.action) the call")
                }
            case "media.remote.state":
                guard let sender = mediaRemoteSender(current) else { return }
                guard message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = MediaRemoteStatePayload.parse(plaintext) else {
                    throw PairingError.invalidMessage
                }
                sessionNoLongerSuspect(sender) // something arrived over this TCP session: it reaches the phone
                if mediaRemote.receive(payload, from: sender) {
                    mediaFlowedOverTCP.insert(sender)
                    mediaHeldOverBle = nil // TCP media again (this phone back, or another phone took over)
                }
                recordFirstMediaState(sender: sender, in: current)
            case "media.remote.action.ack":
                guard let sender = mediaRemoteSender(current), sender == mediaRemote.deviceID else { return }
                guard message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let payload = MediaRemoteActionAckPayload.parse(plaintext) else {
                    throw PairingError.invalidMessage
                }
                mediaRemote.receiveAck(payload)
            case "video.offer", "video.accept", "video.reject", "video.stop",
                 "input.offer", "input.accept", "input.reject", "input.stop":
                receiveVideoChannelMessage(message, current: current)
            // MD-6: files.* is accepted from any connected peer and every transfer belongs to the
            // authenticated sender: it is looked up as (sender deviceId, transferId), never by
            // transferId alone and never via the routed peer.
            case "files.offer":
                guard let senderID = peers.connectedDeviceID(of: current),
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let offer = try? JSONDecoder().decode(FileOfferPayload.self, from: plaintext),
                      UUID(uuidString: offer.transferId) != nil,
                      !offer.name.isEmpty,
                      offer.size >= 0,
                      offer.size <= 10 * 1024 * 1024 * 1024,
                      Data(base64Encoded: offer.sha256)?.count == 32 else {
                    throw PairingError.invalidMessage
                }
                // A files.offer carrying an assetKey is a Photo Sync send: gated by its own
                // feature flag and routed to the dedicated sync folder instead of the general
                // receive folder, with a dedup check against that folder's sync index.
                let requiredFeature: BridgeyFeature = offer.assetKey != nil ? .photoSync : .files
                // Mac <-> Mac transfers additionally need this Mac's opt-in (off by default).
                let senderAllowed = device(senderID).map {
                    FileTransferPolicy.allows(local: localProfile.platform, peer: $0.platform, macToMacEnabled: settings.macToMacFilesEnabled)
                } ?? false
                guard senderAllowed, featureEnabled(requiredFeature, current: current) else {
                    current.send(PairingMessage(
                        kind: "files.rejected",
                        sessionId: current.id,
                        transferId: offer.transferId
                    ))
                    sendFeatureState()
                    return
                }
                let key = FileTransferKey(deviceID: senderID, transferID: offer.transferId)
                guard !incomingFiles.contains(key) else { throw PairingError.invalidMessage }
                let directoryAccess = offer.assetKey != nil ? settings.syncDirectoryAccess() : settings.receiveDirectoryAccess()
                if let assetKey = offer.assetKey, settings.isAssetSynced(assetKey, directory: directoryAccess.url) {
                    current.send(PairingMessage(
                        kind: "files.rejected",
                        sessionId: current.id,
                        transferId: offer.transferId
                    ))
                    return
                }
                let transfer = try IncomingFileTransfer(offer: offer, directoryAccess: directoryAccess, origin: displayName(senderID))
                incomingFiles.insert(transfer, for: key)
                if let assetKey = offer.assetKey {
                    incomingSyncAssets[key] = (assetKey, offer.mimeType.hasPrefix("video/"))
                }
                beginFileTransferUI()
                let status = FileTransferText.receiving(transfer.displayName, from: displayName(senderID), progress: transfer.progressStatus(force: true)!)
                fileTransferStatus = status
                updateFileTransfer(key, name: transfer.displayName, status: status, active: true, outgoing: false)
                current.send(PairingMessage(
                    kind: "files.accept",
                    sessionId: current.id,
                    transferId: offer.transferId
                ))
                NSLog("PLUGIN file accepted name=%@ size=%lld from=%@", transfer.displayName, offer.size, String(senderID.prefix(8)))
            case "files.chunk":
                guard let senderID = peers.connectedDeviceID(of: current) else { throw PairingError.invalidMessage }
                if let transferID = message.transferId {
                    let key = FileTransferKey(deviceID: senderID, transferID: transferID)
                    if !incomingFiles.contains(key), cancelledFileTransfers.contains(key) { return }
                }
                guard message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let transferID = message.transferId,
                      let sequence = message.sequence,
                      let transfer = incomingFiles[FileTransferKey(deviceID: senderID, transferID: transferID)],
                      let chunk = decryptPayload(message, in: current) else {
                    throw PairingError.invalidMessage
                }
                try transfer.append(chunk, sequence: sequence)
                // Cumulative files.chunk.ack (files.v1 flow control): a Mac sender keeps at most 64
                // chunks unacknowledged. Android senders ignore it.
                current.send(PairingMessage(
                    kind: "files.chunk.ack",
                    sessionId: current.id,
                    transferId: transferID,
                    sequence: sequence
                ))
                if let progress = transfer.progressStatus() {
                    let key = FileTransferKey(deviceID: senderID, transferID: transferID)
                    let status = FileTransferText.receiving(transfer.displayName, from: displayName(senderID), progress: progress)
                    fileTransferStatus = status
                    updateFileTransfer(key, name: transfer.displayName, status: status, active: true, outgoing: false)
                }
            case "files.complete":
                guard let senderID = peers.connectedDeviceID(of: current),
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      let plaintext = openPayload(message, id: messageID, in: current),
                      let completion = try? JSONDecoder().decode(FileCompletePayload.self, from: plaintext) else {
                    throw PairingError.invalidMessage
                }
                let key = FileTransferKey(deviceID: senderID, transferID: completion.transferId)
                guard let transfer = incomingFiles.remove(key) else {
                    if cancelledFileTransfers.contains(key) { return }
                    throw PairingError.invalidMessage
                }
                let syncAsset = incomingSyncAssets.removeValue(forKey: key)
                do {
                    let destination = try transfer.finish(expectedHash: completion.sha256)
                    if let syncAsset {
                        settings.markAssetSynced(syncAsset.assetKey, directory: destination.deletingLastPathComponent())
                        let destinationMode = settings.syncDestination
                        if destinationMode.savesToPhotosLibrary {
                            PhotosImport.importAsset(at: destination, isVideo: syncAsset.isVideo) { success in
                                if !success {
                                    NSLog("PLUGIN photo sync: %@ was not added to Photos", destination.lastPathComponent)
                                } else if !destinationMode.savesToFolder {
                                    try? FileManager.default.removeItem(at: destination)
                                }
                            }
                        }
                    }
                    let folder = destination.deletingLastPathComponent().path
                    let status = FileTransferText.received(transfer.displayName, from: displayName(senderID), folder: folder)
                    fileTransferStatus = status
                    updateFileTransfer(key, name: transfer.displayName, status: status, active: false, outgoing: false)
                    current.send(PairingMessage(
                        kind: "files.complete.ack",
                        sessionId: current.id,
                        transferId: completion.transferId
                    ))
                    if syncAsset == nil { notifyReceivedFile(destination, from: senderID) }
                    NSLog("PLUGIN file received name=%@ from=%@", transfer.displayName, String(senderID.prefix(8)))
                } catch {
                    transfer.cancel()
                    fileTransferStatus = "File verification failed"
                    markFileTransferFinished(key, status: "File verification failed")
                    throw error
                }
            case "files.accept":
                guard let senderID = peers.connectedDeviceID(of: current) else { throw PairingError.invalidMessage }
                if let transferID = message.transferId {
                    let key = FileTransferKey(deviceID: senderID, transferID: transferID)
                    if !outgoingFiles.contains(key), cancelledFileTransfers.contains(key) { return }
                }
                guard message.sessionId == current.id,
                      let transferID = message.transferId,
                      let transfer = outgoingFiles[FileTransferKey(deviceID: senderID, transferID: transferID)],
                      transfer.beginSending() else {
                    throw PairingError.invalidMessage
                }
                let key = FileTransferKey(deviceID: senderID, transferID: transferID)
                let peerName = displayName(senderID)
                updateFileTransfer(key, name: transfer.displayName, status: FileTransferText.sending(transfer.displayName, to: peerName), active: true, outgoing: true)
                transfer.send(
                    through: current,
                    key: current.pairingKey,
                    peerName: peerName,
                    status: { [weak self] value in
                        guard let self, self.outgoingFiles[key] === transfer,
                              !transfer.isCancelled,
                              !self.cancelledFileTransfers.contains(key) else { return }
                        self.fileTransferStatus = value
                        self.updateFileTransfer(key, name: transfer.displayName, status: value, active: true, outgoing: true)
                    },
                    completion: { [weak self, weak current] result in
                        // Only this peer's own session counts - the routed peer is irrelevant.
                        guard let self, let current, self.peers.connectedSession(for: senderID) === current else { return }
                        switch result {
                        case let .success(completion):
                            guard !transfer.isCancelled,
                                  self.outgoingFiles[key] === transfer,
                                  !self.cancelledFileTransfers.contains(key) else { return }
                            current.send(completion)
                        case .failure:
                            guard self.outgoingFiles[key] === transfer else { return }
                            self.outgoingFiles.remove(key)
                            let status = transfer.isCancelled ? "Transfer cancelled" : "File transfer to \(peerName) failed"
                            self.fileTransferStatus = status
                            self.markFileTransferFinished(key, status: status)
                            if !transfer.isCancelled { self.fileSendFailed("\(transfer.displayName) was not sent to \(peerName)", to: senderID) }
                        }
                    }
                )
            case "files.rejected":
                guard let senderID = peers.connectedDeviceID(of: current),
                      let transferID = message.transferId else { return }
                let key = FileTransferKey(deviceID: senderID, transferID: transferID)
                guard let transfer = outgoingFiles.remove(key) else { return }
                transfer.cancel()
                markTransferCancelled(key)
                let status = FileTransferText.turnedOff(on: displayName(senderID))
                markFileTransferFinished(key, status: status)
                fileSendFailed(status, to: senderID)
            case "files.complete.ack":
                guard let senderID = peers.connectedDeviceID(of: current),
                      let transferID = message.transferId else { return }
                let key = FileTransferKey(deviceID: senderID, transferID: transferID)
                guard let transfer = outgoingFiles.remove(key) else { return }
                outgoingFileSources.removeValue(forKey: key)
                let status = FileTransferText.saved(transfer.displayName, on: displayName(senderID))
                fileTransferStatus = status
                updateFileTransfer(key, name: transfer.displayName, status: status, active: false, outgoing: true)
                NSLog("PLUGIN file sent name=%@ to=%@", transfer.displayName, String(senderID.prefix(8)))
            case "files.cancel":
                guard let senderID = peers.connectedDeviceID(of: current),
                      let transferID = message.transferId else { return }
                let key = FileTransferKey(deviceID: senderID, transferID: transferID)
                // Only a transfer that exists is remembered as cancelled (a peer cannot flush the list).
                if incomingFiles.contains(key) || outgoingFiles.contains(key) { markTransferCancelled(key) }
                incomingFiles.remove(key)?.cancel()
                incomingSyncAssets.removeValue(forKey: key)
                let wasSending = outgoingFiles.remove(key).map { $0.cancel(); return true } ?? false
                let status = FileTransferText.cancelled(by: displayName(senderID))
                markFileTransferFinished(key, status: status)
                fileTransferStatus = status
                if wasSending { fileSendFailed(status, to: senderID) }
                current.send(PairingMessage(kind: "files.cancel.ack", sessionId: current.id, transferId: transferID))
                NSLog("PLUGIN file cancellation received transfer=%@", String(transferID.prefix(8)))
            case "files.cancel.ack":
                if let senderID = peers.connectedDeviceID(of: current), let transferID = message.transferId {
                    markFileTransferFinished(FileTransferKey(deviceID: senderID, transferID: transferID), status: "Transfer cancelled")
                }
            case "files.chunk.ack":
                if let senderID = peers.connectedDeviceID(of: current),
                   let transferID = message.transferId, let sequence = message.sequence {
                    outgoingFiles[FileTransferKey(deviceID: senderID, transferID: transferID)]?.acknowledge(sequence: sequence)
                }
            default:
                break
            }
        } catch {
            NSLog("PROTOCOL invalid message kind=%@ from peer=%@, closing that session", message.kind, String(current.remoteDeviceID.prefix(8)))
            // Protocol violations throw PairingError; anything else is local (e.g. writing a file).
            if current.closeReason == nil { current.closeReason = error is PairingError ? .protocolError : .localError }
            current.close()
            diagnostics.record(category: "protocol", event: "message_rejected", outcome: "session_closed")
        }
    }

    /// Mirrors the routed session's capabilities into today's single-peer feature state.
    private func applyRemoteFeatures(_ capabilities: [String: Bool]) {
        remoteFeatures = Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map {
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

    private func completeIfConfirmed(_ current: Session) {
        if current.localConfirmed && current.remoteConfirmed {
            let id = current.remoteDeviceID
            guard peers.deviceID(of: current) == id else { return }
            switch current.completion.bothConfirmed() {
            case .none:
                return
            case .hold:
                // Not shown as connected until the device accepts this Mac too (its feature state).
                current.privateKey = nil
                sendFeatureState(to: current)
                scheduleFeatureStateGrace(for: current)
                return
            case .complete:
                break
            }
            clearStatusMarks(of: id)
            current.timeoutWork?.cancel()
            // F12: the ephemeral private key is not needed once the session key exists.
            current.privateKey = nil
            // R3-7: a legacy completion whose trust write failed is never connected. A QR session's pin
            // was written by replacePin before it got here.
            if !current.qrPaired, !saveTrust(current),
               registry.evaluate(deviceID: id, identityKey: current.remoteIdentityKey ?? "") != .trusted {
                // (Also the pin was forgotten meanwhile: evaluate is no longer trusted, so it never connects.)
                NSLog("PAIRING could not store trust for peer=%@; not connecting", String(id.prefix(8)))
                failureMessage = "Couldn't save the pairing. Nothing was changed on this Mac."
                current.closeReason = .localError
                endSession(current, scheduleReconnect: false)
                refreshState()
                return
            }
            peers.markConnected(current)
            // QR §7.2 step 5 (Q-3): the Mac's features.update is its first message in the v1 session.
            if current.qrPaired { sendFeatureState(to: current) }
            sessionConnected(current, id: id)
        }
    }

    /// A device's status marks, also a left-over "still paired there" card (R5 / Q-4): it authenticated again.
    private func clearStatusMarks(of id: String) {
        blockedDeviceIDs.remove(id)
        forgottenThereDeviceIDs.remove(id)
        peerIdentityLostDeviceIDs.remove(id)
        stillPairedThere[id] = nil
        trustLifecycle.pairedAgain(deviceID: id) // A-5: by device, not by name; the list is the lifecycle's
    }

    /// Everything that follows a session becoming the device's connected one, whichever transport authenticated it
    /// (V1 completion, TLS registration).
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
        NSLog("PAIRING verified peer=%@ transport=%@", current.peerName, current.isTls ? "tls" : "v1")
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
            BridgeyFeature(rawValue: key).map { settings.isEnabled($0, for: deviceID) } ?? true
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
            BridgeyFeature(rawValue: key).map { settings.isEnabled($0, for: deviceID) } ?? true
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
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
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
        PeerDelivery.deliver(
            to: deviceID, kind: kind, deliveryClass: deliveryClass, peers: peers,
            transport: transportState(for: deviceID),
            viaSessionIndependent: { [weak self] in
                // BLE CONTROL PLANE: clipboard carries its messageId inside (BLE has no envelope).
                let plaintext = bleClipboardKinds.contains(kind) ? bleClipboardPlaintext(messageID: messageID, plaintext: payload) : payload
                guard let plaintext else { return false }
                return self?.bleCentral?.sendMessage(to: deviceID, kind: kind, plaintext: plaintext) ?? false
            }
        ) { session in
            guard let message = sealedMessage(kind, payload: payload, in: session, messageID: messageID) else { return false }
            session.send(message)
            return true
        }
    }

    private func emitLocalAuthorizationChanges(global: [BridgeyFeature: Bool], perDevice: [String: [BridgeyFeature: Bool]]) {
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
    private func sendFeatureState() {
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
        if previous?[BridgeyFeature.notifications.rawValue] != false, capabilities[BridgeyFeature.notifications.rawValue] == false {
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
        guard peers.phase(of: current) == .connected || current.completion.holding else { return }
        let features = PeerFeatureState.payload(for: current.remoteDeviceID) { [settings] in settings.isEnabled($0, for: $1) }
        guard let payload = try? JSONEncoder().encode(FeatureStatePayload(version: 1, features: features)),
              let message = sealedMessage("features.update", payload: payload, in: current) else { return }
        current.send(message)
    }

    private func markTransferCancelled(_ key: FileTransferKey) {
        cancelledFileTransfers.insert(key)
    }

    private func updateFileTransfer(_ key: FileTransferKey, name: String, status: String, active: Bool, outgoing: Bool) {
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

    private func markFileTransferFinished(_ key: FileTransferKey, status: String) {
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

    private func handshakeVerdict(_ message: PairingMessage, in current: Session) -> HandshakeGate.Verdict {
        HandshakeGate.verdict(
            kind: message.kind,
            phase: peers.phase(of: current),
            initiatedLocally: current.initiatedLocally,
            hasPairingKey: current.pairingKey != nil,
            remoteConfirmed: current.remoteConfirmed,
            sessionMatches: message.sessionId == current.id
        )
    }

    private func authenticateOrPrompt(_ current: Session) {
        let id = current.remoteDeviceID
        switch PairingAgreement.decide(pinnedHere: registry.identityKey(for: id) != nil, peerSaysPaired: current.peerSaysPaired) {
        case .forgottenThere:
            // Confirming automatically would show the device a code with nothing here to compare.
            NSLog("PAIRING peer=%@ no longer has this pairing; not confirming", String(id.prefix(8)))
            peerIdentityLostDeviceIDs.remove(id)
            if forgottenThereDeviceIDs.insert(id).inserted { refreshState() }
            current.closeReason = .authError
            endSession(current, scheduleReconnect: false)
            return
        case .stillPairedThere:
            // The device would confirm without a code: a code here would have nothing to compare with.
            NSLog("PAIRING peer=%@ still has an old pairing with this Mac; no code shown", String(id.prefix(8)))
            stillPairedThere[id] = current.peerName
            current.closeReason = .authError
            endSession(current, scheduleReconnect: false)
            refreshState()
            return
        case .reconnect:
            stillPairedThere[id] = nil
            current.confirmedAsPaired = true
            confirm(current)
            return
        case .newPairing:
            // QR §8.2: no legacy new pairing and no code prompt. Unreachable (unpinned offers and
            // answers are refused before identify); kept fail-closed.
            current.closeReason = .authError
            endSession(current, scheduleReconnect: false)
        }
    }

    private func authTranscript(_ current: Session) -> Data {
        let fields = current.initiatedLocally
            ? [deviceID, current.remoteDeviceID, current.localEphemeralKey, current.remoteEphemeralKey]
            : [current.remoteDeviceID, deviceID, current.remoteEphemeralKey, current.localEphemeralKey]
        return Data((["bridgey-auth-v1", current.id] + fields).joined(separator: "\0").utf8)
    }

    private func verifySignature(_ value: String, identityKey: String, data: Data) -> Bool {
        guard let publicData = Data(base64Encoded: identityKey),
              let signatureData = Data(base64Encoded: value),
              let publicKey = try? P256.Signing.PublicKey(x963Representation: publicData),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData) else { return false }
        return publicKey.isValidSignature(signature, for: data)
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
        let targets = ReconnectPlanner.discoveryDialTargets(
            localDeviceID: deviceID,
            trustedDeviceIDs: registry.trustedDeviceIDs,
            presence: registry.presence,
            endpointIndex: { [reconnectAttempts] in reconnectAttempts[$0, default: 0] },
            isBusy: { [peers, reconnectWork] in peers.isBusy($0) || reconnectWork[$0] != nil }
        )
        for target in targets {
            let name = registry.presence[target.deviceID]?.name ?? "\(ProductName.display) device"
            NSLog("RECONNECT discovery match peer=%@", name)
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

    /// Per-device reconnect backoff. One device's retries never affect another device.
    private func scheduleReconnect(_ deviceID: String) {
        let attempt = reconnectAttempts[deviceID, default: 0]
        let known = registry.endpoints(for: deviceID)
        // Retries rotate through a device's endpoints, so a stale advert cannot pin every attempt.
        guard let endpoint = (known.isEmpty ? nil : known[attempt % known.count]).map({ (host: $0.host, port: $0.port) })
                ?? lastEndpoints[deviceID].map({ (host: $0.host, port: $0.port) }) else {
            NSLog("RECONNECT skipped: no known endpoint for peer=%@", String(deviceID.prefix(8)))
            // Nothing else retries this peer until discovery sees it again.
            diagnostics.record(category: "reconnect", event: "stopped", outcome: "no_known_endpoint", peer: deviceID,
                               data: ["reconnectAttempts": attempt])
            return
        }
        reconnectWork[deviceID]?.cancel()
        // Jitter is added here (not inside reconnectDelay, which stays a pure, tested function)
        // so two devices racing to reconnect at the same moment don't stay in lockstep and keep
        // colliding on every subsequent retry.
        let delay = reconnectDelay(attempt: attempt) + TimeInterval.random(in: 0..<1)
        reconnectAttempts[deviceID] = attempt + 1
        let name = registry.device(deviceID)?.name ?? lastEndpoints[deviceID]?.name ?? "\(ProductName.display) device"
        NSLog("RECONNECT scheduling attempt to peer=%@ %@:%d in %.1fs", String(deviceID.prefix(8)), endpoint.host, endpoint.port, delay)
        diagnostics.record(category: "reconnect", event: "scheduled", peer: deviceID, attempts: attempt,
                           data: ["delayMs": Int64(delay * 1000), "endpointKind": classifyEndpoint(endpoint.host)])
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reconnectWork[deviceID] = nil
            guard !self.peers.isBusy(deviceID), self.registry.trustedDeviceIDs.contains(deviceID) else {
                self.diagnostics.record(category: "reconnect", event: "skipped",
                                        outcome: self.peers.isBusy(deviceID) ? "session_exists" : "not_trusted", peer: deviceID,
                                        data: ["trigger": RetryTrigger.backoff.rawValue, "reconnectAttempts": attempt])
                return
            }
            let current = self.registry.endpoints(for: deviceID)
            let target = (current.isEmpty ? nil : current[attempt % current.count]).map { (host: $0.host, port: $0.port) } ?? endpoint
            NSLog("RECONNECT attempting peer=%@ %@:%d", String(deviceID.prefix(8)), target.host, target.port)
            self.diagnostics.record(category: "reconnect", event: "attempt", peer: deviceID, attempts: attempt)
            self.dial(host: target.host, port: target.port, peerName: name, expectedDeviceID: deviceID, trigger: .backoff)
        }
        reconnectWork[deviceID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Times out a session that has not finished its handshake (verification waits for the user).
    private func scheduleConnectionTimeout(for current: Session) {
        current.timeoutWork?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.peers.contains(current) else { return }
            let phase = self.peers.phase(of: current)
            guard phase == nil || phase == .connecting else { return }
            NSLog("TRANSPORT connection timed out")
            self.diagnostics.record(category: "connect", event: current.transportReady ? "handshake_timeout" : "timeout",
                                    peer: current.expectedDeviceID ?? self.peers.deviceID(of: current), attempt: current.shadowAttempt,
                                    data: ["nwState": current.lastTransportState])
            // R3a attempt journal: a connect can time out without passing .waiting/.failed - read the
            // path it was using now, before the session (and its connection) is closed.
            if let peer = current.expectedDeviceID, let attempt = current.shadowAttempt, !current.transportReady {
                self.retryShadow.attemptRoute(peer, attempt: attempt, route: attemptRoute(current.connection.currentPath, evidence: "attempt_path"))
            }
            if current.closeReason == nil {
                if current.transportReady {
                    current.closeReason = .handshakeTimeout
                } else {
                    // A known waiting error (host or network unreachable, refused) beats a bare timeout.
                    let known = classifyConnectFailure(current.lastError)
                    current.closeReason = known == .unknown ? .connectTimeout : known
                }
            }
            self.endSession(current, scheduleReconnect: true)
        }
        current.timeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)
    }

    /// The device sends its feature state right after its own confirm. One that sends none but stays
    /// connected (an older build) is connected after a short grace; one that refused this Mac closes.
    private func scheduleFeatureStateGrace(for current: Session) {
        current.timeoutWork?.cancel()
        let grace = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.peers.contains(current), current.completion.graceExpired() else { return }
            NSLog("PAIRING peer=%@ sent no feature state; connected without it", String(current.remoteDeviceID.prefix(8)))
            self.completeIfConfirmed(current)
        }
        current.timeoutWork = grace
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.featureStateGrace, execute: grace)
    }

    /// F15: a verification code left on screen expires (docs/protocol.md: two minutes), so a stray or
    /// hostile offer cannot hold the single verification slot forever.
    private func scheduleVerificationTimeout(for current: Session) {
        current.timeoutWork?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.peers.contains(current),
                  self.peers.phase(of: current) == .verifying else { return }
            NSLog("PAIRING verification timed out peer=%@", String(current.remoteDeviceID.prefix(8)))
            if current.closeReason == nil { current.closeReason = .handshakeTimeout }
            current.send(PairingMessage(kind: "pairing.cancel", sessionId: current.id))
            self.endSession(current, scheduleReconnect: false)
            self.failureMessage = "Verification code expired. Try pairing again."
            self.refreshState()
        }
        current.timeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.verificationTimeout, execute: timeout)
    }

    // MARK: - NOTIFICATION CLICK ACTIONS (see NotificationActionRouting.swift)

    private func handleNotificationClick(_ notificationID: String, deviceID: String, content: UNNotificationContent) {
        let identifier = remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: notificationID)
        // macOS removes a clicked notification from Notification Center without a dismiss callback;
        // it must never count towards an inferred Clear All.
        clearAllDetector.noteExplainedRemoval([identifier], at: Date())
        let phoneOpenToken = remoteNotificationCategories[content.categoryIdentifier]?.actions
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
    /// Center, so Bridgey re-adds the same request silently (without the icon attachment, which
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
    private func mediaRemoteSender(_ current: Session) -> String? {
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

    // MARK: - BRIDGEY NOTIFICATION++ macOS CLEAR ALL (see NotificationClearAllDetector.swift)

    private var clearAllDetector = NotificationClearAllDetector()
    /// Start of the current settling window: new session or notification-permission change. Posts
    /// extend it through notificationPostedAt.
    private var clearAllSettlingStartedAt = Date.distantPast
    private var clearAllNotificationsAuthorized: Bool?

    private func checkNotificationClearAll() {
        let forwardingAvailable = !notificationPhoneIDs.isEmpty || !linkNotificationPhoneIDs.isEmpty
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            // Turning Bridgey notifications off in System Settings also empties Notification Center;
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
                DispatchQueue.main.async { [weak self] in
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
            NSLog("PLUGIN notification clear_all explained_by_bridgey previous=%d", previous)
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
                                        ])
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
        let content = UNMutableNotificationContent()
        content.title = payload.callType == nil ? payload.applicationName : remoteCallStatusTitle(payload.callType)
        content.subtitle = payload.title
        content.body = payload.callType == nil ? payload.text : remoteCallDetail(payload.text, type: payload.callType)
        content.categoryIdentifier = notificationCategoryIdentifier(for: payload, deviceID: deviceID)
        // BRIDGEY NOTIFICATION++ PHASE 2: lets macOS's own native Notification Center grouping
        // collapse repeated notifications for the same Android logical identity (e.g. the same
        // WhatsApp conversation) under one thread, instead of appearing as unrelated entries.
        let identifier = remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: payload.notificationId)
        content.threadIdentifier = identifier
        let resync = payload.resync == true
        let now = Date()
        notificationPostedAt = notificationPostedAt.filter { now.timeIntervalSince($0.value) < 120 }
        notificationPostedAt[identifier] = now
        content.sound = alert ? .default : nil
        // A new message that alerts (not a silent update, a resync, or a call) is also a notch moment.
        if alert && payload.callType == nil {
            notificationArrival = NotificationArrival(count: (notificationArrival?.count ?? 0) + 1,
                                                      appName: payload.applicationName, sender: payload.title)
        }
        if resync { content.interruptionLevel = .passive }
        // User decision 2026-11-20: with the notch on, the notch tells you everything and nothing goes
        // to Notification Center (the moment above, history if it is on). Calls ring in the notch.
        // Nothing already delivered is removed here: that would read as a Clear All and dismiss the
        // phone's notifications.
        if notchShowsMoments { return }
        if let attachment = notificationIconAttachment(for: payload) {
            content.attachments = [attachment]
        }
        content.userInfo = [
            "androidPackage": payload.packageName,
            "androidNotificationId": payload.notificationId,
            "androidDeviceId": deviceID,
            "resync": resync,
        ]
        // Read back only by the launch adoption (transition 11): a call is not a message of the notch.
        if payload.callType != nil { content.userInfo["androidKind"] = "call" }
        if let conversationID = payload.conversationId, !conversationID.isEmpty, conversationID.count <= 256 {
            content.userInfo["androidConversationId"] = conversationID // for {conversationId} URL rules
        }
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
                    self.settings.isEnabled(.notifications, for: $0) && self.linkCapabilities.has($0, BridgeyFeature.notifications.rawValue)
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

    private func notificationIconAttachment(for payload: RemoteNotificationPayload) -> UNNotificationAttachment? {
        guard let data = remoteNotificationIconData(payload.applicationIcon) else { return nil }
        let fileManager = FileManager.default
        guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent("Bridgey/NotificationIcons", isDirectory: true)
        // UNUserNotificationCenter MOVES an attachment's file into its own data store on add(), so a
        // file shared between posts is gone for every concurrent or later post of the same app
        // ("Failed to move attachment file into data store") - and a failed add() of a replacement
        // also drops the notification it was replacing. Every post therefore gets its own copy.
        let file = directory.appendingPathComponent(
            remoteNotificationIconFileName(packageName: payload.packageName, data: data, uniqueSuffix: UUID().uuidString)
        )
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return try UNNotificationAttachment(
                identifier: "android-app-icon",
                url: file,
                options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier]
            )
        } catch {
            try? fileManager.removeItem(at: file)
            NSLog("PLUGIN notification icon attachment failed package=%@ error=%@", payload.packageName, String(describing: error))
            return nil
        }
    }

    private func notificationCategoryIdentifier(for payload: RemoteNotificationPayload, deviceID: String) -> String {
        let actions = (payload.actions ?? []).prefix(4).compactMap { action -> UNNotificationAction? in
            guard action.actionToken.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  !action.title.isEmpty,
                  action.title.count <= 64 else { return nil }
            if action.allowsReply {
                return UNTextInputNotificationAction(
                    identifier: action.actionToken,
                    title: action.title,
                    options: [],
                    textInputButtonTitle: "Send",
                    textInputPlaceholder: "Reply"
                )
            }
            return UNNotificationAction(identifier: action.actionToken, title: action.title, options: [])
        }
        guard !actions.isEmpty else { return "bridgey.android.notification" }
        let categoryID = remoteNotificationCategoryIdentifier(
            deviceID: deviceID,
            notificationID: payload.notificationId,
            actionTokens: actions.map(\.identifier)
        )
        remoteNotificationCategories[categoryID] = UNNotificationCategory(
            identifier: categoryID,
            actions: actions,
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        while remoteNotificationCategories.count > 129,
              let staleID = remoteNotificationCategories.keys.first(where: { $0 != "bridgey.android.notification" }) {
            remoteNotificationCategories.removeValue(forKey: staleID)
        }
        UNUserNotificationCenter.current().setNotificationCategories(Set(remoteNotificationCategories.values))
        return categoryID
    }

    private func dismissAndroidNotification(_ notificationID: String, deviceID: String) {
        guard notificationCommandReachable(deviceID),
              !notificationID.isEmpty,
              notificationID.count <= 512,
              let plaintext = try? JSONEncoder().encode(NotificationReferencePayload(notificationId: notificationID)) else { return }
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
        if replyText == nil, let call = remoteCall, call.notificationID == notificationID, call.deviceID == deviceID {
            guard notificationID.count <= 512,
                  actionToken.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  isValidAudioRoute(route),
                  let plaintext = try? JSONEncoder().encode(NotificationActionCommandPayload(
                    notificationId: notificationID, actionToken: actionToken, replyText: nil, route: route
                  )) else { return }
            if send(to: deviceID, kind: "notifications.action", payload: plaintext, deliveryClass: .smallControl) {
                diagnostics.record(category: "notification", event: "action_sent")
            }
            return
        }
        guard let current = notificationCommandSession(for: deviceID),
              !notificationID.isEmpty,
              notificationID.count <= 512,
              actionToken.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              (replyText?.count ?? 0) <= 4_096,
              isValidAudioRoute(route),
              let plaintext = try? JSONEncoder().encode(NotificationActionCommandPayload(
                notificationId: notificationID,
                actionToken: actionToken,
                replyText: replyText,
                route: route
              )),
              let message = sealedMessage("notifications.action", payload: plaintext, in: current) else { return }
        current.send(message)
        diagnostics.record(category: "notification", event: replyText == nil ? "action_sent" : "reply_sent")
    }

    private func receiveNotificationReference(_ message: PairingMessage, in current: Session) throws -> NotificationReferencePayload? {
        guard message.sessionId == current.id,
              let messageID = message.messageId,
              let plaintext = openPayload(message, id: messageID, in: current),
              let payload = NotificationReferencePayload.parse(plaintext) else {
            throw PairingError.invalidMessage
        }
        return payload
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
        clearAllDetector.noteExplainedRemoval([identifier], at: Date()) // Bridgey-initiated, not a user Clear All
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
    /// remove (on the main actor), and removes exactly those. Non-Bridgey notifications carry no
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
                    self.clearAllDetector.noteExplainedRemoval(identifiers, at: Date()) // Bridgey-initiated, not a user Clear All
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

    /// Legacy completion's trust write; false when nothing could be stored (R3-7).
    private func saveTrust(_ current: Session) -> Bool {
        // N1 / §8.2: the legacy completion only refreshes a pin that still exists, never creates one.
        guard let identityKey = current.remoteIdentityKey,
              registry.evaluate(deviceID: current.remoteDeviceID, identityKey: identityKey) == .trusted,
              registry.remember(deviceID: current.remoteDeviceID, name: current.peerName, identityKey: identityKey) else { return false }
        trustedDeviceIDs = registry.trustedDeviceIDs
        bleCentral?.peersChanged()
        return true
    }

}

private final class Session {
    let connection: NWConnection
    // Used by VideoChannelController to dial the dedicated video/input socket to the same peer this
    // control session is already talking to.
    var remoteHost: String?
    var peerName: String
    var remoteDeviceID = ""
    var remoteIdentityKey: String?
    var initiatedLocally = false
    var localEphemeralKey = ""
    var remoteEphemeralKey = ""
    var id = ""
    var privateKey: P256.KeyAgreement.PrivateKey?
    var code: String?
    var pairingKey: Data?
    var localConfirmed = false
    var remoteConfirmed = false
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
    var completion = CompletionGate()
    /// What the device declared in its offer or answer (PairingAgreement); nil from older builds.
    var peerSaysPaired: Bool?
    /// Confirmed without a code because the device was paired: it can never create a pin (ConfirmGate).
    var confirmedAsPaired = false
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
    /// QR Pairing v1: strictly decoded qrpair.* lines (QrPairingMessage.decode over the raw line, N5).
    var onQrMessage: ((QrPairingMessage) -> Void)?
    /// Mode `qr` (§7.1): set when M1 locks the offer, cleared at PAIRED. Never changed otherwise.
    var qrMode = false
    /// Paired by QR: the pin is already written (replacePin), so completion stores nothing more.
    var qrPaired = false
    /// A qrpair.reject is on its way out; nothing more is read from this session.
    var qrClosing = false
    var onFailure: (() -> Void)?
    private var buffer = Data()
    private var seenMessageIDs = Set<String>()
    var quickSequence = QuickRequestSequence()

    /// TLS STEP 3: an authenticated TLS session carries this session's lines instead of the V1 socket. `connection` is then the
    /// TLS connection underneath, kept for path diagnostics only: nothing is written to it directly (the registry's use gate
    /// sits in `tls.send`).
    let tls: TlsSession?
    var isTls: Bool { tls != nil }

    init(connection: NWConnection, peerName: String, tls: TlsSession? = nil) {
        self.connection = connection
        self.peerName = peerName
        self.tls = tls
    }

    func send(_ message: PairingMessage) {
        guard let encoded = try? JSONEncoder().encode(message) else { return }
        if let tls {
            if !tls.send(encoded + Data([0x0A])) { NSLog("TRANSPORT tls send refused kind=%@", message.kind) }
            return
        }
        connection.send(content: encoded + Data([0x0A]), completion: .contentProcessed { error in
            if let error { NSLog("TRANSPORT send failed kind=%@ error=%@", message.kind, String(describing: error)) }
        })
    }

    /// A qrpair.* message, in the canonical encoding of QrPairingMessage.
    func sendQr(_ message: QrPairingMessage) {
        connection.send(content: Data(message.encoded.utf8) + Data([0x0A]), completion: .contentProcessed { error in
            if let error { NSLog("TRANSPORT qr send failed error=%@", String(describing: error)) }
        })
    }

    /// Sends `message`, then the end of the stream, and calls `done` once both left (D4: the reject
    /// reaches the phone before the connection closes).
    func sendQrThenFinish(_ message: QrPairingMessage, done: @escaping () -> Void) {
        sendQr(message)
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            DispatchQueue.main.async(execute: done)
        })
    }

    func sendAndWait(_ message: PairingMessage) -> Bool {
        guard let encoded = try? JSONEncoder().encode(message) else { return false }
        // TLS: the send is accepted (or refused by the use gate) synchronously; flow control stays with the file acks.
        if let tls { return tls.send(encoded + Data([0x0A])) }
        let semaphore = DispatchSemaphore(value: 0)
        var succeeded = false
        connection.send(content: encoded + Data([0x0A]), completion: .contentProcessed { error in
            succeeded = error == nil
            if let error { NSLog("TRANSPORT send failed kind=%@ error=%@", message.kind, String(describing: error)) }
            semaphore.signal()
        })
        return semaphore.wait(timeout: .now() + 15) == .success && succeeded
    }

    func receive() {
        if let tls {
            // Pushed by the registry (in order, on the main thread) only while the session passes the use gate.
            tls.setReceiver { [weak self] data, _ in MainThreadConfinement.perform { self?.ingest(data, complete: false, error: nil) } }
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.ingest(data, complete: complete, error: error) { self.receive() }
            }
        }
    }

    /// One received chunk of either transport: whole lines are decoded and handed on in order. Returns true when the V1 pull
    /// loop should ask for more.
    @discardableResult
    private func ingest(_ data: Data?, complete: Bool, error: NWError?) -> Bool {
        if let data { self.buffer.append(data) }
        while let newline = self.buffer.firstIndex(of: 0x0A) {
            let line = self.buffer[..<newline]
            self.buffer.removeSubrange(...newline)
            if self.qrClosing { continue }
            // QR Pairing v1 (N5): qrpair.* lines go only through the strict decoder over the raw
            // line. One it rejects falls through to the lenient decoder and is closed by kind.
            if !isTls, let text = String(data: Data(line), encoding: .utf8), let qr = QrPairingMessage.decode(text) {
                self.lastReceivedAt = Date()
                self.onQrMessage?(qr)
                if self.isClosed { return false }
                continue
            }
            do {
                let message = try decodeProtocolMessage(Data(line))
                self.lastReceivedAt = Date()
                self.onMessage?(message)
                // A rejected message closes the session: drop whatever else was buffered.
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
        if let tls { tls.close() } else { connection.cancel() }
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
    var publicKey: String? = nil
    var identityKey: String? = nil
    var proof: String? = nil
    var signature: String? = nil
    var messageId: String? = nil
    var nonce: String? = nil
    var ciphertext: String? = nil
    var transferId: String? = nil
    var sequence: Int64? = nil
    var status: String? = nil
    /// `pairing.offer`/`pairing.answer`: whether the sender holds a pin for the receiver
    /// (PairingAgreement). Older builds neither send nor read it.
    var paired: Bool? = nil
    /// TLS STEP 3: the feature payload of a message on an authenticated TLS session, base64, in place of `nonce` and
    /// `ciphertext` (TLS protects it). Never read on a V1 session, so a V1 peer cannot send a payload in clear.
    var payload: String? = nil
}

enum PairingError: Error { case invalidMessage, cancelled }

/// TLS STEP 2: the payload of a received feature message, opened with the V1 session key; nil without a key, without an
/// envelope (nonce and ciphertext) or when it does not open. The one opening step of the coordinator's handlers.
func openFeaturePayload(_ message: PairingMessage, key: Data?) -> Data? {
    guard let key, let nonce = message.nonce, let ciphertext = message.ciphertext else { return nil }
    return try? decrypt(nonce: nonce, ciphertext: ciphertext, key: key)
}

/// TLS STEP 3: an outgoing feature payload as a message on an authenticated TLS session: carried as is.
func plainFeatureMessage(_ kind: String, payload: Data, sessionID: String, messageID: String = UUID().uuidString.lowercased(),
                         transferID: String? = nil, sequence: Int64? = nil) -> PairingMessage {
    PairingMessage(kind: kind, sessionId: sessionID, messageId: messageID, transferId: transferID, sequence: sequence,
                   payload: payload.base64EncodedString())
}

/// TLS STEP 3: the payload of a message received on an authenticated TLS session; nil without a valid `payload`.
func openPlainPayload(_ message: PairingMessage) -> Data? {
    message.payload.flatMap { Data(base64Encoded: $0) }
}

/// The message for `session`: as is on TLS, sealed with the V1 key otherwise (nil without one). Also off the main actor.
private func featureMessage(_ kind: String, payload: Data, for session: Session, key: Data?, transferID: String? = nil,
                            sequence: Int64? = nil) -> PairingMessage? {
    if session.isTls { return plainFeatureMessage(kind, payload: payload, sessionID: session.id, transferID: transferID, sequence: sequence) }
    guard let key else { return nil }
    return sealFeatureMessage(kind, payload: payload, sessionID: session.id, key: key, transferID: transferID, sequence: sequence)
}

/// TLS STEP 2: an outgoing feature payload as a message, sealed with the V1 session key. The one sealing step of every
/// sender, also off the main actor (file chunks); nil when sealing fails.
func sealFeatureMessage(_ kind: String, payload: Data, sessionID: String, key: Data, messageID: String = UUID().uuidString.lowercased(),
                        transferID: String? = nil, sequence: Int64? = nil) -> PairingMessage? {
    guard let sealed = try? encrypt(payload, key: key) else { return nil }
    return PairingMessage(kind: kind, sessionId: sessionID, messageId: messageID, nonce: sealed.nonce, ciphertext: sealed.ciphertext,
                          transferId: transferID, sequence: sequence)
}

private final class FileCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.withLock { value } }
    func cancel() { lock.withLock { value = true } }
}

/// A file opened for sending: never through a symlink (O_NOFOLLOW) and only a regular file.
enum OpenedFile {
    static func regular(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PairingError.invalidMessage }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw PairingError.invalidMessage
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

private final class OutgoingFileTransfer {
    private static let chunkSize = 24 * 1024
    private static let acknowledgementWindow: Int64 = 64
    let transferID = UUID().uuidString.lowercased()
    let displayName: String
    let offer: FileOfferPayload
    /// Opened once, without following a symlink (security review SE-3): the bytes hashed for the
    /// offer and the bytes sent come from this same file, even if the path is swapped meanwhile.
    private let handle: FileHandle
    private let lock = NSLock()
    private var cancelled = false
    private let acknowledgement = NSCondition()
    private var acknowledgedSequence: Int64 = -1
    /// The last chunk handed to the connection; an ack beyond it is ignored (MD-6).
    private var highestSentSequence: Int64 = -1
    var isCancelled: Bool { lock.withLock { cancelled } }
    private var sending = false

    /// True exactly once: a duplicate files.accept must not start a second send loop.
    func beginSending() -> Bool {
        lock.withLock {
            guard !sending else { return false }
            sending = true
            return true
        }
    }

    func cancel() {
        lock.withLock { cancelled = true }
        acknowledgement.lock()
        acknowledgement.broadcast()
        acknowledgement.unlock()
    }

    func acknowledge(sequence: Int64) {
        acknowledgement.lock()
        acknowledgedSequence = FileChunkAcknowledgement.advance(
            current: acknowledgedSequence,
            acknowledged: sequence,
            highestSent: highestSentSequence
        )
        acknowledgement.broadcast()
        acknowledgement.unlock()
    }

    private func waitForAcknowledgement(sequence: Int64) throws {
        acknowledgement.lock()
        defer { acknowledgement.unlock() }
        let deadline = Date().addingTimeInterval(10)
        while acknowledgedSequence < sequence && !isCancelled {
            if !acknowledgement.wait(until: deadline) { throw PairingError.invalidMessage }
        }
        if isCancelled { throw PairingError.cancelled }
    }

    init(url: URL, cancellation: FileCancellationToken, folder: String? = nil, folderBatch: String? = nil) throws {
        displayName = url.lastPathComponent
        let handle = try OpenedFile.regular(url)
        self.handle = handle
        let values = try? url.resourceValues(forKeys: [.contentTypeKey])
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw PairingError.invalidMessage }
        let size = Int64(info.st_size)
        guard size >= 0, size <= 10 * 1024 * 1024 * 1024 else { throw PairingError.invalidMessage }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            guard !cancellation.isCancelled else { throw PairingError.cancelled }
            digest.update(data: data)
        }
        offer = FileOfferPayload(
            transferId: transferID,
            name: displayName,
            mimeType: values?.contentType?.preferredMIMEType ?? "application/octet-stream",
            size: size,
            sha256: Data(digest.finalize()).base64EncodedString(),
            folder: folder,
            folderBatch: folderBatch
        )
    }

    func send(
        through session: Session,
        key: Data?,
        peerName: String,
        status: @escaping @MainActor (String) -> Void,
        completion: @escaping @MainActor (Result<PairingMessage, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let handle = self.handle
                try handle.seek(toOffset: 0)
                var sent: Int64 = 0
                var sequence: Int64 = 0
                let progress = MacTransferProgress(totalBytes: self.offer.size)
                while let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty {
                    guard !self.isCancelled else { throw PairingError.cancelled }
                    guard let message = featureMessage("files.chunk", payload: chunk, for: session, key: key,
                                                       transferID: self.transferID, sequence: sequence) else { throw PairingError.invalidMessage }
                    // Recorded before sending: the receiver's ack can be handled on the main queue
                    // before sendAndWait returns, and must not be discarded as "ahead of the data".
                    self.acknowledgement.lock()
                    self.highestSentSequence = sequence
                    self.acknowledgement.unlock()
                    guard session.sendAndWait(message) else { throw PairingError.invalidMessage }
                    if sequence >= Self.acknowledgementWindow - 1 {
                        try self.waitForAcknowledgement(sequence: sequence - (Self.acknowledgementWindow - 1))
                    }
                    sequence += 1
                    sent += Int64(chunk.count)
                    if let detail = progress.status(transferred: sent) {
                        DispatchQueue.main.async { status(FileTransferText.sending(self.displayName, to: peerName, progress: detail)) }
                    }
                }
                if sequence > 0 { try self.waitForAcknowledgement(sequence: sequence - 1) }
                guard !self.isCancelled else { throw PairingError.cancelled }
                let completionData = try JSONEncoder().encode(FileCompletePayload(
                    transferId: self.transferID,
                    sha256: self.offer.sha256
                ))
                guard let message = featureMessage("files.complete", payload: completionData, for: session, key: key) else {
                    throw PairingError.invalidMessage
                }
                guard !self.isCancelled else { throw PairingError.cancelled }
                DispatchQueue.main.async { status(FileTransferText.verifying(self.displayName, on: peerName)) }
                DispatchQueue.main.async { completion(.success(message)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}

private final class MacTransferProgress {
    private let totalBytes: Int64
    private var lastAt = ProcessInfo.processInfo.systemUptime
    private var lastBytes: Int64 = 0
    private var smoothed = 0.0

    init(totalBytes: Int64) { self.totalBytes = totalBytes }

    func status(transferred: Int64, force: Bool = false) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastAt
        if !force && elapsed < 0.25 && transferred < totalBytes { return nil }
        if elapsed > 0 {
            let sample = Double(max(0, transferred - lastBytes)) / elapsed
            smoothed = smoothed == 0 ? sample : smoothed * 0.7 + sample * 0.3
        }
        lastAt = now
        lastBytes = transferred
        let percent = totalBytes == 0 ? 100 : min(100, Int(transferred * 100 / totalBytes))
        let remaining = max(0, totalBytes - transferred)
        let eta: String
        if smoothed >= 1 && remaining > 0 {
            let seconds = Int64(Double(remaining) / smoothed)
            eta = seconds < 60 ? "\(max(1, seconds)) sec" : "\(seconds / 60) min \(seconds % 60) sec"
        } else { eta = "calculating…" }
        return "\(percent)% · \(ByteCountFormatter.string(fromByteCount: transferred, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)) · \(ByteCountFormatter.string(fromByteCount: Int64(smoothed), countStyle: .file))/s · \(eta) left"
    }
}

private final class IncomingFileTransfer {
    let displayName: String
    let expectedSize: Int64
    private let expectedHash: String
    private let partialURL: URL
    private let finalURL: URL
    private let handle: FileHandle
    private let directoryAccess: ReceiveDirectoryAccess
    private var hasher = SHA256()
    private(set) var receivedSize: Int64 = 0
    private var nextSequence: Int64 = 0
    private var lastProgressAt = ProcessInfo.processInfo.systemUptime
    private var lastProgressBytes: Int64 = 0
    private var smoothedBytesPerSecond = 0.0

    /// `origin` is the sender's display name, written into the file's Where from (M1).
    init(offer: FileOfferPayload, directoryAccess: ReceiveDirectoryAccess, origin: String) throws {
        expectedSize = offer.size
        expectedHash = offer.sha256
        self.directoryAccess = directoryAccess
        let sanitized = Self.sanitize(offer.name)
        displayName = sanitized
        let directory = directoryAccess.url
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        finalURL = Self.uniqueURL(directory.appendingPathComponent(sanitized))
        partialURL = finalURL.appendingPathExtension("bridgey-part")
        FileManager.default.createFile(atPath: partialURL.path, contents: nil)
        // M1: quarantined before the first byte; the attributes stay with the file through the rename.
        do {
            try ReceivedFileMetadata.mark(partialURL, from: origin)
        } catch {
            try? FileManager.default.removeItem(at: partialURL)
            throw error
        }
        handle = try FileHandle(forWritingTo: partialURL)
    }

    func append(_ data: Data, sequence: Int64) throws {
        guard sequence == nextSequence,
              data.count <= 24 * 1024,
              receivedSize + Int64(data.count) <= expectedSize else { throw PairingError.invalidMessage }
        try handle.write(contentsOf: data)
        hasher.update(data: data)
        receivedSize += Int64(data.count)
        nextSequence += 1
    }

    func finish(expectedHash completionHash: String) throws -> URL {
        try handle.close()
        let actual = Data(hasher.finalize()).base64EncodedString()
        guard receivedSize == expectedSize,
              completionHash == expectedHash,
              actual == expectedHash else {
            try? FileManager.default.removeItem(at: partialURL)
            throw PairingError.invalidMessage
        }
        try FileManager.default.moveItem(at: partialURL, to: finalURL)
        return finalURL
    }

    func progressStatus(force: Bool = false) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastProgressAt
        if !force && elapsed < 0.25 && receivedSize < expectedSize { return nil }
        if elapsed > 0 {
            let sample = Double(max(0, receivedSize - lastProgressBytes)) / elapsed
            smoothedBytesPerSecond = smoothedBytesPerSecond == 0 ? sample : smoothedBytesPerSecond * 0.7 + sample * 0.3
        }
        lastProgressAt = now
        lastProgressBytes = receivedSize
        let percent = expectedSize == 0 ? 100 : min(100, Int(receivedSize * 100 / expectedSize))
        let remaining = max(0, expectedSize - receivedSize)
        let eta = smoothedBytesPerSecond >= 1 && remaining > 0
            ? Self.formatDuration(Int64(Double(remaining) / smoothedBytesPerSecond))
            : "calculating…"
        return "\(percent)% · \(Self.formatBytes(receivedSize)) / \(Self.formatBytes(expectedSize)) · \(Self.formatBytes(Int64(smoothedBytesPerSecond)))/s · \(eta) left"
    }

    func cancel() {
        try? handle.close()
        try? FileManager.default.removeItem(at: partialURL)
    }

    /// M1: one clean line (no bidi or control characters hiding the extension), within NAME_MAX.
    private static func sanitize(_ name: String) -> String {
        PeerText.fileName(name)
    }

    private static func uniqueURL(_ requested: URL) -> URL {
        guard FileManager.default.fileExists(atPath: requested.path) else { return requested }
        let extensionPart = requested.pathExtension
        let stem = requested.deletingPathExtension().lastPathComponent
        for number in 2...10_000 {
            let name = extensionPart.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(extensionPart)"
            let candidate = requested.deletingLastPathComponent().appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return requested.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func formatDuration(_ seconds: Int64) -> String {
        if seconds < 1 { return "<1 sec" }
        if seconds < 60 { return "\(seconds) sec" }
        if seconds < 3_600 { return "\(seconds / 60) min \(seconds % 60) sec" }
        return "\(seconds / 3_600) h \((seconds % 3_600) / 60) min"
    }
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

    static let defaultService = "dev.bridgey.identity"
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
