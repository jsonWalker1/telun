import Foundation
import TelunTlsAuth

// THE LIFECYCLE OWNER of TLS connections (C2-B, hardened). It owns attempts (a handshake and the session it may become), their tokens and their states. It does not
// decide who wins between two connections (ConnectionArbitration does, the same rule PeerSessionManager uses), it does not own the app's sessions (PeerSessionManager does).
//
// SERIALIZATION (macOS): this class is confined to the main thread, exactly like MacTrustRegistry, MacIdentity and TrustLifecycle (Forget runs on main). Every method is
// one uninterrupted main-thread turn, so "validate and commit" cannot interleave with a Forget. A caller that is not on main must hop first.
//
// LINEARIZATION POINTS
//  - registration: the commit inside `register`, after the LAST read of revocation, identity and pin in the same turn (and inside `transaction`, which on Android is
//    TrustTransactions.underLock). A Forget is either entirely before it (the pin is gone: rejected, the channel closed) or entirely after it (the session is registered
//    and `abort(peer:)` or the use gate closes it).
//  - Forget: the removal of the pin. From then on `validateForUse` fails for every session of that peer; `abort(peer:)` (called from the Forget lifecycle) also closes them.
//    An operation that passed the gate before that point may finish; no operation starts after it.
//
// TRUST GENERATION (C2.2, M2): a registered session also captures MacTrustRegistry.trustGeneration(of:) (read BEFORE the pin, in the same turn) and the identity key it started
// with. The use gate requires both to be unchanged, besides the pin. So a pin that changes and comes back (A -> B -> A), a Forget followed by a new pairing with the same key
// and a Reset Identity can never make a stale session valid again, whether or not any `abort` hook ran.
//
// EVENTS (C2.2, M4): the sink hears about a session only through ONE ordered queue. An event is appended at the moment its state transition happens (registered at the
// commit, ended inside `finish`, a loser's ended before the winner's registered) and the queue is drained outside any state change, one event at a time, so for one session
// `sessionRegistered` always comes before `sessionEnded`. A session that ended before its registration was published is never presented as active: neither event reaches
// the sink. Callbacks may re-enter the registry; they run while no transition is in progress.
//
// CLOSE (C2.2, M3): `TlsAuthenticatedChannel.onClosed` replays a close that already happened (SecureChannel does since C2.2), so installing the handler after the commit
// cannot lose it; a replayed close ends the session, which then frees the per-peer slot.
//
// TOKENS: every attempt has a unique `TlsAttemptID`, never reused. Every asynchronous completion goes through this class and is applied only to a live attempt in a state
// that allows it; terminal states absorb everything. A late completion therefore closes the channel it carries and changes nothing else.

/// What the registry needs from an authenticated channel. `SecureChannel` (TelunTlsAuth) conforms; the registry never lets it out: users get a `TlsSession`.
protocol TlsAuthenticatedChannel: AnyObject {
    var peerDeviceID: String { get }
    var peerIdentityKey: Data { get }
    /// Names this connection (see `AuthenticatedPeer.connectionID`); two connections never share it, both ends of one do.
    var connectionID: Data { get }
    func send(_ payload: Data)
    func setReceiver(_ handler: @escaping (Data) -> Void)
    func onClosed(_ handler: @escaping () -> Void)
    func close()
}

/// The claimed use of an authenticated channel (`SecureChannel.claim()`): the registry is its owner. A channel that somebody else claimed first cannot be registered.
extension ClaimedChannel: TlsAuthenticatedChannel {}

/// The Forget lifecycle and Reset Identity talk to the registry through this, nothing else.
protocol TlsSessionTerminating: AnyObject {
    /// Ends every attempt and session of this device and tells running handshakes about the revocation. Idempotent.
    func abort(peer deviceID: String)
    /// Ends everything (Reset Identity). Idempotent.
    func abortAll()
}

