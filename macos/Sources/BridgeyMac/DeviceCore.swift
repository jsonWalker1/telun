import Foundation

// MULTI-DEVICE CORE
//
// Every Bridgey installation is an equal peer: a Mac, an Android phone or tablet, or any future
// platform. The Core is built from these pieces, and nothing in them knows which platform is on
// the other side:
//
//   LocalDevice        this installation: deviceId + identity key + name + platform + deviceType
//   DeviceRegistry     trusted peers keyed by deviceId (existing MacTrustRegistry storage),
//                      plus ephemeral presence (endpoints from discovery)
//   PeerSessionManager sessions[deviceId] -> PeerSession, plus pending sockets that have not yet
//                      said who they are. Sessions are fully independent of each other.
//   DeviceRouting      the routing/compatibility seam: which connected device today's
//                      single-peer features use (activePeer). Not a property of any session.
//   MD-1               addressed delivery (connectedSession/deliver), receive identity
//                      (connectedDeviceID), DeviceDirectory, PeerLifecycle, DeviceAuthorization.
//
// Identity is deviceId + the pinned identity key. Bonjour service name, hostname, IP address, port,
// platform and deviceType are discovery hints and never identify, trust, route or reconnect a
// device. Trust is pairwise and never propagated. CONNECTED != ACTIVE.

struct LocalDevice {
    let deviceID: String
    let identity: MacIdentity
    var name: String
    let platform = "macos"
    let deviceType = "computer"

    var identityKey: String? { identity.publicKey }

    /// Loads this Mac's persistent identity from the same stores as before (UserDefaults
    /// `deviceID`, Keychain `dev.bridgey.identity`). Identity generation is unchanged.
    static func load(name: String) -> LocalDevice {
        let defaults = UserDefaults.standard
        let deviceID: String
        if let stored = defaults.string(forKey: "deviceID"), UUID(uuidString: stored) != nil {
            deviceID = stored
        } else {
            deviceID = UUID().uuidString.lowercased()
            defaults.set(deviceID, forKey: "deviceID")
        }
        return LocalDevice(deviceID: deviceID, identity: MacIdentity(), name: name)
    }
}

// MARK: - Presence (discovery, keyed by deviceId)

struct PeerEndpoint: Equatable {
    let serviceName: String
    let host: String
    let port: Int
}

struct PeerPresence: Equatable {
    let deviceID: String
    let name: String
    let platform: String?
    let deviceType: String?
    let protocolVersion: Int?
    let endpoints: [PeerEndpoint]
}

enum DevicePresence {
    /// Groups discovery adverts by their TXT deviceId. One device may be advertised under several
    /// service names (mDNS renames, stale re-registrations); one service name is never a device.
    /// Adverts without a valid id, unresolved adverts and our own advert are not peers.
    static func group(_ peers: [DiscoveredPeer], localDeviceID: String) -> [String: PeerPresence] {
        var grouped: [String: [DiscoveredPeer]] = [:]
        let own = localDeviceID.lowercased() // TXT ids are lowercased; a legacy stored id may not be
        for peer in peers {
            guard let id = peer.deviceIDHint, id != own, peer.host != nil, peer.port != nil else { continue }
            grouped[id, default: []].append(peer)
        }
        return grouped.mapValues { adverts in
            let sorted = adverts.sorted { $0.serviceName < $1.serviceName }
            let first = sorted[0]
            return PeerPresence(
                deviceID: first.deviceIDHint!,
                name: first.deviceNameHint,
                platform: first.platformHint,
                deviceType: first.deviceTypeHint,
                protocolVersion: first.protocolVersionHint,
                endpoints: sorted.map { PeerEndpoint(serviceName: $0.serviceName, host: $0.host!, port: $0.port!) }
            )
        }
    }
}

// MARK: - Registry (trust + presence)

enum TrustEvaluation: Equatable {
    case trusted
    case unknown
    /// Known deviceId presenting a different identity key: always rejected, never rebound.
    case identityMismatch
}

final class DeviceRegistry {
    private let trust: MacTrustRegistry
    private(set) var presence: [String: PeerPresence] = [:]

    init(trust: MacTrustRegistry) {
        self.trust = trust
    }

    var trustedDeviceIDs: Set<String> { trust.deviceIDs }
    var devices: [MacTrustedDevice] { trust.devices }
    var presentDeviceIDs: [String] { Array(presence.keys) }

    func device(_ deviceID: String) -> MacTrustedDevice? { trust.device(deviceID) }
    func identityKey(for deviceID: String) -> String? { trust.identityKey(for: deviceID) }

