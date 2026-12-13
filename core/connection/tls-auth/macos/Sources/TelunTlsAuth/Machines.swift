import CryptoKit
import Foundation

// interfaces.md section 4.3: the two pure state machines. No I/O: events in, actions out, ports queried synchronously at every decision point.

public struct TlsFacts {
    public let exporter: Data
    public let ownLeafPublicKey: Data
    public let peerLeafPublicKey: Data
    public let remote: Endpoint
    public init(exporter: Data, ownLeafPublicKey: Data, peerLeafPublicKey: Data, remote: Endpoint) {
        self.exporter = exporter; self.ownLeafPublicKey = ownLeafPublicKey; self.peerLeafPublicKey = peerLeafPublicKey; self.remote = remote
    }
    /// Fail closed: a missing, short or all-zero exporter and malformed leaf keys never reach the protocol.
    var isUsable: Bool {
        exporter.count == 32 && exporter.contains(where: { $0 != 0 }) && ownLeafPublicKey.count == 65 && peerLeafPublicKey.count == 65
    }
}

public struct TlsAuthEnvironment {
    public let ownDeviceID: String
    public let ownIdentityKey: Data
    public let pins: PinDirectory
    public let revocations: RevocationView
    public let budget: SigningBudget
    public let limits: TlsAuthLimits
    public let clock: MonotonicClock
    public init(ownDeviceID: String, ownIdentityKey: Data, pins: PinDirectory, revocations: RevocationView, budget: SigningBudget, limits: TlsAuthLimits, clock: MonotonicClock) {
        self.ownDeviceID = ownDeviceID; self.ownIdentityKey = ownIdentityKey; self.pins = pins; self.revocations = revocations
        self.budget = budget; self.limits = limits; self.clock = clock
    }
}

public struct AuthenticatedPeer: Equatable {
    public let deviceID: String
    public let identityKey: Data
    /// SHA-256 of the TLS exporter of THIS connection. Both ends of one connection compute the same value, and two connections never do, so it names the connection
    /// itself: arbitration uses it to break a tie between two connections started by the same side. It is not secret key material (a one-way hash).
    public let connectionID: Data
}

enum TimerKind: Hashable { case helloTimeout, handshakeTimeout }

/// Why an acceptor closed without a reply. Only for local diagnostics: the peer never learns it.
public enum LocalReason: Equatable {
    case notReady, malformed, notHello, wrongAcceptor, unpinnedDialer, revoked, unsupportedVersion, budgetExhausted
    case keyRefused, badDialerSignature, timeout, peerClosed, protocolViolation
    /// The pin or revocation store could not answer: refused (fail closed) but not a fact about the dialer (CR-2).
    case storeUnavailable
}

enum MachineEvent {
    case tlsReady(TlsFacts)
    case bytes(Data)
    case signature(SignOutcome)
    case timer(TimerKind)
    case peerClosed
    case revocationChanged(deviceID: String)
}

enum MachineAction {
    case send(Data)
    case requestSignature(Data, interaction: SignInteraction)
    case startTimer(TimerKind, after: TimeInterval)
    case closeSilently(LocalReason, minimumDeadline: TimeInterval)
    case close(TlsAuthFailure)
    case authenticated(AuthenticatedPeer, leftover: Data)
}

protocol TlsAuthMachine { mutating func handle(_ event: MachineEvent) -> [MachineAction] }

// MARK: - acceptor

struct AcceptorMachine: TlsAuthMachine {
    private enum State { case awaitTls, awaitHello, awaitSignature, awaitDialer, finished }
    private let env: TlsAuthEnvironment
    private var state = State.awaitTls
    private var facts: TlsFacts?
    private var buffer = Data()
    private var permit: SigningPermit?
    private var dialerID = ""
    private var version: UInt8 = TlsAuthLimits.protocolVersion

    init(environment: TlsAuthEnvironment) { env = environment }

    private mutating func fail(_ reason: LocalReason) -> [MachineAction] {
        state = .finished
        permit?.settle(authenticated: false)            // the charge stays: only a completed tls.auth releases it
        permit = nil
        return [.closeSilently(reason, minimumDeadline: env.limits.silentCloseDeadline)]
    }