/// UUID device ids are compared by VALUE (C2.7, K14): one canonical lowercase form, malformed ids are rejected. Pin and revocation stores keep their own exact/UUID-value rules.
enum DeviceIds {
    static func canonical(_ id: String) -> String? { UUID(uuidString: id)?.uuidString.lowercased() }
    static func same(_ a: String, _ b: String) -> Bool { guard let x = canonical(a), let y = canonical(b) else { return false }; return x == y }
}

struct TlsAttemptID: Hashable { fileprivate let value: UInt64 }

enum TlsEnd: Equatable {
    case transportFailed, authenticationFailed, noPin, pinChanged, trustChanged, transactionFailed, revoked, identityChanged
    case identityUnavailable, identityRotating, identityInvalid, duplicate, superseded, aborted, peerClosed, localClose
    /// The pin or revocation store could not answer (CR-2): fail closed, retry later.
    case storeUnavailable
}

/// What the retry owner may infer from an ended attempt. `neutral`: nothing (cancellation, local close, losing an arbitration).
enum TlsFailureClass: Equatable { case transient, permanent, neutral }

/// Why an attempt or session ended, in the terms of the retry owner. `planner` is the input of the EXISTING `ReconnectPlanner.next(after:attempt:)` where one exists (the core's
/// own classification for a failed authentication, a derived one for the registry's own refusals); it is nil when the planner has no input for this end.
struct TlsAttemptEnd: Equatable {
    let end: TlsEnd
    let failureClass: TlsFailureClass
    let planner: TlsAuthFailure?

    init(_ end: TlsEnd, _ failureClass: TlsFailureClass, _ planner: TlsAuthFailure? = nil) { self.end = end; self.failureClass = failureClass; self.planner = planner }

    static func of(_ end: TlsEnd) -> TlsAttemptEnd {
        switch end {
        case .transportFailed, .peerClosed: return .init(end, .transient, .transient(.network))
        case .transactionFailed: return .init(end, .transient)
        case .identityUnavailable, .identityRotating: return .init(end, .transient, .transient(.keyTemporarilyUnavailable))
        case .storeUnavailable: return .init(end, .transient, .transient(.storeUnavailable))
        case .noPin: return .init(end, .permanent, .permanent(.noPin))
        case .revoked: return .init(end, .permanent, .permanent(.revocationPending))
        case .trustChanged: return .init(end, .permanent, .permanent(.forgotten))
        case .identityInvalid: return .init(end, .permanent, .keyFailed(.keyInvalidated))
        case .pinChanged, .identityChanged, .authenticationFailed: return .init(end, .permanent)
        case .duplicate, .superseded, .aborted, .localClose: return .init(end, .neutral)
        }
    }

    /// The existing classification of a failed authentication, carried unchanged to the planner. A rejection (wrong signature, no pin match) is permanent for this attempt.
    static func of(_ failure: TlsAuthFailure) -> TlsAttemptEnd {
        switch failure {
        case .transient, .keyNeedsUserInteraction: return .init(.authenticationFailed, .transient, failure)
        case .endpointRefused, .keyFailed, .permanent: return .init(.authenticationFailed, .permanent, failure)
        }
    }

    /// The acceptor's silent refusal. A bare close or a timeout infers nothing (neutral: no retry from the closure alone); a reason that is a fact decides.
    static func of(_ reason: LocalReason) -> TlsAttemptEnd {
        switch reason {
        case .peerClosed, .timeout, .notReady: return .init(.authenticationFailed, .neutral)
        case .keyRefused: return .init(.authenticationFailed, .transient, .transient(.keyTemporarilyUnavailable))
        case .storeUnavailable: return .init(.storeUnavailable, .transient, .transient(.storeUnavailable))
        case .budgetExhausted: return .init(.authenticationFailed, .transient, .transient(.acceptorBudget))
        case .revoked: return .init(.revoked, .permanent, .permanent(.revocationPending))
        case .unpinnedDialer: return .init(.noPin, .permanent, .permanent(.noPin))
        default: return .init(.authenticationFailed, .permanent)
        }
    }
}