    func evaluate(deviceID: String, identityKey: String) -> TrustEvaluation {
        guard let pinned = trust.identityKey(for: deviceID) else { return .unknown }
        return pinned == identityKey ? .trusted : .identityMismatch
    }

    /// Creates or refreshes a pairwise trust record. Never rebinds a deviceId to another key.
    @discardableResult
    func remember(deviceID: String, name: String, identityKey: String) -> Bool {
        if evaluate(deviceID: deviceID, identityKey: identityKey) == .identityMismatch { return false }
        return trust.remember(deviceID: deviceID, name: name, identityKey: identityKey)
    }

    /// Records an authenticated connection: lastSeen plus the discovery hints for that deviceId.
    /// Hints are descriptive only and can never change the identity of the record.
    @discardableResult
    func recordConnection(deviceID: String, name: String, at date: Date) -> Bool {
        guard trust.identityKey(for: deviceID) != nil else { return false }
        let hints = presence[deviceID]
        return trust.updateMetadata(
            deviceID: deviceID,
            name: name,
            platform: hints?.platform,
            deviceType: hints?.deviceType,
            protocolVersion: hints?.protocolVersion,
            lastSeen: date
        )
    }

    func forget(_ deviceID: String) { trust.remove(deviceID: deviceID) }

    /// Rebinds a pinned deviceId to a new identity key. Only for an identity change the user just
    /// verified with the code on both devices (IdentityReverification); never on any other path.
    @discardableResult
    func replaceIdentity(deviceID: String, name: String, identityKey: String) -> Bool {
        trust.remember(deviceID: deviceID, name: name, identityKey: identityKey)
    }

    func updatePresence(_ presence: [String: PeerPresence]) { self.presence = presence }

    func endpoints(for deviceID: String) -> [PeerEndpoint] { presence[deviceID]?.endpoints ?? [] }
}

// MARK: - Identity re-verification

/// A paired device whose security key changed is verified again with the six-digit code instead of
/// failing for good. Only the device that REFUSED the changed key can start it, because only there
/// can confirming the code change anything (the pin is replaced there and nowhere else). It then
/// sends `reverify` in its offer or answer so the other device shows the code too, and a peer that
/// confirms faster than a person can compare showed no code and is refused. The handshake is
/// otherwise unchanged; a key mismatch alone never replaces a pin.
final class IdentityReverification {
    /// Paired devices that presented a changed key and were refused here.
    private(set) var refused: Set<String> = []
    /// Of those, the ones the user chose to verify with the code (waiting for the next handshake).
    private(set) var requested: Set<String> = []
    /// Refused devices the user put aside ("Not Now") until they are refused again later.
    private(set) var hidden: Set<String> = []
    /// Paired devices that told this device they refused ITS key (`pairing.cancel`, status
    /// `identity_changed`): only a hint for the UI, verified on that device. Cleared once the
    /// device accepts this one again (it sends its feature state) or is forgotten.
    private(set) var refusedBy: Set<String> = []

    /// Whether this device shows the code to `deviceID` and accepts its changed key once confirmed.
    func requiresCode(_ deviceID: String) -> Bool { requested.contains(deviceID) }

    func canVerify(_ deviceID: String) -> Bool { refused.contains(deviceID) }

    /// What to do with a `pairing.confirm` once its proof and signature are valid.
    func decide(_ evaluation: TrustEvaluation, deviceID: String) -> IdentityDecision {
        switch evaluation {
        case .unknown, .trusted: return .accept
        case .identityMismatch: return requested.contains(deviceID) ? .replaceAfterCode : .reject
        }
    }

    func keyRefused(_ deviceID: String) {
        if refused.insert(deviceID).inserted { hidden.remove(deviceID) }
    }

    /// The user chose "Verify with Code". Only for a device whose changed key was refused here.
    @discardableResult
    func requestVerification(_ deviceID: String) -> Bool {
        guard refused.contains(deviceID) else { return false }
        requested.insert(deviceID)
        hidden.remove(deviceID)
        return true
    }

    /// The user cancelled the prompt or the wait (or it expired); the device stays refused.
    func cancelRequest(_ deviceID: String) { requested.remove(deviceID) }

    func notNow(_ deviceID: String) {
        guard refused.contains(deviceID) else { return }
        requested.remove(deviceID)
        hidden.insert(deviceID)
    }