    private func context(role: Role, pin: PinnedPeer, facts: TlsFacts) -> Data {
        TlsAuthContext.bytes(role: role, version: version, purpose: TlsAuthLimits.purposeControl, dialerID: dialerID, acceptorID: env.ownDeviceID, dialerLeaf: facts.peerLeafPublicKey,
                             acceptorLeaf: facts.ownLeafPublicKey, dialerIdentity: pin.identityKey, acceptorIdentity: env.ownIdentityKey, exporter: facts.exporter)
    }

    /// Re-read at every decision point (TOCTOU): the pin must be the same and no revocation may be pending. nil = still valid; otherwise the reason to refuse. Fail closed:
    /// an unavailable store refuses (`storeUnavailable`), it is never read as "valid".
    private func invalidReason(_ pin: PinnedPeer) -> LocalReason? {
        switch env.pins.lookup(deviceID: dialerID) {
        case .pinned(let current): if current != pin { return .revoked }
        case .absent: return .revoked
        case .unavailable: return .storeUnavailable
        }
        switch env.revocations.status(dialerID) {
        case .clear: return nil
        case .pending: return .revoked
        case .unavailable: return .storeUnavailable
        }
    }

    private var pin: PinnedPeer?

    mutating func handle(_ event: MachineEvent) -> [MachineAction] {
        if state == .finished { return [] }
        switch event {
        case .tlsReady(let f):
            guard state == .awaitTls else { return fail(.protocolViolation) }
            guard f.isUsable else { return fail(.malformed) }
            facts = f; state = .awaitHello
            return [.startTimer(.helloTimeout, after: env.limits.helloTimeout), .startTimer(.handshakeTimeout, after: env.limits.handshakeTimeout)]

        case .timer(let kind):
            switch kind {
            case .helloTimeout: return state == .awaitHello ? fail(.timeout) : []
            case .handshakeTimeout: return state == .awaitTls ? [] : fail(.timeout)
            }

        case .peerClosed: return fail(.peerClosed)

        case .revocationChanged(let id):
            return (state == .awaitSignature || state == .awaitDialer) && id == dialerID ? fail(.revoked) : []

        case .signature(let outcome):
            guard state == .awaitSignature, let pin else { return [] }
            guard case .signed(let der) = outcome else { return fail(.keyRefused) }
            if let reason = invalidReason(pin) { return fail(reason) }     // forget or unpin while the signer worked
            state = .awaitDialer
            return [.send(TlsAuthCodec.encode(.authAcceptor(signature: der)))]

        case .bytes(let data):
            guard state != .awaitTls, let facts else { return fail(.notReady) }
            buffer.append(data)
            switch state {
            case .awaitHello: return receiveHello(facts)
            case .awaitSignature: return fail(.protocolViolation)       // the dialer must wait for auth_acceptor
            case .awaitDialer: return receiveDialer(facts)
            default: return []
            }
        }
    }

    private mutating func receiveHello(_ facts: TlsFacts) -> [MachineAction] {
        let frame: TlsAuthFrame?
        do { frame = try TlsAuthCodec.decode(&buffer, cap: env.limits.preAuthFrameCap) } catch { return fail(.malformed) }
        guard let frame else { return [] }
        guard case .hello(let hello) = frame else { return fail(.notHello) }
        if !buffer.isEmpty { return fail(.protocolViolation) }            // pipelined bytes behind hello
        guard hello.version >= env.limits.minimumVersion, hello.version <= TlsAuthLimits.protocolVersion else { return fail(.unsupportedVersion) }
        guard hello.acceptorID == env.ownDeviceID else { return fail(.wrongAcceptor) }
        guard hello.dialerID != hello.acceptorID else { return fail(.malformed) }
        let found: PinnedPeer
        switch env.pins.lookup(deviceID: hello.dialerID) {
        case .pinned(let peer): found = peer
        case .absent: return fail(.unpinnedDialer)
        case .unavailable: return fail(.storeUnavailable)
        }
        guard found.identityKey.count == 65, found.identityKey != env.ownIdentityKey else { return fail(.unpinnedDialer) }
        switch env.revocations.status(hello.dialerID) {
        case .clear: break
        case .pending: return fail(.revoked)
        case .unavailable: return fail(.storeUnavailable)
        }
        guard let reserved = env.budget.reserve(facts.remote.address) else { return fail(.budgetExhausted) }
        permit = reserved
        dialerID = hello.dialerID; version = hello.version; pin = found
        state = .awaitSignature
        return [.requestSignature(context(role: .acceptor, pin: found, facts: facts), interaction: .forbidden)]
    }