enum TlsAttemptState: Equatable {
    case connecting
    case authenticating
    /// Registered and usable (through its `TlsSession` and the gate only).
    case authenticated
    /// An authenticated session that ended.
    case closed(TlsEnd)
    /// An attempt that never became a session.
    case rejected(TlsEnd)

    var isTerminal: Bool {
        switch self {
        case .closed, .rejected: return true
        default: return false
        }
    }
}

protocol TlsSessionSink: AnyObject {
    func sessionRegistered(_ session: TlsSession)
    func sessionEnded(_ session: TlsSession, reason: TlsEnd)
    /// An attempt that never became a session ended: the retry owner's input. Delivered in order with the session events.
    func attemptEnded(_ id: TlsAttemptID, expectedPeer: String?, end: TlsAttemptEnd)
}

extension TlsSessionSink {
    func attemptEnded(_ id: TlsAttemptID, expectedPeer: String?, end: TlsAttemptEnd) {}
}

/// One application operation of an authenticated peer: the delivery of one received message to the application. It exists only if the session was valid when the
/// operation STARTED (`enterOperation`, one step with the check), and it can never become valid again once the trust behind it changed.
///
/// What it guarantees, exactly:
///  - a message is handed to the application only through an operation, so data that waited in a queue is authorized when it is dispatched, not when it arrived;
///  - `isAuthorized` re-checks the whole gate (pin, trust generation, identity) at the moment it is asked;
///  - `runGuarded` runs an action only if the operation is authorized, and the check and the action are ONE step relative to Forget (Android: both under the trust lock that
///    Forget holds; macOS: one main-thread turn, and Forget runs on main). After Forget returns no guarded action of that peer is running or will run;
///  - what it does NOT guarantee: code that runs outside `runGuarded` after the operation started may finish after Forget returned (an operation that started is not
///    cancelled; a Swift or Kotlin closure cannot be). Irreversible effects must be inside `runGuarded`.
final class TlsOperation {
    let peerDeviceID: String
    fileprivate let id: TlsAttemptID
    fileprivate weak var registry: TlsConnectionRegistry?

    fileprivate init(id: TlsAttemptID, peerDeviceID: String, registry: TlsConnectionRegistry) { self.id = id; self.peerDeviceID = peerDeviceID; self.registry = registry }

#if DEBUG
    /// TEST ONLY: an operation for a given session without going through a receiver. Not compiled into a release build.
    init(peerDeviceID: String, id: TlsAttemptID, registry: TlsConnectionRegistry) { self.id = id; self.peerDeviceID = peerDeviceID; self.registry = registry }
#endif

    var isAuthorized: Bool { registry?.validateForUse(id) ?? false }

    /// nil (the action did not run) when the operation is no longer authorized.
    @discardableResult
    func runGuarded<T>(_ action: @escaping () -> T) -> T? { registry?.runGuarded(id, action) }
}

/// The only handle to an authenticated channel. Every operation passes the gate of the registry first.
final class TlsSession {
    let id: TlsAttemptID
    let peerDeviceID: String
    fileprivate weak var registry: TlsConnectionRegistry?
    private let channel: TlsAuthenticatedChannel

    fileprivate init(id: TlsAttemptID, peerDeviceID: String, channel: TlsAuthenticatedChannel, registry: TlsConnectionRegistry) {
        self.id = id; self.peerDeviceID = peerDeviceID; self.channel = channel; self.registry = registry
    }

    var isUsable: Bool { registry?.validateForUse(id) ?? false }
    /// SHA-256 of this connection's TLS exporter: both ends compute the same value (the session id of the control connection).
    var connectionID: Data { channel.connectionID }

    /// False (nothing sent) when the session is no longer valid. A send that passed the gate completes even if a Forget starts right after.
    @discardableResult
    func send(_ payload: Data) -> Bool {
        guard registry?.validateForUse(id) == true else { return false }
        channel.send(payload)
        return true
    }