    /// The device connected with a key that is pinned here now: nothing is left to verify.
    func verified(_ deviceID: String) {
        refused.remove(deviceID)
        requested.remove(deviceID)
        hidden.remove(deviceID)
    }

    func forget(_ deviceID: String) {
        verified(deviceID)
        refusedBy.remove(deviceID)
    }

    func refusedByPeer(_ deviceID: String) { refusedBy.insert(deviceID) }

    func acceptedByPeer(_ deviceID: String) { refusedBy.remove(deviceID) }

    /// What the device list says about `deviceID`, if anything.
    func status(_ deviceID: String) -> DeviceVerification? {
        if refused.contains(deviceID) { return .verifyHere }
        if refusedBy.contains(deviceID) { return .verifyOnPeer }
        return nil
    }

    /// Refused devices to show on the main screen, and whether each is waiting for the code.
    var pending: [(deviceID: String, waiting: Bool)] {
        refused.subtracting(hidden).sorted().map { ($0, requested.contains($0)) }
    }

    /// A person needs longer than this to read and compare a six-digit code. A peer whose confirm
    /// arrives sooner after the code appeared here confirmed automatically: it showed no code, so
    /// the code shown here proves nothing and the attempt is refused.
    static let minimumHumanConfirmation: TimeInterval = 1.5

    static func confirmedWithoutComparing(codeShownAt: Date, peerConfirmedAt: Date) -> Bool {
        peerConfirmedAt.timeIntervalSince(codeShownAt) < minimumHumanConfirmation
    }
}

enum IdentityDecision: Equatable {
    case accept
    /// The pin may be replaced, but only once the local user confirmed the code.
    case replaceAfterCode
    case reject
}

// MARK: - Sessions

enum PeerSessionPhase: Equatable {
    case connecting
    case verifying
    case connected
}

enum PeerConnectionState: Equatable {
    case offline
    case connecting
    case verifying
    case connected
}

enum PeerIdentifyResult: Equatable {
    case identified
    /// Another session already owns this deviceId; the new one must be closed.
    case rejectedDuplicate
    /// The socket claims to be this device.
    case rejectedSelf
    /// The session was already identified as a different device.
    case rejectedIdentityChange
    /// Not a session this manager knows (already removed).
    case rejectedUnknown
}

/// Owns which session belongs to which device. One session per deviceId; any number of devices.
/// `Session` is the platform's transport-owning session object; this class never touches I/O.
final class PeerSessionManager<Session: AnyObject> {
    private struct Entry {
        let session: Session
        let initiatedLocally: Bool
        var phase: PeerSessionPhase
        var capabilities: [String: Bool]?
        var connectionOrder: Int?
    }

    private struct Pending {
        let session: Session
        let initiatedLocally: Bool
        let expectedDeviceID: String?
    }

    let localDeviceID: String
    private var entries: [String: Entry] = [:]
    private var pending: [Pending] = []
    private var nextConnectionOrder = 0

    init(localDeviceID: String) {
        self.localDeviceID = localDeviceID
    }

    /// A socket that has not yet identified its device (accepted, or dialled before the answer).
    func addPending(_ session: Session, initiatedLocally: Bool, expectedDeviceID: String?) {
        guard !contains(session) else { return }
        pending.append(Pending(session: session, initiatedLocally: initiatedLocally, expectedDeviceID: expectedDeviceID))
    }

    /// Binds a session to the deviceId it announced. Duplicate protection is scoped to that deviceId:
    /// a connected session always wins; while both are still handshaking, the connection initiated
    /// by the lower deviceId wins on both sides, so a simultaneous dial converges instead of
    /// tearing down both. `displaced` is a losing session the caller must close.
    func identify(_ session: Session, as deviceID: String) -> (result: PeerIdentifyResult, displaced: Session?) {
        if let current = self.deviceID(of: session) {
            return (current == deviceID ? .identified : .rejectedIdentityChange, nil)
        }
        guard let index = pending.firstIndex(where: { $0.session === session }) else { return (.rejectedUnknown, nil) }
        guard deviceID != localDeviceID else { return (.rejectedSelf, nil) }
        let candidate = pending[index]
        var displaced: Session?
        if let existing = entries[deviceID] {
            let preferredInitiator = min(localDeviceID, deviceID)
            func initiator(_ initiatedLocally: Bool) -> String { initiatedLocally ? localDeviceID : deviceID }
            guard existing.phase != .connected,
                  initiator(candidate.initiatedLocally) == preferredInitiator,
                  initiator(existing.initiatedLocally) != preferredInitiator else {
                return (.rejectedDuplicate, nil)
            }
            displaced = existing.session
        }
        pending.remove(at: index)
        entries[deviceID] = Entry(session: session, initiatedLocally: candidate.initiatedLocally, phase: .connecting)
        return (.identified, displaced)
    }

