import Foundation

// interfaces.md sections 2.1 and 4.5. The driver connects a pure machine to a byte stream, a signer and timers, and is the ONLY place
// that can produce a SecureChannel. SecureChannel's initializer is fileprivate and the class is final: another file of this module
// cannot construct it, and another module cannot construct or subclass it.

public enum AuthOutcome {
    case authenticated(SecureChannel)
    case failed(TlsAuthFailure)
    /// The acceptor refused without a reply (the stream is closed at the deadline from accept, so refusals look alike).
    case closedSilently(LocalReason)
}

/// Lets the owner of a handshake abort it, e.g. when a Forget completes while it is in progress.
public final class HandshakeHandle {
    fileprivate var feed: ((MachineEvent) -> Void)?
    public func revocationChanged(deviceID: String) { feed?(.revocationChanged(deviceID: deviceID)) }
}

public final class SecureChannel {
    public let peerDeviceID: String
    public let peerIdentityKey: Data
    private let stream: ByteStream
    private var receiver: ((Data) -> Void)?
    private var pending: [Data]
    private var closedHandler: (() -> Void)?

    fileprivate init(stream: ByteStream, peer: AuthenticatedPeer, leftover: Data) {
        self.stream = stream
        peerDeviceID = peer.deviceID
        peerIdentityKey = peer.identityKey
        pending = leftover.isEmpty ? [] : [leftover]
        stream.onBytes = { [weak self] bytes in self?.deliver(bytes) }
        stream.onClosed = { [weak self] in self?.closedHandler?() }
    }

    private func deliver(_ bytes: Data) {
        if let receiver { receiver(bytes) } else { pending.append(bytes) }
    }

    /// The first call receives the bytes that followed `ok` in the same read, then every later chunk.
    public func setReceiver(_ handler: @escaping (Data) -> Void) {
        receiver = handler
        let queued = pending; pending = []
        for bytes in queued { handler(bytes) }
    }
    public func onClosed(_ handler: @escaping () -> Void) { closedHandler = handler }
    public func send(_ payload: Data) { stream.write(payload) }
    public func close() { stream.close() }
}

/// The only way to obtain a handler-facing object: an application router exists only for an authenticated channel.
public final class ApplicationRouter {
    private var handlers: [(Data) -> Void] = []
    public init(channel: SecureChannel) {
        channel.setReceiver { [weak self] bytes in self?.handlers.forEach { $0(bytes) } }
    }
    public func register(_ handler: @escaping (Data) -> Void) { handlers.append(handler) }
}

private final class HandshakeSession<Machine: TlsAuthMachine> {
    private var machine: Machine
    private let stream: ByteStream
    private let signer: IdentitySigner
    private let timers: TimerPort
    private let clock: MonotonicClock
    private let acceptedAt: TimeInterval
    private var completion: ((AuthOutcome) -> Void)?
    private var handles: [TimerHandle] = []
    private var queue: [MachineEvent] = []
    private var draining = false
    private var done = false

    init(machine: Machine, stream: ByteStream, signer: IdentitySigner, timers: TimerPort, clock: MonotonicClock, completion: @escaping (AuthOutcome) -> Void) {
        self.machine = machine; self.stream = stream; self.signer = signer; self.timers = timers; self.clock = clock
        self.completion = completion; acceptedAt = clock.now()
    }

    func start(facts: TlsFacts) {
        // Strong captures on purpose: the session must live until it finishes even if the caller drops the handle.
        // finish() breaks the cycle (it clears these callbacks unless a SecureChannel took the stream over).
        stream.onBytes = { self.feed(.bytes($0)) }
        stream.onClosed = { self.feed(.peerClosed) }
        feed(.tlsReady(facts))
    }

    /// Events are processed one at a time even if an action produces another event (the signer answers synchronously).
    func feed(_ event: MachineEvent) {
        queue.append(event)
        if draining { return }
        draining = true; defer { draining = false }
        while !queue.isEmpty && !done {
            let next = queue.removeFirst()
            apply(machine.handle(next))
        }
    }

    private func apply(_ actions: [MachineAction]) {
        for action in actions {
            if done { return }
            switch action {
            case .send(let bytes): stream.write(bytes)
            case .startTimer(let kind, let after): handles.append(timers.schedule(after: after) { self.feed(.timer(kind)) })
            case .requestSignature(let context, let interaction): queue.append(.signature(signer.sign(context, interaction: interaction)))
            case .closeSilently(let reason, let deadline):
                finish(.closedSilently(reason))
                let delay = max(0, deadline - (clock.now() - acceptedAt))
                _ = timers.schedule(after: delay) { [stream] in stream.close() }
            case .close(let failure):
                stream.close()
                finish(.failed(failure))
            case .authenticated(let peer, let leftover):
                let channel = SecureChannel(stream: stream, peer: peer, leftover: leftover)
                finish(.authenticated(channel))
            }
        }
    }

    private func finish(_ outcome: AuthOutcome) {
        guard !done else { return }
        done = true
        handles.forEach { $0.cancel() }; handles = []
        if case .authenticated = outcome {} else { stream.onBytes = nil; stream.onClosed = nil }
        let callback = completion; completion = nil
        callback?(outcome)
    }
}

public final class TlsAuthenticator {
    private let environment: TlsAuthEnvironment
    private let signer: IdentitySigner
    private let timers: TimerPort

    public init(environment: TlsAuthEnvironment, signer: IdentitySigner, timers: TimerPort) {
        self.environment = environment; self.signer = signer; self.timers = timers
    }

    @discardableResult
    public func authenticateAsAcceptor(stream: ByteStream, facts: TlsFacts, completion: @escaping (AuthOutcome) -> Void) -> HandshakeHandle {
        run(AcceptorMachine(environment: environment), stream: stream, facts: facts, completion: completion)
    }

    @discardableResult
    public func authenticateAsDialer(stream: ByteStream, facts: TlsFacts, intendedAcceptorID: String, completion: @escaping (AuthOutcome) -> Void) -> HandshakeHandle {
        run(DialerMachine(environment: environment, intendedAcceptorID: intendedAcceptorID), stream: stream, facts: facts, completion: completion)
    }

    private func run<M: TlsAuthMachine>(_ machine: M, stream: ByteStream, facts: TlsFacts, completion: @escaping (AuthOutcome) -> Void) -> HandshakeHandle {
        let session = HandshakeSession(machine: machine, stream: stream, signer: signer, timers: timers, clock: environment.clock, completion: completion)
        let handle = HandshakeHandle()
        handle.feed = { event in session.feed(event) }
        session.start(facts: facts)
        return handle
    }
}
