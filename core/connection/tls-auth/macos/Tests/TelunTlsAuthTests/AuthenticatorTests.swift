import XCTest
@testable import TelunTlsAuth

/// The driver connects the pure machines to byte streams, a signer and timers. Everything here is deterministic: fake streams, fake timers.
final class AuthenticatorTests: XCTestCase {
    private final class Result { var acceptor: AuthOutcome?; var dialer: AuthOutcome? }

    private func run(_ p: Pair, timers: FakeTimers? = nil, acceptorSigner: IdentitySigner? = nil, dialerSigner: IdentitySigner? = nil) -> (Result, FakeStream, FakeStream, FakeTimers) {
        let timers = timers ?? FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        let result = Result()
        let acceptor = TlsAuthenticator(environment: p.acceptorEnvironment, signer: acceptorSigner ?? p.acceptorSigner, timers: timers)
        let dialer = TlsAuthenticator(environment: p.dialerEnvironment, signer: dialerSigner ?? p.dialerSigner, timers: timers)
        acceptor.authenticateAsAcceptor(stream: aStream, facts: p.acceptorFacts()) { result.acceptor = $0 }
        dialer.authenticateAsDialer(stream: dStream, facts: p.dialerFacts(), intendedAcceptorID: p.acceptorID) { result.dialer = $0 }
        return (result, aStream, dStream, timers)
    }

    func testBothSidesAuthenticateAndExchangeApplicationBytesOnlyAfterwards() throws {
        let p = Pair()
        let (r, _, _, _) = run(p)
        guard case .authenticated(let acceptorChannel)? = r.acceptor, case .authenticated(let dialerChannel)? = r.dialer else { return XCTFail("\(String(describing: r.acceptor)) \(String(describing: r.dialer))") }
        XCTAssertEqual(acceptorChannel.peerDeviceID, p.dialerID)
        XCTAssertEqual(acceptorChannel.peerIdentityKey, p.dialerSigner.publicKey)
        XCTAssertEqual(dialerChannel.peerDeviceID, p.acceptorID)
        var received: [Data] = []
        acceptorChannel.setReceiver { received.append($0) }
        dialerChannel.send(Data("hello application".utf8))
        XCTAssertEqual(received, [Data("hello application".utf8)])
        XCTAssertEqual(p.acceptorSigner.calls, 1); XCTAssertEqual(p.dialerSigner.calls, 1)
        XCTAssertEqual(p.acceptorSigner.interactions, [.forbidden]); XCTAssertEqual(p.dialerSigner.interactions, [.forbidden])
    }

    // C2.2 (M3): a close that happens before the handler is installed is replayed exactly once; the real channel, over fake streams.
    private func acceptorChannelAndPeerStream() throws -> (SecureChannel, FakeStream) {
        let p = Pair()
        let (r, _, dStream, _) = run(p)
        guard case .authenticated(let channel)? = r.acceptor else { throw NSError(domain: "test", code: 1) }
        return (channel, dStream)
    }

    func testACloseBeforeTheHandlerIsInstalledIsReplayedExactlyOnce() throws {
        let (channel, peer) = try acceptorChannelAndPeerStream()
        peer.close()                                              // the peer closes after authentication, before anyone listens
        var closes = 0
        channel.onClosed { closes += 1 }
        XCTAssertEqual(closes, 1, "replayed at installation")
        channel.onClosed { closes += 10 }
        peer.close()
        XCTAssertEqual(closes, 1, "never twice")
    }

    func testACloseAfterTheHandlerIsInstalledIsDeliveredOnceAndNothingIsCalledWithoutAClose() throws {
        let (channel, peer) = try acceptorChannelAndPeerStream()
        var closes = 0
        channel.onClosed { closes += 1 }
        XCTAssertEqual(closes, 0)
        peer.close(); peer.close()
        XCTAssertEqual(closes, 1)
    }

