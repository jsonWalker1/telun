import Foundation
import Network
import TelunTlsAuth
import TelunTlsTransport

/// TLS STEP 3 (plan/tls-clean-roadmap.md): the control connection over TLS 1.3. One listener and the dialer: TLS with a throw-away
/// in-memory leaf (the platform accepts any certificate), the ALPN protocol `telun/1` required after the handshake, then `tls.auth`
/// proves the device identity and TlsConnectionRegistry registers the session. Nothing here decides trust.
///
/// The only transport to a phone since TLS step 5, on 42458 (the port V1 used; the provisional 42459 is gone with V1).
/// Main actor: the registry, the trust adapters and the coordinator it reports to are main-thread types; Network.framework callbacks
/// arrive on `queue` and hop to main.
@MainActor
final class TlsControlTransport {
    static let port: UInt16 = 42_458
    static let alpn = "telun/1"

    /// An authenticated session, with the TLS connection underneath (path diagnostics only) and the side that dialled.
    struct Adopted {
        let session: TlsSession
        let connection: NWConnection
        let initiatedLocally: Bool
    }

    let registry: TlsConnectionRegistry
    private let localDeviceID: String
    private let trust: MacTrustRegistry
    private let identity: TlsIdentityLifecycle
    private let macIdentity: MacIdentity
    private let queue = DispatchQueue(label: "dev.telun.tls.control")
    private let clock = SystemMonotonicClock()
    private let limits = TlsAuthLimits()
    private let known: KnownSources
    private let budget: SigningBudget
    private var leaf: TlsLeafIdentity?
    private var listener: NWListener?
    /// Between start() and stop(); a failed listener is replaced only while running (C-10).
    private var running = false
    private var listenerRestarts = 0
    /// The TLS connection of every attempt still running or registered, by attempt.
    private var connections: [TlsAttemptID: (connection: NWConnection, initiatedLocally: Bool)] = [:]
    private var handles: [TlsAttemptID: HandshakeHandle] = [:]
    /// Audit C-03 / TLS audit S-2: every accepted TCP connection is admitted (pending and rate limits per source) BEFORE any TLS work
    /// (interfaces.md C3, wire.md §6, §7); its ticket is released when the attempt authenticates, is handed to pairing or ends.
    private let admission: ListenerAdmission
    private var tickets: [TlsAttemptID: AdmissionTicket] = [:]
    /// Monotonic (review I-2: a wall clock set back would silence the refusals).
    private var lastRefusalRecordedAt: TimeInterval?
    /// The attempt of each device's dial in flight (abandonDial).
    private var dialAttempts: [String: TlsAttemptID] = [:]
    /// Devices with a dial in flight: at most one per device (hardware 2026-12-13: parallel redials raced each other in the arbitration).
    private var dialing: Set<String> = []
    private let sinkAdapter = SinkAdapter()

    var onAdopted: (Adopted) -> Void = { _ in }
    var onEnded: (TlsSession, TlsEnd) -> Void = { _, _ in }
    var onAttemptEnded: (_ expectedPeer: String?, _ end: TlsAttemptEnd) -> Void = { _, _ in }
    var record: (_ event: String, _ outcome: String, _ peer: String?) -> Void = { _, _, _ in }
    /// TLS STEP 4: an incoming `telun-pair/1` connection while a QR offer exists (decided by the coordinator); nil closes it.
    var pairingAllowed: (_ source: String?) -> Bool = { _ in false }
    var onPairing: (PairTlsChannel) -> Void = { _ in }

    init(localDeviceID: String, trust: MacTrustRegistry, identity: TlsIdentityLifecycle, macIdentity: MacIdentity) {
        self.localDeviceID = localDeviceID
        self.trust = trust
        self.identity = identity
        self.macIdentity = macIdentity
        known = KnownSources(limits: limits, clock: clock)
        budget = SigningBudget(limits: limits, clock: clock, known: known)
        admission = ListenerAdmission(limits: limits, clock: clock, known: known)
        registry = TlsConnectionRegistry(environment: .init(
            localDeviceID: localDeviceID, pins: TlsPinDirectory(trust: trust), revocations: TlsRevocationView(trust: trust),
            identity: identity, trustGeneration: { [trust] in trust.trustGeneration(of: $0) }))
        sinkAdapter.owner = self
        registry.sink = sinkAdapter
    }

