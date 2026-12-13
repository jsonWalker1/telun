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

/// An authenticated channel. Its I/O is not usable directly by the application: it must be CLAIMED once (`claim()`), and only the claimant gets `ClaimedChannel`'s operations.
/// So a consumer that obtained the raw `AuthOutcome` and the registry cannot both drive the channel: whoever claims first owns it, and a second claim returns nil
/// (the registry then refuses to register: fail closed).
///
/// DELIVERY GUARANTEES (one lock, no callback under it): every accepted chunk is delivered to the receiver EXACTLY ONCE and IN ORDER; chunks that arrive before a receiver is
/// installed are queued (bound: `pendingChunkLimit` chunks and `pendingByteLimit` bytes) and delivered when it is; installing a receiver, an incoming chunk and a re-entrant
/// callback can race freely, because delivery is a pump that one thread runs at a time and that re-checks the queue before it stops. Installing another receiver replaces the
/// first for every chunk not yet popped. When the bound is exceeded the channel is CLOSED (never silently dropped), the queue is discarded and the close handler fires. After the stream
/// closed no new chunk is accepted; chunks accepted before stay deliverable to a receiver installed later. The close handler fires exactly once, independent of the receiver.
public final class SecureChannel {
    public let peerDeviceID: String
    public let peerIdentityKey: Data
    /// See `AuthenticatedPeer.connectionID`.
    public let connectionID: Data
    public static let pendingChunkLimit = 256
    public static let pendingByteLimit = 4 * 1024 * 1024
    private let stream: ByteStream
    private let lock = NSLock()
    private var claimed = false
    private var receiver: ((Data) -> Void)?
    private var queue: [Data]
    private var queuedBytes: Int
    private var pumping = false
    private var inputClosed = false
    private var closedHandler: (() -> Void)?
    private var streamClosed = false
    private var closeDelivered = false

    fileprivate init(stream: ByteStream, peer: AuthenticatedPeer, leftover: Data) {
        self.stream = stream
        peerDeviceID = peer.deviceID
        peerIdentityKey = peer.identityKey
        connectionID = peer.connectionID
        queue = leftover.isEmpty ? [] : [leftover]
        queuedBytes = leftover.count
        // No stream callbacks are installed here: the HandshakeSession keeps them and hands every later chunk and the close over IN ORDER (R1: a chunk that raced the
        // authentication is in its mailbox, and swapping callbacks here would strand it).
    }

    /// The one-shot capability to use this channel. nil when it was already claimed.
    public func claim() -> ClaimedChannel? {
        lock.lock(); defer { lock.unlock() }
        if claimed { return nil }
        claimed = true
        return ClaimedChannel(self)
    }

    /// Queues a chunk (bounded) without delivering it; false when the channel was closed because the bound was exceeded. The caller pumps afterwards.
    @discardableResult
    fileprivate func enqueue(_ bytes: Data) -> Bool {
        lock.lock()
        if inputClosed { lock.unlock(); return true }
        if queue.count >= Self.pendingChunkLimit || queuedBytes + bytes.count > Self.pendingByteLimit {
            inputClosed = true; queue.removeAll(); queuedBytes = 0                    // overflow: fail closed, never drop silently
            lock.unlock()
            stream.close()
            noteStreamClosed()                                                     // a local close is not reported by the stream: the handler hears about the overflow here
            return false
        }
        queue.append(bytes); queuedBytes += bytes.count
        lock.unlock()
        return true
    }

    /// Delivers queued chunks in order, one thread at a time. A thread that finds a pump running returns: the running one re-checks the queue under the lock before it stops.
    fileprivate func pump() {
        lock.lock()
        if pumping { lock.unlock(); return }
        pumping = true
        lock.unlock()
        while true {
            lock.lock()
            guard let handler = receiver, !queue.isEmpty else { pumping = false; lock.unlock(); return }
            let next = queue.removeFirst(); queuedBytes -= next.count
            lock.unlock()
            handler(next)
        }
    }

    /// The first call receives the bytes that followed `ok` in the same read, then every later chunk.
    func setReceiver(_ handler: @escaping (Data) -> Void) {
        lock.lock(); receiver = handler; lock.unlock()
        pump()
    }

    /// The handler is called exactly once: when the stream closes, or at once if it already has. It is never called under this channel's lock.
    func onClosed(_ handler: @escaping () -> Void) {
        lock.lock(); closedHandler = handler; lock.unlock()
        deliverClose()
    }