    // C2.6 (K1): a revocation fed from another thread (Forget) while the stream thread drives the handshake: the events are serialized by the mailbox, the handshake completes
    // exactly once, and nothing crashes.
    func testARevocationFedFromAnotherThreadWhileTheStreamRunsCompletesExactlyOnce() {
        for iteration in 0..<300 {
            let p = Pair()
            let (aStream, dStream) = FakeStream.pair()
            let lock = NSLock(); var completions = 0
            let handle = TlsAuthenticator(environment: p.acceptorEnvironment, signer: p.acceptorSigner, timers: FakeTimers(clock: p.clock))
                .authenticateAsAcceptor(stream: aStream, facts: p.acceptorFacts()) { _ in lock.lock(); completions += 1; lock.unlock() }
            let group = DispatchGroup(); let start = DispatchSemaphore(value: 0)
            DispatchQueue.global().async(group: group) { start.wait(); for _ in 0..<20 { handle.revocationChanged(deviceID: p.dialerID) } }
            DispatchQueue.global().async(group: group) {
                start.wait()
                TlsAuthenticator(environment: p.dialerEnvironment, signer: p.dialerSigner, timers: FakeTimers(clock: p.clock))
                    .authenticateAsDialer(stream: dStream, facts: p.dialerFacts(), intendedAcceptorID: p.acceptorID) { _ in }
            }
            start.signal(); start.signal()
            XCTAssertEqual(group.wait(timeout: .now() + 10), .success, "iteration \(iteration): deadlock?")
            lock.lock(); let count = completions; lock.unlock()
            XCTAssertEqual(count, 1, "iteration \(iteration): the acceptor completes exactly once")
        }
    }

    // C2.7 (K11, K12): the delivery pump and the claim, on the REAL channel over fake streams.
    private func chunk(_ n: Int) -> Data { Data([UInt8(n >> 8), UInt8(n & 0xff)]) }
    private func seq(_ d: Data) -> Int { Int(d[d.startIndex]) << 8 | Int(d[d.startIndex + 1]) }

    func testAChunkBeforeTheReceiverIsDeliveredOnceAndInOrderWhenItIsInstalled() throws {
        let (channel, peer) = try acceptorChannelAndPeerStream()
        for n in 0..<5 { peer.write(chunk(n)) }
        var got: [Int] = []; channel.setReceiver { got.append(self.seq($0)) }
        peer.write(chunk(5))
        XCTAssertEqual(got, [0, 1, 2, 3, 4, 5])
    }

    func testAReceiverInstalledWhileChunksArriveSeesEveryChunkExactlyOnceInOrder() throws {
        for iteration in 0..<100 {
            let (channel, peer) = try acceptorChannelAndPeerStream()
            let lock = NSLock(); var got: [Int] = []
            let group = DispatchGroup(); let start = DispatchSemaphore(value: 0)
            DispatchQueue.global().async(group: group) { start.wait(); for n in 0..<200 { peer.write(self.chunk(n)) } }
            DispatchQueue.global().async(group: group) { start.wait(); channel.setReceiver { lock.lock(); got.append(self.seq($0)); lock.unlock() } }
            start.signal(); start.signal()
            XCTAssertEqual(group.wait(timeout: .now() + 10), .success, "iteration \(iteration): deadlock?")
            lock.lock(); let result = got; lock.unlock()
            XCTAssertEqual(result, Array(0..<200), "iteration \(iteration): exactly once and in order")
        }
    }

    func testTwoConcurrentReceiverInstallationsLoseAndDuplicateNothing() throws {
        for iteration in 0..<100 {
            let (channel, peer) = try acceptorChannelAndPeerStream()
            let lock = NSLock(); var a: [Int] = [], b: [Int] = []
            let group = DispatchGroup(); let start = DispatchSemaphore(value: 0)
            DispatchQueue.global().async(group: group) { start.wait(); for n in 0..<200 { peer.write(self.chunk(n)) } }
            DispatchQueue.global().async(group: group) { start.wait(); channel.setReceiver { lock.lock(); a.append(self.seq($0)); lock.unlock() } }
            DispatchQueue.global().async(group: group) { start.wait(); channel.setReceiver { lock.lock(); b.append(self.seq($0)); lock.unlock() } }
            start.signal(); start.signal(); start.signal()
            XCTAssertEqual(group.wait(timeout: .now() + 10), .success, "iteration \(iteration): deadlock?")
            lock.lock(); let (ra, rb) = (a, b); lock.unlock()
            XCTAssertEqual((ra + rb).sorted(), Array(0..<200), "iteration \(iteration): every chunk once")
            XCTAssertEqual(ra, ra.sorted()); XCTAssertEqual(rb, rb.sorted())
        }
    }

    func testAReentrantReceiverCallbackKeepsTheOrderAndNeverDeadlocks() throws {
        let (channel, peer) = try acceptorChannelAndPeerStream()
        var got: [Int] = []
        channel.setReceiver { bytes in
            got.append(self.seq(bytes))
            if self.seq(bytes) == 0 { peer.write(self.chunk(1)); channel.setReceiver { got.append(100 + self.seq($0)) } }
        }
        peer.write(chunk(0)); peer.write(chunk(2))
        XCTAssertEqual(got, [0, 101, 102])
    }