    /// Every received message becomes an application operation at the moment it is DISPATCHED (queued bytes included): the session is validated then, and the handler gets
    /// the operation. After the trust behind the session is gone, bytes are dropped and the handler is never called.
    func setReceiver(_ handler: @escaping (Data, TlsOperation) -> Void) {
        channel.setReceiver { [weak self] bytes in
            guard let self, let registry = self.registry else { return }
            switch registry.enter(self.id) {
            case .entered(let operation): handler(bytes, operation)
            case .refused: return                       // the gate ended the session (or it was already gone): dropping the block is the contract
            case .timedOut:                             // R2: the gate did not answer in time. The block cannot be delivered and must not vanish while the session looks usable:
                registry.close(self.id)                 // the stream is no longer intact, so end the session (fail closed); the owner redials
            }
        }
    }

    func close() { registry?.close(id) }

    fileprivate func closeChannel() { channel.close() }
}

final class TlsConnectionRegistry: TlsSessionTerminating {
    struct Environment {
        let localDeviceID: String
        let pins: PinDirectory
        let revocations: RevocationView
        /// This device's identity lifecycle: MANDATORY. The registry reads its cached key and its state; it never reads the Keychain or the Secure Enclave itself.
        let identity: TlsIdentityLifecycle
        /// MacTrustRegistry.trustGeneration(of:): moves on every change of what a device is trusted with.
        let trustGeneration: (String) -> UInt64
    }

    private struct Record {
        var state: TlsAttemptState
        let initiatedLocally: Bool
        let expectedPeer: String?
        let identityKey: Data
        var channel: TlsAuthenticatedChannel?
        var session: TlsSession?
        var peer: String?
        var pin: PinnedPeer?
        var generation: UInt64 = 0
        var connectionID = Data()
        /// nil argument: end the handshake (close its stream). A device id: that device was revoked (HandshakeHandle.revocationChanged).
        let cancel: (String?) -> Void
    }

    private enum Event {
        case registered(TlsSession)
        case ended(TlsSession, TlsEnd)
        case attemptEnded(TlsAttemptID, String?, TlsAttemptEnd)
    }

    /// The decision of the use gate, made without side effects.
    private enum Gate: Equatable { case valid, unknown, invalid(TlsEnd) }

    private let environment: Environment
    private let transaction: (() -> Void) -> Void
    private var records: [UInt64: Record] = [:]
    private var winners: [String: UInt64] = [:]
    private var nextToken: UInt64 = 0
    private var finished: [(UInt64, TlsAttemptState, TlsAttemptEnd)] = []
    private var events: [Event] = []
    private var draining = false
    /// Sessions whose registration was dropped because they had already ended: their `ended` event is dropped too.
    private var suppressed: Set<UInt64> = []
    weak var sink: TlsSessionSink?

    /// `transaction` wraps the validation-and-commit of a registration. On macOS the default (run it) is enough: every entry point already runs on the main thread (`onMain`),
    /// like Forget; Android runs it under TrustTransactions.underLock.
    init(environment: Environment, transaction: @escaping (() -> Void) -> Void = { $0() }) {
        self.environment = environment
        self.transaction = transaction
    }

    // MARK: attempts