    fileprivate func noteStreamClosed() {
        lock.lock(); streamClosed = true; inputClosed = true; lock.unlock()
        deliverClose()
    }

    private func deliverClose() {
        lock.lock()
        guard streamClosed, !closeDelivered, let handler = closedHandler else { lock.unlock(); return }
        closeDelivered = true
        lock.unlock()
        handler()
    }

    func send(_ payload: Data) { stream.write(payload) }
    func close() { stream.close() }
}

/// The claimed use of an authenticated channel (see `SecureChannel`). Its initializer is internal: only `SecureChannel.claim()` creates one.
public final class ClaimedChannel {
    private let channel: SecureChannel
    public var peerDeviceID: String { channel.peerDeviceID }
    public var peerIdentityKey: Data { channel.peerIdentityKey }
    public var connectionID: Data { channel.connectionID }
    fileprivate init(_ channel: SecureChannel) { self.channel = channel }
    public func setReceiver(_ handler: @escaping (Data) -> Void) { channel.setReceiver(handler) }
    public func onClosed(_ handler: @escaping () -> Void) { channel.onClosed(handler) }
    public func send(_ payload: Data) { channel.send(payload) }
    public func close() { channel.close() }
}

/// The only way to obtain a handler-facing object: an application router exists only for an authenticated channel.
public final class ApplicationRouter {
    private var handlers: [(Data) -> Void] = []
    /// Inert (it never receives anything) if the channel was already claimed by another consumer.
    public init(channel: SecureChannel) {
        channel.claim()?.setReceiver { [weak self] bytes in self?.handlers.forEach { $0(bytes) } }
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
    // C2.6 (K1): events arrive from the stream queue, the timers and, for a revocation, from whoever runs Forget. They are put in a MAILBOX under `mailbox` and drained by ONE
    // thread at a time (the one that found it idle), so the machine, the timer handles and `finish` are only ever touched by the draining thread, and no callback runs under
    // the mailbox lock.
    private let mailbox = NSLock()
    private var queue: [MachineEvent] = []
    private var draining = false
    private var doneFlag = false
    // R1: set by `finish` (on the draining thread) when the outcome is authenticated. From then on the mailbox hands every bytes event and peerClosed to the channel, in order.
    private var channel: SecureChannel?
    private var done: Bool { get { mailbox.lock(); defer { mailbox.unlock() }; return doneFlag } set { mailbox.lock(); doneFlag = newValue; mailbox.unlock() } }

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
        mailbox.lock()
        // Bound the mailbox: a chunk that finds it full closes the stream instead of growing it (the close reaches the machine, or the channel, as peerClosed: never a silent drop).
        if case .bytes = event, queue.count >= SecureChannel.pendingChunkLimit { mailbox.unlock(); stream.close(); return }
        queue.append(event)
        if draining { mailbox.unlock(); return }
        draining = true; mailbox.unlock()
        var forwarded = false
        while true {
            mailbox.lock()
            if queue.isEmpty { draining = false; mailbox.unlock(); break }
            let next = queue.removeFirst()
            let finished = doneFlag
            mailbox.unlock()
            if finished { if forward(next) { forwarded = true } } else { apply(machine.handle(next)) }
        }
        if forwarded { channel?.pump() }
    }

    /// After `done`: hands a late event to the authenticated channel, in mailbox order (queue only; the receiver runs outside the drain). True when it queued bytes.
    private func forward(_ event: MachineEvent) -> Bool {
        guard let channel else { return false }
        switch event {
        case .bytes(let data): channel.enqueue(data); return true
        case .peerClosed: channel.noteStreamClosed(); return false
        default: return false
        }
    }

    private func apply(_ actions: [MachineAction]) {
        for action in actions {
            if done { return }
            switch action {
            case .send(let bytes): stream.write(bytes)
            case .startTimer(let kind, let after): handles.append(timers.schedule(after: after) { self.feed(.timer(kind)) })
            case .requestSignature(let context, let interaction): let signature = MachineEvent.signature(signer.sign(context, interaction: interaction)); mailbox.lock(); queue.append(signature); mailbox.unlock()
            case .closeSilently(let reason, let deadline):
                finish(.closedSilently(reason))
                let delay = max(0, deadline - (clock.now() - acceptedAt))
                _ = timers.schedule(after: delay) { [stream] in stream.close() }
            case .close(let failure):
                stream.close()
                finish(.failed(failure))
            case .authenticated(let peer, let leftover):
                let authenticated = SecureChannel(stream: stream, peer: peer, leftover: leftover)
                channel = authenticated
                finish(.authenticated(authenticated))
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