    func testACloseNeverDiscardsAcceptedChunksAndRejectsNewOnes() throws {
        let (channel, peer) = try acceptorChannelAndPeerStream()
        for n in 0..<3 { peer.write(chunk(n)) }
        var closes = 0; channel.onClosed { closes += 1 }
        peer.close()
        peer.write(chunk(9))                                              // after the close: not accepted
        var got: [Int] = []; channel.setReceiver { got.append(self.seq($0)) }
        XCTAssertEqual(got, [0, 1, 2], "the chunks accepted before the close stay deliverable")
        XCTAssertEqual(closes, 1)
    }

    func testACloseRacingTheReceiverInstallationDeliversTheCloseOnceAndEveryAcceptedChunkOnce() throws {
        for iteration in 0..<100 {
            let (channel, peer) = try acceptorChannelAndPeerStream()
            for n in 0..<10 { peer.write(chunk(n)) }
            let lock = NSLock(); var got: [Int] = []; var closes = 0
            channel.onClosed { lock.lock(); closes += 1; lock.unlock() }
            let group = DispatchGroup(); let start = DispatchSemaphore(value: 0)
            DispatchQueue.global().async(group: group) { start.wait(); channel.setReceiver { lock.lock(); got.append(self.seq($0)); lock.unlock() } }
            DispatchQueue.global().async(group: group) { start.wait(); peer.close() }
            start.signal(); start.signal()
            XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
            lock.lock(); let (g, c) = (got, closes); lock.unlock()
            XCTAssertEqual(g, Array(0..<10), "iteration \(iteration)"); XCTAssertEqual(c, 1, "iteration \(iteration)")
        }
    }

    func testExhaustingThePendingQueueClosesTheChannelInsteadOfDroppingSilently() throws {
        let (channel, peer) = try acceptorChannelAndPeerStream()
        var closes = 0; channel.onClosed { closes += 1 }
        for n in 0..<SecureChannel.pendingChunkLimit { peer.write(chunk(n)) }
        XCTAssertEqual(closes, 0, "at the bound nothing is lost and nothing is closed")
        peer.write(chunk(SecureChannel.pendingChunkLimit))               // one over the bound
        XCTAssertEqual(closes, 1, "the overflow closes the channel and the handler hears it")
        var got: [Int] = []; channel.setReceiver { got.append(self.seq($0)) }
        XCTAssertTrue(got.isEmpty, "the queue was discarded; no partial data is handed out")
        let (c2, p2) = try acceptorChannelAndPeerStream()
        var closed2 = 0; c2.onClosed { closed2 += 1 }
        p2.write(Data(count: SecureChannel.pendingByteLimit + 1))
        XCTAssertEqual(closed2, 1, "the byte bound is enforced too")
    }

    func testAnAuthenticatedChannelCanBeClaimedOnceAndARouterOfAClaimedChannelIsInert() throws {
        let (channel, _) = try acceptorChannelAndPeerStream()
        XCTAssertNotNil(channel.claim())
        XCTAssertNil(channel.claim(), "the second claim fails: whoever claims first owns the channel")
        let (c2, p2) = try acceptorChannelAndPeerStream()
        _ = c2.claim()
        let router = ApplicationRouter(channel: c2); var seen = 0; router.register { _ in seen += 1 }
        p2.write(chunk(1))
        XCTAssertEqual(seen, 0, "the router got nothing: the channel was claimed by someone else")
        let (c3, p3) = try acceptorChannelAndPeerStream()
        let live = ApplicationRouter(channel: c3); var got = 0; live.register { _ in got += 1 }
        p3.write(chunk(2))
        XCTAssertEqual(got, 1)
        XCTAssertNil(c3.claim(), "a channel that a router owns cannot be claimed again")
    }

    func testNoHandlerRunsBeforeTheOkEvenIfApplicationBytesArrive() {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        var outcome: AuthOutcome?
        let acceptor = TlsAuthenticator(environment: p.acceptorEnvironment, signer: p.acceptorSigner, timers: timers)
        acceptor.authenticateAsAcceptor(stream: aStream, facts: p.acceptorFacts()) { outcome = $0 }
        // A client that skips tls.auth and sends application bytes straight away.
        dStream.write(Data("{\"kind\":\"clipboard\"}\n".utf8))
        guard case .closedSilently? = outcome else { return XCTFail("\(String(describing: outcome))") }
        XCTAssertTrue(aStream.written.isEmpty, "nothing is ever written back to an unauthenticated client")
    }