    private mutating func receiveDialer(_ facts: TlsFacts) -> [MachineAction] {
        guard let pin else { return fail(.protocolViolation) }
        let frame: TlsAuthFrame?
        do { frame = try TlsAuthCodec.decode(&buffer, cap: env.limits.preAuthFrameCap) } catch { return fail(.malformed) }
        guard let frame else { return [] }
        guard case .authDialer(let signature) = frame else { return fail(.protocolViolation) }
        if !buffer.isEmpty { return fail(.protocolViolation) }            // bytes behind auth_dialer: the dialer cannot send data before ok
        if let reason = invalidReason(pin) { return fail(reason) }
        guard P256Verifier.verify(publicKey: pin.identityKey, message: context(role: .dialer, pin: pin, facts: facts), derSignature: signature) else { return fail(.badDialerSignature) }
        if let reason = invalidReason(pin) { return fail(reason) }         // once more immediately before ok
        permit?.settle(authenticated: true)                              // releases the charge and makes the address known, in memory only
        permit = nil
        state = .finished
        return [.send(TlsAuthCodec.encode(.ok)), .authenticated(AuthenticatedPeer(deviceID: dialerID, identityKey: pin.identityKey, connectionID: Data(SHA256.hash(data: facts.exporter))), leftover: Data())]
    }
}

// MARK: - dialer

struct DialerMachine: TlsAuthMachine {
    private enum State { case awaitTls, awaitAcceptor, awaitSignature, awaitOk, finished }
    private let env: TlsAuthEnvironment
    private let intended: String
    private var state = State.awaitTls
    private var facts: TlsFacts?
    private var buffer = Data()
    private var pin: PinnedPeer?

    init(environment: TlsAuthEnvironment, intendedAcceptorID: String) { env = environment; intended = intendedAcceptorID }

    private mutating func fail(_ failure: TlsAuthFailure) -> [MachineAction] { state = .finished; return [.close(failure)] }
    private func refused() -> TlsAuthFailure { .endpointRefused(facts?.remote ?? Endpoint(address: .ipv4([0, 0, 0, 0]), port: 0)) }

    private func context(role: Role, pin: PinnedPeer, facts: TlsFacts) -> Data {
        TlsAuthContext.bytes(role: role, version: TlsAuthLimits.protocolVersion, purpose: TlsAuthLimits.purposeControl, dialerID: env.ownDeviceID, acceptorID: intended, dialerLeaf: facts.ownLeafPublicKey,
                             acceptorLeaf: facts.peerLeafPublicKey, dialerIdentity: env.ownIdentityKey, acceptorIdentity: pin.identityKey, exporter: facts.exporter)
    }

    /// CR-2: the dialer's decisions on the revocation record and the pin. `pending` and `absent` are FACTS the device holds (permanent); `unavailable` is a store that could not
    /// answer now (transient). Every branch FAILS CLOSED: nothing proceeds to a hello, a signature or `authenticated` on `unavailable`.
    private mutating func revocationBlock() -> [MachineAction]? {
        switch env.revocations.status(intended) {
        case .clear: return nil
        case .pending: return fail(.permanent(.revocationPending))
        case .unavailable: return fail(.transient(.storeUnavailable))
        }
    }

    /// nil when the pin is still exactly `pin`; absent or a different pin is permanent (a fact), unavailable is transient.
    private mutating func samePinOrFail(_ pin: PinnedPeer) -> [MachineAction]? {
        switch env.pins.lookup(deviceID: intended) {
        case .pinned(let current): return current == pin ? nil : fail(.permanent(.noPin))
        case .absent: return fail(.permanent(.noPin))
        case .unavailable: return fail(.transient(.storeUnavailable))
        }
    }