    /// A new attempt for the authentication environment it will run with. nil (nothing is created) unless the environment is consistent with this registry (C2.7, K13):
    /// its own device id is this registry's, its identity key is the ACTIVE identity's, and the expected peer (if any) is a UUID. A caller that cannot get an attempt does not
    /// start a handshake.
    func beginAttempt(initiatedLocally: Bool, expectedPeer: String?, authEnvironment: TlsAuthEnvironment, cancel: @escaping (String?) -> Void) -> TlsAttemptID? {
        MainThreadConfinement.read(fallback: nil) { [self] in
            guard DeviceIds.same(authEnvironment.ownDeviceID, environment.localDeviceID),
                  case .active(let key, _) = environment.identity.authorization(), key == authEnvironment.ownIdentityKey else { return nil }
            return begin(initiatedLocally: initiatedLocally, expectedPeer: expectedPeer, identityKey: key, cancel: cancel)
        }
    }

#if DEBUG
    /// TEST ONLY (not compiled into a release build): an attempt without an authentication environment.
    func beginAttempt(initiatedLocally: Bool, expectedPeer: String?, identityKey: Data, cancel: @escaping (String?) -> Void) -> TlsAttemptID {
        MainThreadConfinement.read(fallback: TlsAttemptID(value: 0)) { [self] in begin(initiatedLocally: initiatedLocally, expectedPeer: expectedPeer, identityKey: identityKey, cancel: cancel) ?? TlsAttemptID(value: 0) }
    }
#endif

    private func begin(initiatedLocally: Bool, expectedPeer: String?, identityKey: Data, cancel: @escaping (String?) -> Void) -> TlsAttemptID? {
        var canonicalExpected: String?
        if let expectedPeer { guard let c = DeviceIds.canonical(expectedPeer) else { return nil }; canonicalExpected = c }
        nextToken += 1
        records[nextToken] = Record(state: .connecting, initiatedLocally: initiatedLocally, expectedPeer: canonicalExpected, identityKey: identityKey,
                                    channel: nil, session: nil, peer: nil, pin: nil, cancel: cancel)
        return TlsAttemptID(value: nextToken)
    }

    func state(of id: TlsAttemptID) -> TlsAttemptState? {
        MainThreadConfinement.read(fallback: nil) { [self] in
            if let record = records[id.value] { return record.state }
            return finished.first { $0.0 == id.value }?.1
        }
    }

    /// How an ended attempt or session ended, for the retry owner (nil while it is live or unknown).
    func attemptEnd(of id: TlsAttemptID) -> TlsAttemptEnd? { MainThreadConfinement.read(fallback: nil) { [self] in finished.first { $0.0 == id.value }?.2 } }

    @discardableResult
    func markAuthenticating(_ id: TlsAttemptID) -> Bool {
        MainThreadConfinement.read(fallback: false) { [self] in
            guard var record = records[id.value], record.state == .connecting else { return false }
            record.state = .authenticating
            records[id.value] = record
            return true
        }
    }

    /// The transport or the authentication failed. Ignored for a stale attempt, and NEVER ends a session that was already registered (only close, abort, the gate or the peer do).
    func attemptFailed(_ id: TlsAttemptID, _ reason: TlsEnd) { MainThreadConfinement.perform { self.finishWith(id.value, .of(reason), closing: nil, onlyUnregistered: true) } }

    /// The one entry for a finished `tls.auth`. A failure ends the attempt, classified for the retry owner (the core's own classification for a failed authentication); it never
    /// ends a registered session. A success is registered (or rejected) and the channel is never left open on rejection.
    @discardableResult
    func complete(_ id: TlsAttemptID, outcome: AuthOutcome) -> TlsSession? {
        MainThreadConfinement.read(fallback: nil) { [self] in
            switch outcome {
            case .authenticated(let channel):
                // Claiming makes the registry the channel's owner: a consumer that took the raw outcome and drove the channel first makes the claim fail, and nothing is registered.
                guard let claimed = channel.claim() else { finishWith(id.value, .of(.authenticationFailed), closing: nil, onlyUnregistered: true); return nil }
                return register(id, channel: claimed)
            case .failed(let failure): finishWith(id.value, .of(failure), closing: nil, onlyUnregistered: true); return nil
            case .closedSilently(let reason): finishWith(id.value, .of(reason), closing: nil, onlyUnregistered: true); return nil
            }
        }
    }