    // R1: a chunk and a close that raced the authentication through the callbacks installed BEFORE it (the reader thread had already read them) must reach the receiver, in order.
    func testChunksAndACloseThatRacedTheAuthenticationAreDeliveredInOrderAfterTheLeftover() throws {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        var outcome: AuthOutcome?
        var oldBytes: ((Data) -> Void)?, oldClosed: (() -> Void)?
        let dialer = TlsAuthenticator(environment: p.dialerEnvironment, signer: p.dialerSigner, timers: timers)
        dialer.authenticateAsDialer(stream: dStream, facts: p.dialerFacts(), intendedAcceptorID: p.acceptorID) {
            outcome = $0
            oldBytes?(Data("late-1".utf8)); oldBytes?(Data("late-2".utf8)); oldClosed?()          // the reader delivers while the draining thread is still inside the completion
        }
        oldBytes = dStream.onBytes; oldClosed = dStream.onClosed
        let ctx = TlsAuthContext.bytes(role: .acceptor, version: 1, purpose: TlsAuthLimits.purposeControl, dialerID: p.dialerID, acceptorID: p.acceptorID, dialerLeaf: p.dialerLeaf, acceptorLeaf: p.acceptorLeaf,
                                       dialerIdentity: p.dialerSigner.publicKey, acceptorIdentity: p.acceptorSigner.publicKey, exporter: p.exporter)
        aStream.write(TlsAuthCodec.encode(.authAcceptor(signature: try p.acceptorSigner.key.signature(for: ctx).derRepresentation)))
        aStream.write(TlsAuthCodec.encode(.ok) + Data("early".utf8))
        guard case .authenticated(let channel)? = outcome else { return XCTFail("\(String(describing: outcome))") }
        var got: [String] = []; var closes = 0
        channel.onClosed { closes += 1 }; channel.setReceiver { got.append(String(decoding: $0, as: UTF8.self)) }
        XCTAssertEqual(got, ["early", "late-1", "late-2"]); XCTAssertEqual(closes, 1, "the close is delivered exactly once")
    }

    func testAChunkAfterTheAuthenticationStillArrivesAfterTheEarlierOnes() {
        let p = Pair()
        let (r, _, dStream, _) = run(p)
        guard case .authenticated(let channel)? = r.acceptor else { return XCTFail("\(String(describing: r.acceptor))") }
        var got: [String] = []; channel.setReceiver { got.append(String(decoding: $0, as: UTF8.self)) }
        dStream.write(Data("one".utf8)); dStream.write(Data("two".utf8))
        XCTAssertEqual(got, ["one", "two"])
    }

    func testBytesPipelinedWithOkReachTheReceiverAsLeftover() throws {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        var outcome: AuthOutcome?
        let dialer = TlsAuthenticator(environment: p.dialerEnvironment, signer: p.dialerSigner, timers: timers)
        dialer.authenticateAsDialer(stream: dStream, facts: p.dialerFacts(), intendedAcceptorID: p.acceptorID) { outcome = $0 }
        // A scripted acceptor: answer the hello, then deliver ok together with application bytes.
        XCTAssertFalse(dStream.written.isEmpty, "the dialer has sent its hello")
        let ctx = TlsAuthContext.bytes(role: .acceptor, version: 1, purpose: TlsAuthLimits.purposeControl, dialerID: p.dialerID, acceptorID: p.acceptorID, dialerLeaf: p.dialerLeaf, acceptorLeaf: p.acceptorLeaf,
                                       dialerIdentity: p.dialerSigner.publicKey, acceptorIdentity: p.acceptorSigner.publicKey, exporter: p.exporter)
        aStream.write(TlsAuthCodec.encode(.authAcceptor(signature: try p.acceptorSigner.key.signature(for: ctx).derRepresentation)))
        aStream.write(TlsAuthCodec.encode(.ok) + Data("early".utf8))
        guard case .authenticated(let channel)? = outcome else { return XCTFail("\(String(describing: outcome))") }
        var got: [Data] = []
        channel.setReceiver { got.append($0) }
        XCTAssertEqual(got, [Data("early".utf8)], "bytes that followed ok in the same read belong to the application and must not be lost")
    }