    @discardableResult
    func setPhase(_ phase: PeerSessionPhase, for session: Session) -> Bool {
        guard let id = deviceID(of: session) else { return false }
        entries[id]?.phase = phase
        return true
    }

    @discardableResult
    func markConnected(_ session: Session) -> Bool {
        guard let id = deviceID(of: session) else { return false }
        entries[id]?.phase = .connected
        if entries[id]?.connectionOrder == nil {
            entries[id]?.connectionOrder = nextConnectionOrder
            nextConnectionOrder += 1
        }
        return true
    }

    /// Stores the capabilities this peer negotiated (its features.update). Per session, never shared.
    @discardableResult
    func setCapabilities(_ capabilities: [String: Bool], for session: Session) -> Bool {
        guard let id = deviceID(of: session) else { return false }
        entries[id]?.capabilities = capabilities
        return true
    }

    /// Removes exactly this session object. A rejected duplicate never removes the live session
    /// registered for the same deviceId. Returns the device this session was for: its identified
    /// deviceId, or the target of a still-pending dial. Nil if it was already removed.
    @discardableResult
    func remove(_ session: Session) -> String? {
        if let index = pending.firstIndex(where: { $0.session === session }) {
            return pending.remove(at: index).expectedDeviceID
        }
        guard let id = deviceID(of: session) else { return nil }
        entries.removeValue(forKey: id)
        return id
    }

    func contains(_ session: Session) -> Bool {
        pending.contains { $0.session === session } || deviceID(of: session) != nil
    }

    func deviceID(of session: Session) -> String? {
        entries.first { $0.value.session === session }?.key
    }

    func session(for deviceID: String) -> Session? { entries[deviceID]?.session }

    func phase(of session: Session) -> PeerSessionPhase? {
        deviceID(of: session).flatMap { entries[$0]?.phase }
    }

    func capabilities(for deviceID: String) -> [String: Bool]? { entries[deviceID]?.capabilities }

    func state(of deviceID: String) -> PeerConnectionState {
        switch entries[deviceID]?.phase {
        case nil: return .offline
        case .connecting: return .connecting
        case .verifying: return .verifying
        case .connected: return .connected
        }
    }

    /// Connected devices in the order they connected (the routing fallback order).
    var connectedInOrder: [(deviceID: String, order: Int)] {
        entries.compactMap { id, entry in
            entry.phase == .connected ? entry.connectionOrder.map { (id, $0) } : nil
        }.sorted { $0.order < $1.order }
    }

    /// A device with a session, or an outgoing dial still waiting for its answer.
    func isBusy(_ deviceID: String) -> Bool {
        entries[deviceID] != nil || pending.contains { $0.expectedDeviceID == deviceID }
    }

    var verifyingSession: Session? {
        entries.values.first { $0.phase == .verifying }?.session
    }

    var identifiedSessions: [Session] { entries.values.map(\.session) }
    var pendingSessions: [Session] { pending.map(\.session) }

    /// MD-1 addressing: the session of this device only while it is connected (authenticated).
    /// Never falls back to another device and never consults the routed (active) peer.
    func connectedSession(for deviceID: String) -> Session? {
        guard let entry = entries[deviceID], entry.phase == .connected else { return nil }
        return entry.session
    }

    /// MD-1 receive identity: the device a message on this session comes from, only while the
    /// session is connected. Pending or handshaking sessions have no sender identity yet.
    func connectedDeviceID(of session: Session) -> String? {
        guard let id = deviceID(of: session), entries[id]?.phase == .connected else { return nil }
        return id
    }

    /// MD-1 addressed delivery: hands exactly the connected session of `deviceID` to `deliver`.
    /// Returns false (nothing delivered) when that device is not connected.
    @discardableResult
    func deliver(to deviceID: String, _ deliver: (Session) -> Bool) -> Bool {
        guard let session = connectedSession(for: deviceID) else { return false }
        return deliver(session)
    }
}

// MARK: - Routing compatibility seam

enum DeviceRoutingMode: String {
    /// Several devices may be connected; one is selected for today's single-peer features.
    case singleActive
    /// Several devices may be active. Features will route by deviceId once they are migrated;
    /// until then the legacy single-peer features still read `activePeer`.
    case multipleActive
}