    /// The completion callback to hand to `TlsAuthenticator.authenticateAs…`: the raw `AuthOutcome` (and the `SecureChannel` in it) never passes through the caller's code,
    /// so no application layer holds a channel that bypasses the gate. It may be called from any thread: the registry hops to the main thread.
    func completion(for id: TlsAttemptID) -> (AuthOutcome) -> Void {
        { [weak self] outcome in MainThreadConfinement.perform { _ = self?.complete(id, outcome: outcome) } }
    }

#if DEBUG
    /// TEST ONLY. Production code can register a channel only through `complete(_:outcome:)` / `completion(for:)`, whose input is an `AuthOutcome` that only a successful
    /// `tls.auth` produces (`SecureChannel` has a fileprivate initializer). This entry takes any `TlsAuthenticatedChannel`, so it does not exist in a release build, and a
    /// test fails if any production source mentions it.
    @discardableResult
    func registerForTesting(_ id: TlsAttemptID, channel: TlsAuthenticatedChannel) -> TlsSession? { MainThreadConfinement.read(fallback: nil) { [self] in register(id, channel: channel) } }
#endif

    func close(_ id: TlsAttemptID) { MainThreadConfinement.perform { self.finish(id.value, .localClose) } }

    // MARK: registration (S1, S3, S4, S5)

    @discardableResult
    private func register(_ id: TlsAttemptID, channel: TlsAuthenticatedChannel) -> TlsSession? {
        var registered: TlsSession?
        var effects: [() -> Void] = []
        var rejection: TlsEnd?
        var rejectedStale = false
        transaction {
            guard var record = records[id.value], record.state == .connecting || record.state == .authenticating else { rejectedStale = true; return }
            let peer = channel.peerDeviceID
            guard let canonicalPeer = DeviceIds.canonical(peer) else { rejection = .authenticationFailed; return }     // malformed ids are rejected, never normalized
            // The checks run in this order and the pin is read LAST, so that the commit follows the last read in the same turn.
            if let expected = record.expectedPeer, expected != canonicalPeer { rejection = .authenticationFailed; return }
            switch environment.revocations.status(peer) {
            case .clear: break
            case .pending: rejection = .revoked; return
            case .unavailable: rejection = .storeUnavailable; return
            }
            switch environment.identity.authorization() {
            case .active(let key, _): if key != record.identityKey { rejection = .identityChanged; return }
            case .rotating: rejection = .identityRotating; return
            case .unavailable: rejection = .identityUnavailable; return
            case .recoveryRequired: rejection = .identityInvalid; return
            }
            let generation = environment.trustGeneration(peer)               // before the pin: a change in between invalidates the session at its first use
            let pin: PinnedPeer
            switch environment.pins.lookup(deviceID: peer) {
            case .pinned(let found): pin = found
            case .absent: rejection = .noPin; return
            case .unavailable: rejection = .storeUnavailable; return
            }
            guard pin.identityKey == channel.peerIdentityKey else { rejection = .pinChanged; return }
            // One connection per peer; the same rule as PeerSessionManager decides which one stays.
            if let winnerToken = winners[canonicalPeer], let winner = records[winnerToken] {
                let replaces = ConnectionArbitration.candidateReplaces(
                    localDeviceID: environment.localDeviceID, remoteDeviceID: peer,
                    existing: .init(initiatedLocally: winner.initiatedLocally, established: true, connectionID: winner.connectionID),
                    candidate: .init(initiatedLocally: record.initiatedLocally, established: true, connectionID: channel.connectionID))
                // The decision is a PURE function of (canonical ids, initiators, connection ids): the peer evaluates the same inputs and reaches the same winner. A decision from local
                // timing (a "silent winner is suspect" rule) is NOT allowed here: the two ends would not agree (C2.8, F4). A dead winner is freed by its own close.
                guard replaces else { rejection = .duplicate; return }
                effects += finishCore(winnerToken, .of(.superseded))           // the loser ends in the SAME step the winner commits
            }
            // Commit.
            let session = TlsSession(id: id, peerDeviceID: peer, channel: channel, registry: self)
            record.state = .authenticated
            record.channel = channel
            record.session = session
            record.peer = peer
            record.pin = pin
            record.generation = generation
            record.connectionID = channel.connectionID
            records[id.value] = record
            winners[canonicalPeer] = id.value
            events.append(.registered(session))
            registered = session
        }
        if rejectedStale { channel.close(); return nil }                      // a late completion: the attempt is over, publish nothing
        if let rejection { finishWith(id.value, .of(rejection), closing: channel, onlyUnregistered: true); return nil }
        runEffects(effects)                                                   // closes the loser's channel; its `ended` event is already queued before our `registered`
        guard let session = registered else { return nil }
        channel.onClosed { [weak self] in MainThreadConfinement.perform { self?.finish(id.value, .peerClosed) } }   // a close that already happened is replayed here; any queue may deliver it
        drainEvents()
        return session
    }

