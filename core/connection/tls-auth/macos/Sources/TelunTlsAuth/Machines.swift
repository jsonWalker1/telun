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
}

enum TimerKind: Hashable { case helloTimeout, handshakeTimeout }

/// Why an acceptor closed without a reply. Only for local diagnostics: the peer never learns it.
public enum LocalReason: Equatable {
    case notReady, malformed, notHello, wrongAcceptor, unpinnedDialer, revoked, unsupportedVersion, budgetExhausted
    case keyRefused, badDialerSignature, timeout, peerClosed, protocolViolation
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
        TlsAuthContext.bytes(role: role, version: version, dialerID: dialerID, acceptorID: env.ownDeviceID, dialerLeaf: facts.peerLeafPublicKey,
                             acceptorLeaf: facts.ownLeafPublicKey, dialerIdentity: pin.identityKey, acceptorIdentity: env.ownIdentityKey, exporter: facts.exporter)
    }

    /// Re-read at every decision point (TOCTOU): the pin must be the same and no revocation may be pending.
    private func stillValid(_ pin: PinnedPeer) -> Bool {
        guard let current = env.pins.pinnedPeer(deviceID: dialerID), current == pin else { return false }
        return !env.revocations.isRevocationPending(dialerID)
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
            guard stillValid(pin) else { return fail(.revoked) }          // forget or unpin while the signer worked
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
        guard let found = env.pins.pinnedPeer(deviceID: hello.dialerID), found.identityKey.count == 65, found.identityKey != env.ownIdentityKey else { return fail(.unpinnedDialer) }
        guard !env.revocations.isRevocationPending(hello.dialerID) else { return fail(.revoked) }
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
        guard stillValid(pin) else { return fail(.revoked) }
        guard P256Verifier.verify(publicKey: pin.identityKey, message: context(role: .dialer, pin: pin, facts: facts), derSignature: signature) else { return fail(.badDialerSignature) }
        guard stillValid(pin) else { return fail(.revoked) }              // once more immediately before ok
        permit?.settle(authenticated: true)                              // releases the charge and makes the address known, in memory only
        permit = nil
        state = .finished
        return [.send(TlsAuthCodec.encode(.ok)), .authenticated(AuthenticatedPeer(deviceID: dialerID, identityKey: pin.identityKey), leftover: Data())]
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
        TlsAuthContext.bytes(role: role, version: TlsAuthLimits.protocolVersion, dialerID: env.ownDeviceID, acceptorID: intended, dialerLeaf: facts.ownLeafPublicKey,
                             acceptorLeaf: facts.peerLeafPublicKey, dialerIdentity: env.ownIdentityKey, acceptorIdentity: pin.identityKey, exporter: facts.exporter)
    }

    mutating func handle(_ event: MachineEvent) -> [MachineAction] {
        if state == .finished { return [] }
        switch event {
        case .tlsReady(let f):
            guard state == .awaitTls else { return fail(.transient(.network)) }
            guard f.isUsable else { return fail(.transient(.network)) }
            facts = f
            if env.revocations.isRevocationPending(intended) { return fail(.permanent(.revocationPending)) }   // never dial a revoked peer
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
                if env.revocations.isRevocationPending(intended) { return fail(.permanent(.revocationPending)) }   // forget while the signer worked
                guard env.pins.pinnedPeer(deviceID: intended) == pin else { return fail(.permanent(.noPin)) }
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
        guard let found = env.pins.pinnedPeer(deviceID: intended), found.identityKey.count == 65 else { return fail(.permanent(.noPin)) }
        if env.revocations.isRevocationPending(intended) { return fail(.permanent(.revocationPending)) }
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
        state = .finished
        let leftover = buffer                                             // bytes behind ok are application data
        buffer = Data()
        return [.authenticated(AuthenticatedPeer(deviceID: intended, identityKey: pin.identityKey), leftover: leftover)]
    }
}