    // MARK: lifecycle

    func start() {
        running = true
        guard listener == nil, let leaf = currentLeaf() else { return }
        do {
            // Shared port (owner decision 2026-12-13): the control connection and, while a QR offer exists, pairing (pair-v1).
            let listener = try NWListener(using: TlsTransportParameters.make(identity: leaf, queue: queue, alpn: [Self.alpn, PairTls.alpn]),
                                          on: NWEndpoint.Port(rawValue: Self.port)!)
            listener.newConnectionHandler = { [weak self] connection in
                DispatchQueue.main.async { self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready: DispatchQueue.main.async { self?.listenerRestarts = 0 }
                case let .failed(error):
                    DispatchQueue.main.async {
                        guard let self, let listener, self.listener === listener else { return }
                        self.listenerFailed(String(describing: error))
                    }
                default: break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
            record("listener_started", "ok", nil)
        } catch {
            listenerFailed(String(describing: error))
        }
    }

    func stop() {
        running = false
        listener?.cancel()
        listener = nil
        registry.abortAll()
    }

    /// Audit C-10: a failed listener is replaced after the reconnect backoff (1, 2, 4 … 30 s) for as long as the transport runs. It
    /// used to be only recorded, and `start()` never got past its guard again: the phone could no longer connect to this Mac.
    private func listenerFailed(_ reason: String) {
        listener?.cancel()
        listener = nil
        let delay = reconnectDelay(attempt: listenerRestarts)
        listenerRestarts += 1
        record("listener_down", reason, nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.running, self.listener == nil else { return }
            self.start()
        }
    }

    /// Hardware 2026-12-26 (C-17 follow-up): the Mac joined the phone's hotspot while a dial to the phone's old hostname was still
    /// connecting; the hotspot dial was skipped as "in flight" and the old one held the slot for its whole 15 s deadline. A new
    /// address or network ends such a dial (a neutral local end: no retry of its own) so the new target is dialled at once.
    /// True when a dial was ended.
    @discardableResult
    func abandonDial(deviceID: String) -> Bool {
        guard let id = dialAttempts[Self.slot(deviceID)], let state = registry.state(of: id), state == .connecting || state == .authenticating else { return false }
        record("dial_abandoned", state == .connecting ? "connecting" : "authenticating", deviceID)
        registry.attemptFailed(id, .localClose)
        connections[id]?.connection.cancel()
        return true
    }

    /// Audit C-21: the dial slot of a device by its canonical id, so adding and removing agree whatever the casing (a successful
    /// dial is released by the registry's canonical `peerDeviceID`).
    nonisolated static func slot(_ deviceID: String) -> String { DeviceIds.canonical(deviceID) ?? deviceID }

    /// Audit C-20: whether a dial to `deviceID` is in flight (a `dial` that returned false for another reason started nothing).
    func isDialing(_ deviceID: String) -> Bool { dialing.contains(Self.slot(deviceID)) }

    /// One dial to `deviceID` at `host`. Results arrive through `onAdopted` or `onAttemptEnded`.
    /// False when no attempt started (no leaf, a dial already in flight, no identity): then no `onAttemptEnded` follows.
    @discardableResult
    func dial(host: String, deviceID: String) -> Bool {
        guard let leaf = currentLeaf() else { return false }
        guard dialing.insert(Self.slot(deviceID)).inserted else { record("dial_skipped", "in_flight", deviceID); return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: Self.port)!,
                                      using: TlsTransportParameters.make(identity: leaf, queue: queue, alpn: [Self.alpn], connectTimeoutSeconds: 5))
        return run(connection, leaf: leaf, initiatedLocally: true, expectedPeer: deviceID)
    }

    private func accept(_ connection: NWConnection) {
        guard let ticket = admit(connection) else { return }
        guard let leaf = currentLeaf() else { ticket.release(); connection.cancel(); return }
        run(connection, leaf: leaf, initiatedLocally: false, expectedPeer: nil, ticket: ticket)
    }

    /// The admission of one accepted connection (audit C-03); nil when it was refused and cancelled before it started.
    private func admit(_ connection: NWConnection) -> AdmissionTicket? {
        let refusal: String
        switch Self.remoteAddress(connection).map(admission.admit) {
        case .admit(let ticket)?: return ticket
        // The same tokens as Android's (QA R10).
        case .refuseBeforeTLS(.rate)?: refusal = "rate"
        case .refuseBeforeTLS(.pendingPerSource)?: refusal = "pending_per_source"
        case .refuseBeforeTLS(.pendingTotal)?: refusal = "pending_total"
        case nil: refusal = "no_address"
        }
        connection.cancel()
        // A flood is recorded, not each connection of it (at most one entry per window).
        let now = ProcessInfo.processInfo.systemUptime
        if lastRefusalRecordedAt.map({ now - $0 >= 10 }) ?? true {
            lastRefusalRecordedAt = now
            record("admission_refused", refusal, nil)
        }
        return nil
    }

    static func remoteAddress(_ connection: NWConnection) -> RemoteAddress? {
        guard case let .hostPort(host, _) = connection.endpoint else { return nil }
        switch host {
        case .ipv4(let address): return RemoteAddress(bytes: [UInt8](address.rawValue))
        case .ipv6(let address): return RemoteAddress(bytes: [UInt8](address.rawValue))
        default: return nil
        }
    }

    // MARK: one connection: TLS, ALPN check, tls.auth, registration

    @discardableResult
    private func run(_ connection: NWConnection, leaf: TlsLeafIdentity, initiatedLocally: Bool, expectedPeer: String?, ticket: AdmissionTicket? = nil) -> Bool {
        guard let environment = authEnvironment(), let signer = TlsIdentitySigner(lifecycle: identity, identity: macIdentity) else {
            ticket?.release()
            connection.cancel()
            record("attempt_refused", "identity_not_active", expectedPeer)
            if let expectedPeer { dialing.remove(Self.slot(expectedPeer)) }
            return false
        }
        var stream: NWByteStream?
        var attempt: TlsAttemptID?
        /// Set when the connection became a pairing channel: ending its tls.auth attempt must not close it (hardware 2026-12-13).
        var handedOverToPairing = false
        // nil: end the handshake; a device id: that device was revoked while the handshake runs.
        guard let id = registry.beginAttempt(initiatedLocally: initiatedLocally, expectedPeer: expectedPeer, authEnvironment: environment, cancel: { [weak self] revoked in
            MainThreadConfinement.perform {
                guard let self, !handedOverToPairing else { return }
                if let revoked, let handle = attempt.flatMap({ self.handles[$0] }) { handle.revocationChanged(deviceID: revoked); return }
                stream?.close()
                connection.cancel()
            }
        }) else {
            ticket?.release()
            connection.cancel()
            if let expectedPeer { dialing.remove(Self.slot(expectedPeer)) }
            return false
        }
        attempt = id
        connections[id] = (connection, initiatedLocally)
        if let expectedPeer { dialAttempts[Self.slot(expectedPeer)] = id }
        if let ticket { tickets[id] = ticket }
        connection.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                switch state {
                case .ready:
                    // TLS STEP 4: pairing on the same port, only incoming and only while an offer exists; never through tls.auth.
                    if !initiatedLocally, NetworkTlsFacts.negotiatedProtocol(of: connection) == PairTls.alpn {
                        handedOverToPairing = true
                        self.tickets.removeValue(forKey: id)?.release()
                        self.connections[id] = nil
                        self.registry.attemptFailed(id, .localClose)
                        self.handOverPairing(connection, leaf: leaf)
                        return
                    }
                    // ALPN is not enforcement (Conscrypt completes without a protocol): require ours, else close before any byte.
                    guard NetworkTlsFacts.negotiatedProtocol(of: connection) == Self.alpn else {
                        self.record("alpn_refused", NetworkTlsFacts.negotiatedProtocol(of: connection) ?? "none", expectedPeer)
                        self.registry.attemptFailed(id, .authenticationFailed)
                        connection.cancel()
                        return
                    }
                    guard case let .success(facts) = NetworkTlsFacts.extract(from: connection, ownLeafPublicKey: leaf.publicKey) else {
                        self.registry.attemptFailed(id, .authenticationFailed)
                        connection.cancel()
                        return
                    }
                    guard self.registry.markAuthenticating(id) else { connection.cancel(); return }
                    let byteStream = NWByteStream(connection: connection, queue: self.queue)
                    stream = byteStream
                    let authenticator = TlsAuthenticator(environment: environment, signer: signer, timers: DispatchTimerPort(queue: self.queue))
                    let completion = self.registry.completion(for: id)
                    let handle: HandshakeHandle
                    if let expectedPeer {
                        handle = authenticator.authenticateAsDialer(stream: byteStream, facts: facts, intendedAcceptorID: expectedPeer, completion: completion)
                    } else {
                        handle = authenticator.authenticateAsAcceptor(stream: byteStream, facts: facts, completion: completion)
                    }
                    self.handles[id] = handle
                case .waiting where initiatedLocally:
                    // No route now: Network.framework would wait silently and hold the per-device dial. Fail it; the owner retries with backoff.
                    if self.registry.state(of: id)?.isTerminal == false { self.registry.attemptFailed(id, .transportFailed) }
                    connection.cancel()
                case .failed, .cancelled:
                    if self.registry.state(of: id)?.isTerminal == false { self.registry.attemptFailed(id, .peerClosed) }
                default:
                    break
                }
            }
        }
        connection.start(queue: queue)
        // No dial holds the per-device slot forever: not authenticated after the deadline (still connecting, or in tls.auth, which
        // hung 2026-12-25 right after a reinstall), fail it so the owner retries. Audit C-03 / TLS audit S-2: an accepted connection gets
        // the same deadline from its accept, whatever it sends or does not send, so it cannot hold its descriptor and admission ticket for good.
        DispatchQueue.main.asyncAfter(deadline: .now() + dialDeadline) { [weak self] in
            guard let self, let state = self.registry.state(of: id), state == .connecting || state == .authenticating else { return }
            self.record(initiatedLocally ? "dial_deadline" : "accept_deadline", state == .connecting ? "connecting" : "authenticating", expectedPeer)
            self.registry.attemptFailed(id, .transportFailed)
            connection.cancel()
        }
        return true
    }

    private func handOverPairing(_ connection: NWConnection, leaf: TlsLeafIdentity) {
        let source = Self.sourceHost(connection)
        guard pairingAllowed(source),
              case let .success(facts) = NetworkTlsFacts.extract(from: connection, ownLeafPublicKey: leaf.publicKey, label: PairTls.exporterLabel) else {
            record("pairing_refused", pairingAllowed(source) ? "facts" : "not_allowed", nil)
            connection.cancel()
            return
        }
        onPairing(PairTlsChannel(connection: connection, queue: queue, exporter: facts.exporter, ownLeaf: leaf.publicKey,
                                 peerLeaf: facts.peerLeafPublicKey, source: source))
    }

    /// The remote host of a connection, as a per-source key (no port).
    static func sourceHost(_ connection: NWConnection) -> String? {
        guard case let .hostPort(host, _) = connection.currentPath?.remoteEndpoint ?? connection.endpoint else { return nil }
        return "\(host)"
    }

    private func authEnvironment() -> TlsAuthEnvironment? {
        guard case .active(let key, _) = identity.authorization() else { return nil }
        return TlsAuthEnvironment(ownDeviceID: localDeviceID, ownIdentityKey: key, pins: TlsPinDirectory(trust: trust),
                                  revocations: TlsRevocationView(trust: trust), budget: budget, limits: limits, clock: clock)
    }

    /// The throw-away leaf of this run (rotation is a later step); nil when the platform could not make one.
    private func currentLeaf() -> TlsLeafIdentity? {
        if let leaf { return leaf }
        guard let made = try? TlsLeafIdentityFactory.make() else {
            record("leaf_failed", "error", nil)
            return nil
        }
        leaf = made
        return made
    }

    // MARK: registry events

    fileprivate func registered(_ session: TlsSession) {
        dialing.remove(Self.slot(session.peerDeviceID))
        tickets.removeValue(forKey: session.id)?.release()
        if dialAttempts[Self.slot(session.peerDeviceID)] == session.id { dialAttempts[Self.slot(session.peerDeviceID)] = nil }
        guard let entry = connections[session.id] else { session.close(); return }
        handles[session.id] = nil
        onAdopted(Adopted(session: session, connection: entry.connection, initiatedLocally: entry.initiatedLocally))
    }

    fileprivate func ended(_ session: TlsSession, _ reason: TlsEnd) {
        connections[session.id]?.connection.cancel()
        connections[session.id] = nil
        onEnded(session, reason)
    }

    fileprivate func attemptEnded(_ id: TlsAttemptID, expectedPeer: String?, end: TlsAttemptEnd) {
        connections[id]?.connection.cancel()
        connections[id] = nil
        handles[id] = nil
        tickets.removeValue(forKey: id)?.release()
        if let expectedPeer {
            dialing.remove(Self.slot(expectedPeer))
            if dialAttempts[Self.slot(expectedPeer)] == id { dialAttempts[Self.slot(expectedPeer)] = nil }
        }
        onAttemptEnded(expectedPeer, end)
    }

    /// The registry holds its sink weakly and calls it on the main thread.
    private final class SinkAdapter: TlsSessionSink {
        weak var owner: TlsControlTransport?
        func sessionRegistered(_ session: TlsSession) { MainActor.assumeIsolated { owner?.registered(session) } }
        func sessionEnded(_ session: TlsSession, reason: TlsEnd) { MainActor.assumeIsolated { owner?.ended(session, reason) } }
        func attemptEnded(_ id: TlsAttemptID, expectedPeer: String?, end: TlsAttemptEnd) {
            MainActor.assumeIsolated { owner?.attemptEnded(id, expectedPeer: expectedPeer, end: end) }
        }
    }
}