    func testARogueAcceptorNeverReceivesTheDialersSignature() {
        let p = Pair()
        let rogue = TestSigner()                                   // another identity key answers at the address
        let (r, _, dStream, _) = run(p, acceptorSigner: rogue)
        guard case .failed(.endpointRefused)? = r.dialer else { return XCTFail("\(String(describing: r.dialer))") }
        XCTAssertEqual(p.dialerSigner.calls, 0)
        XCTAssertTrue(dStream.closed)
        guard case .closedSilently? = r.acceptor else { return XCTFail("the rogue acceptor must see the dialer give up without auth_dialer") }
    }

    func testAForgedDialerIsClosedSilentlyAndNeverGetsAnOk() {
        let p = Pair()
        let impostor = TestSigner()
        let (r, aStream, _, _) = run(p, dialerSigner: impostor)
        guard case .closedSilently? = r.acceptor else { return XCTFail("\(String(describing: r.acceptor))") }
        XCTAssertFalse(aStream.written.contains { $0 == TlsAuthCodec.encode(.ok) })
    }

    func testSilentCloseHappensAtTheConfiguredDeadlineNotBefore() {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        var outcome: AuthOutcome?
        TlsAuthenticator(environment: p.acceptorEnvironment, signer: p.acceptorSigner, timers: timers).authenticateAsAcceptor(stream: aStream, facts: p.acceptorFacts()) { outcome = $0 }
        dStream.write(hello(dialer: "stranger", acceptor: p.acceptorID))
        XCTAssertFalse(aStream.closed, "the refusal is held until the deadline from accept")
        timers.advance(0.29); XCTAssertFalse(aStream.closed)
        timers.advance(0.02); XCTAssertTrue(aStream.closed)
        guard case .closedSilently? = outcome else { return XCTFail() }
    }

    func testHelloTimeoutClosesAnIdleConnection() {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, _) = FakeStream.pair()
        var outcome: AuthOutcome?
        TlsAuthenticator(environment: p.acceptorEnvironment, signer: p.acceptorSigner, timers: timers).authenticateAsAcceptor(stream: aStream, facts: p.acceptorFacts()) { outcome = $0 }
        timers.advance(1.9); XCTAssertNil(outcome)
        timers.advance(0.2)                                         // hello timeout at 2 s, then the silent-close deadline
        timers.advance(0.4)
        XCTAssertTrue(aStream.closed)
        guard case .closedSilently? = outcome else { return XCTFail("\(String(describing: outcome))") }
    }

    func testCompletionIsCalledExactlyOnce() {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        var count = 0
        TlsAuthenticator(environment: p.acceptorEnvironment, signer: p.acceptorSigner, timers: timers).authenticateAsAcceptor(stream: aStream, facts: p.acceptorFacts()) { _ in count += 1 }
        dStream.write(Data([0, 0, 0xFF, 0xFF, 1])); dStream.close(); timers.advance(30)
        XCTAssertEqual(count, 1)
    }

    func testTheSignerIsAskedExactlyOncePerHandshakeEvenWhenItFails() {
        let p = Pair()
        p.acceptorSigner.outcome = .temporarilyUnavailable(.keyStoreLocked)
        _ = run(p)
        XCTAssertEqual(p.acceptorSigner.calls, 1, "no retry loop of signing requests")
    }

    func testAnApplicationRouterExistsOnlyForAnAuthenticatedChannel() throws {
        let p = Pair()
        let (r, _, _, _) = run(p)
        guard case .authenticated(let acceptorChannel)? = r.acceptor, case .authenticated(let dialerChannel)? = r.dialer else { return XCTFail() }
        let router = ApplicationRouter(channel: acceptorChannel)
        var handled: [Data] = []
        router.register { handled.append($0) }
        dialerChannel.send(Data("after auth".utf8))
        XCTAssertEqual(handled, [Data("after auth".utf8)])
    }

    func testAForgetDuringTheHandshakeAbortsIt() {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        var outcome: AuthOutcome?
        let acceptor = TlsAuthenticator(environment: p.acceptorEnvironment, signer: p.acceptorSigner, timers: timers)
        let handle = acceptor.authenticateAsAcceptor(stream: aStream, facts: p.acceptorFacts()) { outcome = $0 }
        dStream.write(hello(dialer: p.dialerID, acceptor: p.acceptorID))        // acceptor signed and now waits for auth_dialer
        handle.revocationChanged(deviceID: p.dialerID)
        timers.advance(1)
        guard case .closedSilently? = outcome else { return XCTFail("\(String(describing: outcome))") }
        XCTAssertFalse(aStream.written.contains { $0 == TlsAuthCodec.encode(.ok) })
    }
}