    // MARK: use gate (S2)

    /// The gate's DECISION, without side effects: valid only for a registered session whose peer is still pinned with the key it was registered with, whose trust generation is
    /// unchanged and whose identity is still the ACTIVE one it started with.
    private func evaluate(_ id: TlsAttemptID) -> Gate {
        guard let record = records[id.value], record.state == .authenticated, let peer = record.peer, let pin = record.pin else { return .unknown }
        switch environment.identity.authorization() {
        case .active(let key, _): if key != record.identityKey { return .invalid(.identityChanged) }
        case .rotating: return .invalid(.identityRotating)
        case .unavailable: return .invalid(.identityUnavailable)
        case .recoveryRequired: return .invalid(.identityInvalid)
        }
        // The pin first, then the generation: a pin that changed and came back (A -> B -> A) between the two reads is caught by the generation read AFTER it.
        let current: PinnedPeer
        switch environment.pins.lookup(deviceID: peer) {
        case .pinned(let found): current = found
        case .absent: return .invalid(.noPin)
        case .unavailable: return .invalid(.storeUnavailable)        // fail closed: the session ends, as a TRANSIENT end (the owner redials)
        }
        if environment.trustGeneration(peer) != record.generation { return .invalid(.trustChanged) }
        if current != pin { return .invalid(.pinChanged) }
        return .valid
    }

    /// True only for a valid session. An invalid one is ended (and closed) HERE, after the decision.
    func validateForUse(_ id: TlsAttemptID) -> Bool {
        MainThreadConfinement.read(fallback: false) { [self] in
            switch evaluate(id) {
            case .valid: return true
            case .unknown: return false
            case .invalid(let reason): finish(id.value, reason); return false
            }
        }
    }

    enum OperationEntry {
        case entered(TlsOperation)
        /// The session is not (or no longer) valid; it has been ended by the gate or was already gone.
        case refused
        /// The main thread did not answer within `MainThreadConfinement.readTimeout`: NOTHING was decided and nothing ran.
        case timedOut
    }

    /// The start of an application operation: the check and the creation of the operation are one step. A timeout is reported as such (R2), never as a refusal.
    func enter(_ id: TlsAttemptID) -> OperationEntry {
        MainThreadConfinement.read(fallback: .timedOut) { [self] in
            guard validateForUse(id), let record = records[id.value], let peer = record.peer else { return .refused }
            return .entered(TlsOperation(id: id, peerDeviceID: peer, registry: self))
        }
    }

    /// nil when the session is not (or no longer) valid, or when the gate did not answer in time (use `enter` to tell them apart).
    func enterOperation(_ id: TlsAttemptID) -> TlsOperation? {
        if case .entered(let operation) = enter(id) { return operation }
        return nil
    }