/// TLS STEP 4: one pair-v1 connection (pairing-tls.md): line-JSON messages over the TLS connection, nothing else. It is a distinct type
/// from a TlsSession and can never reach the message router or become a session (pairing.md §3.1: PairingChannel).
@MainActor
final class PairTlsChannel {
    let connection: NWConnection
    let exporter: Data
    let ownLeaf: Data
    let peerLeaf: Data
    /// The remote host (per-source bad binder limit).
    let source: String?
    private let queue: DispatchQueue
    private var buffer = Data()
    private var closed = false
    var onMessage: (PairTls.Message) -> Void = { _ in }
    var onClosed: () -> Void = {}

    init(connection: NWConnection, queue: DispatchQueue, exporter: Data, ownLeaf: Data, peerLeaf: Data, source: String?) {
        self.connection = connection; self.queue = queue; self.exporter = exporter; self.ownLeaf = ownLeaf; self.peerLeaf = peerLeaf; self.source = source
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: DispatchQueue.main.async { self?.finish() }
            default: break
            }
        }
        read()
    }

    func send(_ message: PairTls.Message) {
        guard !closed else { return }
        connection.send(content: PairTls.encode(message), completion: .contentProcessed { _ in })
    }

    /// Sends `last` (if any), then closes once it left.
    func close(after last: PairTls.Message? = nil) {
        guard !closed else { return }
        if let last {
            connection.send(content: PairTls.encode(last), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                DispatchQueue.main.async { self?.connection.cancel() }
            })
        } else {
            connection.cancel()
        }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: PairTls.maxLineBytes) { [weak self] data, _, complete, error in
            DispatchQueue.main.async {
                guard let self, !self.closed else { return }
                if let data { self.buffer.append(data) }
                while let newline = self.buffer.firstIndex(of: 0x0A) {
                    let line = Data(self.buffer[..<newline])
                    self.buffer.removeSubrange(...newline)
                    guard let message = PairTls.decode(line) else { self.connection.cancel(); return }
                    self.onMessage(message)
                    if self.closed { return }
                }
                if self.buffer.count > PairTls.maxLineBytes || complete || error != nil { self.connection.cancel(); return }
                self.read()
            }
        }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        onClosed()
    }
}