enum DeviceRouting {
    /// The device today's single-peer features use. A pure function of the connected sessions and
    /// the user's preference: it never changes trust, capabilities or connection state.
    /// Preferred device if connected, otherwise the earliest-connected device.
    static func activePeer(
        mode: DeviceRoutingMode,
        preferredDeviceID: String?,
        connected: [(deviceID: String, order: Int)]
    ) -> String? {
        // Both modes select the same legacy peer until features route by deviceId themselves.
        _ = mode
        if let preferredDeviceID, connected.contains(where: { $0.deviceID == preferredDeviceID }) {
            return preferredDeviceID
        }
        return connected.min { $0.order < $1.order }?.deviceID
    }

    /// One-time migration from the single-device era: the only trusted device becomes the
    /// preferred one, so an existing user keeps routing features to the same device.
    static func migratedPreferredDeviceID(stored: String?, migrated: Bool, trustedDeviceIDs: Set<String>) -> String? {
        if let stored { return stored }
        guard !migrated, trustedDeviceIDs.count == 1 else { return nil }
        return trustedDeviceIDs.first
    }
}

// MARK: - Reconnect

enum ReconnectPlanner {
    /// Trusted, discovered devices without a session or dial in flight. Per pair the lower deviceId
    /// dials (the higher one accepts); no platform takes part in the decision.
    static func discoveryDialTargets(
        localDeviceID: String,
        trustedDeviceIDs: Set<String>,
        presence: [String: PeerPresence],
        endpointIndex: (String) -> Int = { _ in 0 },
        isBusy: (String) -> Bool
    ) -> [(deviceID: String, endpoint: PeerEndpoint)] {
        presence.keys.sorted().compactMap { id in
            guard trustedDeviceIDs.contains(id), localDeviceID < id, !isBusy(id),
                  let endpoints = presence[id]?.endpoints, !endpoints.isEmpty else { return nil }
            // Retries rotate through a device's endpoints, so a stale advert cannot pin every attempt.
            return (id, endpoints[endpointIndex(id) % endpoints.count])
        }
    }
}

// MARK: - Device directory (MD-1)

/// Platform hint of a device. Comes from discovery adverts or the trust record's metadata, so it is
/// descriptive only: it may decide what is *offered*, never who is trusted or what is authorized.
enum DevicePlatform: String, Equatable {
    case android
    case macos
    case unknown

    init(hint: String?) {
        self = hint.flatMap { DevicePlatform(rawValue: $0.lowercased()) } ?? .unknown
    }
}

/// Device kind hint (TXT `type` / trust metadata). Descriptive only, like `DevicePlatform`.
enum DeviceKind: String, Equatable {
    case phone
    case tablet
    case computer
    case unknown

    init(hint: String?) {
        self = hint.flatMap { DeviceKind(rawValue: $0.lowercased()) } ?? .unknown
    }
}

/// What a device appears to be: platform + kind, and the roles derived from them. Never identity,
/// trust or authorization; used only to decide what Bridgey offers.
struct DeviceProfile: Equatable {
    let platform: DevicePlatform
    let kind: DeviceKind

    /// The device that owns a cellular line (places and receives phone calls): an Android phone.
    var ownsCellularLine: Bool { platform == .android && kind == .phone }
}

/// One device as routing and UI see it. A read-only projection of Trust (name, metadata),
/// Presence (hints) and the session table (state, capabilities); never a source of truth.
struct DeviceDirectoryEntry: Equatable {
    let deviceID: String
    let name: String
    let isTrusted: Bool
    let connection: PeerConnectionState
    /// The peer's last features.update for the current session (key present = the peer's software
    /// knows the feature, value = the peer grants it to us). Nil until it arrives.
    let capabilities: [String: Bool]?
    let platform: DevicePlatform
    let kind: DeviceKind
    /// The device today's single-peer features use (`activePeer`). Routing only.
    let isRouted: Bool

    var profile: DeviceProfile { DeviceProfile(platform: platform, kind: kind) }
}

enum DeviceDirectory {
    struct TrustedDevice {
        let deviceID: String
        let name: String
        let platform: String?
        let deviceType: String?
    }