    /// The check and the action are one step relative to Forget: inside `transaction` (Android: the trust lock; macOS: the main-thread turn). Only the DECISION is made inside:
    /// when it fails, the session is ended AFTER the transaction returned, so no channel close, cancel or sink callback runs inside the guarded step.
    func runGuarded<T>(_ id: TlsAttemptID, _ action: @escaping () -> T) -> T? {
        MainThreadConfinement.read(fallback: nil) { [self] in
            var result: T?
            var failed: TlsEnd?
            transaction {
                switch evaluate(id) {
                case .valid: result = action()
                case .unknown: break
                case .invalid(let reason): failed = reason
                }
            }
            if let failed { finish(id.value, failed) }
            return result
        }
    }

    // MARK: Forget and Reset Identity

    func abort(peer deviceID: String) {
        MainThreadConfinement.perform { [self] in
            for (token, record) in records {
                if DeviceIds.same(record.peer ?? "", deviceID) || DeviceIds.same(record.expectedPeer ?? "", deviceID) {
                    finish(token, .aborted)
                } else if record.state == .connecting || record.state == .authenticating {
                    record.cancel(deviceID)           // a handshake whose peer is not known yet reads the revocation itself, and is told
                }
            }
        }
    }

    func abortAll() {
        MainThreadConfinement.perform { [self] in for token in Array(records.keys) { finish(token, .aborted) } }
    }

    // MARK: the single place an attempt ends

    /// Ends an attempt or session for any reason (close, abort, the gate, the peer).
    private func finish(_ token: UInt64, _ reason: TlsEnd) { finishWith(token, .of(reason), closing: nil, onlyUnregistered: false) }

    /// Idempotent: the first call moves the attempt to a terminal state and closes what it holds; later calls find nothing. The `ended` event is queued in the same step as the
    /// state change and delivered by `drainEvents` afterwards. `onlyUnregistered`: a failure callback never ends a registered session.
    private func finishWith(_ token: UInt64, _ end: TlsAttemptEnd, closing extra: TlsAuthenticatedChannel?, onlyUnregistered: Bool) {
        if onlyUnregistered, records[token]?.state == .authenticated { extra?.close(); return }
        runEffects(finishCore(token, end))
        extra?.close()
        drainEvents()
    }

    /// The state change of `finishWith`, without side effects: they are returned and run by the caller after the transition is complete.
    private func finishCore(_ token: UInt64, _ end: TlsAttemptEnd) -> [() -> Void] {
        guard let record = records.removeValue(forKey: token) else { return [] }
        let wasRegistered = record.state == .authenticated
        finished.append((token, wasRegistered ? .closed(end.end) : .rejected(end.end), end))
        if finished.count > 64 { finished.removeFirst() }
        if let peer = record.peer.flatMap(DeviceIds.canonical), winners[peer] == token { winners[peer] = nil }
        var effects: [() -> Void] = [{ record.cancel(nil) }]
        if let session = record.session {
            effects.append { session.closeChannel() }
            events.append(.ended(session, end.end))
        } else {
            if let channel = record.channel { effects.append { channel.close() } }
            events.append(.attemptEnded(TlsAttemptID(value: token), record.expectedPeer, end))
        }
        return effects
    }

    /// Runs every effect, in order. (Swift closures cannot throw, so one effect cannot skip the others; the Kotlin twin wraps each one.)
    private func runEffects(_ effects: [() -> Void]) { effects.forEach { $0() } }

    /// Delivers queued events in order, one at a time, never inside a state change. A re-entrant call (a sink calling the registry) returns at once: the running loop
    /// delivers what it queued.
    private func drainEvents() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while !events.isEmpty {
            switch events.removeFirst() {
            case .registered(let session):
                guard let record = records[session.id.value], record.state == .authenticated else { suppressed.insert(session.id.value); continue }
                sink?.sessionRegistered(session)
            case .ended(let session, let reason):
                if suppressed.remove(session.id.value) != nil { continue }
                sink?.sessionEnded(session, reason: reason)
            case .attemptEnded(let id, let peer, let end):
                sink?.attemptEnded(id, expectedPeer: peer, end: end)
            }
        }
    }
}