    mutating func handle(_ event: MachineEvent) -> [MachineAction] {
        if state == .finished { return [] }
        switch event {
        case .tlsReady(let f):
            guard state == .awaitTls else { return fail(.transient(.network)) }
            guard f.isUsable else { return fail(.transient(.network)) }
            facts = f
            if let blocked = revocationBlock() { return blocked }            // never dial a revoked peer
            state = .awaitAcceptor
            let hello = TlsAuthCodec.encode(.hello(Hello(version: TlsAuthLimits.protocolVersion, dialerID: env.ownDeviceID, acceptorID: intended)))
            return [.send(hello), .startTimer(.handshakeTimeout, after: env.limits.handshakeTimeout)]

        case .timer(let kind):
            return kind == .handshakeTimeout ? fail(.transient(.network)) : []

        case .peerClosed:
            return fail(.transient(state == .awaitSignature ? .network : .acceptorClosedSilently))

        case .revocationChanged(let id):
            return id == intended ? fail(.permanent(.revocationPending)) : []

        case .signature(let outcome):
            guard state == .awaitSignature, let pin else { return [] }
            switch outcome {
            case .userInteractionRequired: return fail(.keyNeedsUserInteraction)
            case .temporarilyUnavailable: return fail(.transient(.keyTemporarilyUnavailable))
            case .permanentFailure(let reason): return fail(.keyFailed(reason))
            case .signed(let der):
                if let blocked = revocationBlock() { return blocked }            // forget while the signer worked
                if let changed = samePinOrFail(pin) { return changed }
                state = .awaitOk
                return [.send(TlsAuthCodec.encode(.authDialer(signature: der)))]
            }

        case .bytes(let data):
            guard state != .awaitTls, let facts else { return fail(.transient(.network)) }
            buffer.append(data)
            switch state {
            case .awaitAcceptor: return receiveAcceptor(facts)
            case .awaitSignature: return fail(refused())               // the acceptor must wait for auth_dialer
            case .awaitOk: return receiveOk()
            default: return []
            }
        }
    }

    private mutating func receiveAcceptor(_ facts: TlsFacts) -> [MachineAction] {
        let frame: TlsAuthFrame?
        do { frame = try TlsAuthCodec.decode(&buffer, cap: env.limits.preAuthFrameCap) } catch { return fail(refused()) }
        guard let frame else { return [] }
        guard case .authAcceptor(let signature) = frame else { return fail(refused()) }
        if !buffer.isEmpty { return fail(refused()) }                     // pipelined bytes behind auth_acceptor
        let found: PinnedPeer
        switch env.pins.lookup(deviceID: intended) {
        case .pinned(let peer): found = peer
        case .absent: return fail(.permanent(.noPin))
        case .unavailable: return fail(.transient(.storeUnavailable))
        }
        guard found.identityKey.count == 65 else { return fail(.permanent(.noPin)) }
        if let blocked = revocationBlock() { return blocked }
        // The acceptor proves itself first; a rogue answer ends here and the dialer never signs.
        guard P256Verifier.verify(publicKey: found.identityKey, message: context(role: .acceptor, pin: found, facts: facts), derSignature: signature) else { return fail(refused()) }
        pin = found
        state = .awaitSignature
        return [.requestSignature(context(role: .dialer, pin: found, facts: facts), interaction: .forbidden)]
    }

    private mutating func receiveOk() -> [MachineAction] {
        let frame: TlsAuthFrame?
        do { frame = try TlsAuthCodec.decode(&buffer, cap: env.limits.preAuthFrameCap) } catch { return fail(refused()) }
        guard let frame else { return [] }
        guard case .ok = frame, let pin else { return fail(refused()) }
        // TA-2: the last look before success. A Forget or a pin change since the signature must not end in Authenticated (the acceptor does the same before it sends ok).
        if let blocked = revocationBlock() { return blocked }
        if let changed = samePinOrFail(pin) { return changed }
        state = .finished
        let leftover = buffer                                             // bytes behind ok are application data
        buffer = Data()
        return [.authenticated(AuthenticatedPeer(deviceID: intended, identityKey: pin.identityKey, connectionID: Data(SHA256.hash(data: facts?.exporter ?? Data()))), leftover: leftover)]
    }
}