    /// Every trusted device plus every connected device, sorted by name. Metadata recorded on an
    /// authenticated connection wins over live discovery hints (anyone can advertise those); the
    /// session's announced name wins over the stored name.
    static func entries(
        trusted: [TrustedDevice],
        presence: [String: PeerPresence],
        connectedNames: [String: String],
        state: (String) -> PeerConnectionState,
        capabilities: (String) -> [String: Bool]?,
        routedDeviceID: String?
    ) -> [DeviceDirectoryEntry] {
        let trustedByID = Dictionary(trusted.map { ($0.deviceID, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(trustedByID.keys).union(connectedNames.keys)
        return ids.map { id in
            let record = trustedByID[id]
            let hints = presence[id]
            return DeviceDirectoryEntry(
                deviceID: id,
                name: connectedNames[id] ?? record?.name ?? hints?.name ?? "Bridgey device",
                isTrusted: record != nil,
                connection: state(id),
                capabilities: capabilities(id),
                platform: DevicePlatform(hint: record?.platform ?? hints?.platform),
                kind: DeviceKind(hint: record?.deviceType ?? hints?.deviceType),
                isRouted: id == routedDeviceID
            )
        }.sorted { ($0.name.lowercased(), $0.deviceID) < ($1.name.lowercased(), $1.deviceID) }
    }
}

// MARK: - Per-device lifecycle (MD-1)

/// Per-device lifecycle events for code that keeps per-device state. Explicit methods, no bus.
protocol PeerLifecycleObserver: AnyObject {
    func sessionStarted(deviceID: String)
    func sessionEnded(deviceID: String)
    /// The local grant for this device or the peer's grant to us (features.update) changed.
    func authorizationChanged(deviceID: String)
}

/// Emits per-device lifecycle events, driven by the session table. Events are bound to the session
/// object: `sessionEnded` is emitted only by the session whose `sessionStarted` was emitted, exactly
/// once, so an old session ending can never end a newer one and one device never ends another.
/// If a device's previous session was never reported ended, starting a new one reports it first.
/// Main thread (PairingCoordinator is @MainActor).
final class PeerLifecycle {
    private struct WeakObserver { weak var value: PeerLifecycleObserver? }
    private var observers: [WeakObserver] = []
    private var startedSessions: [String: ObjectIdentifier] = [:]

    var startedDeviceIDs: Set<String> { Set(startedSessions.keys) }

    func addObserver(_ observer: PeerLifecycleObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
        observers.append(WeakObserver(value: observer))
    }

    func removeObserver(_ observer: PeerLifecycleObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }

    /// `isCurrent` must confirm that `session` is still the connected session of `deviceID`.
    func sessionStarted(deviceID: String, session: AnyObject, isCurrent: () -> Bool = { true }) {
        let token = ObjectIdentifier(session)
        guard isCurrent(), startedSessions[deviceID] != token else { return }
        if startedSessions[deviceID] != nil { live.forEach { $0.sessionEnded(deviceID: deviceID) } }
        startedSessions[deviceID] = token
        live.forEach { $0.sessionStarted(deviceID: deviceID) }
    }

    func sessionEnded(deviceID: String, session: AnyObject) {
        guard startedSessions[deviceID] == ObjectIdentifier(session) else { return }
        startedSessions[deviceID] = nil
        live.forEach { $0.sessionEnded(deviceID: deviceID) }
    }

    func authorizationChanged(deviceIDs: Set<String>) {
        for id in deviceIDs.sorted() { live.forEach { $0.authorizationChanged(deviceID: id) } }
    }

    private var live: [PeerLifecycleObserver] { observers.compactMap(\.value) }
}

enum DeviceAuthorization {
    /// Devices whose local grants changed between two settings snapshots. A global change affects
    /// every device in `devices`; a per-device change affects only that device. Devices outside
    /// `devices` (e.g. just forgotten) are never reported.
    static func changedDevices<Feature: Hashable>(
        oldGlobal: [Feature: Bool],
        newGlobal: [Feature: Bool],
        oldPerDevice: [String: [Feature: Bool]],
        newPerDevice: [String: [Feature: Bool]],
        devices: Set<String>
    ) -> Set<String> {
        if oldGlobal != newGlobal { return devices }
        let candidates = Set(oldPerDevice.keys).union(newPerDevice.keys).intersection(devices)
        return Set(candidates.filter { oldPerDevice[$0] != newPerDevice[$0] })
    }
}

// MARK: - features.update

enum PeerFeatureState {
    /// The real local feature state for one peer. Every connected session receives this, active or
    /// not: inactivity is routing, never a capability.
    static func payload(for deviceID: String, isEnabled: (BridgeyFeature, String) -> Bool) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map { ($0.rawValue, isEnabled($0, deviceID)) })
    }
}
