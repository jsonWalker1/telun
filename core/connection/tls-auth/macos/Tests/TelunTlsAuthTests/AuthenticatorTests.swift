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

    func testBytesPipelinedWithOkReachTheReceiverAsLeftover() throws {
        let p = Pair()
        let timers = FakeTimers(clock: p.clock)
        let (aStream, dStream) = FakeStream.pair()
        var outcome: AuthOutcome?
        let dialer = TlsAuthenticator(environment: p.dialerEnvironment, signer: p.dialerSigner, timers: timers)
        dialer.authenticateAsDialer(stream: dStream, facts: p.dialerFacts(), intendedAcceptorID: p.acceptorID) { outcome = $0 }
        // A scripted acceptor: answer the hello, then deliver ok together with application bytes.
        XCTAssertFalse(dStream.written.isEmpty, "the dialer has sent its hello")
        let ctx = TlsAuthContext.bytes(role: .acceptor, version: 1, dialerID: p.dialerID, acceptorID: p.acceptorID, dialerLeaf: p.dialerLeaf, acceptorLeaf: p.acceptorLeaf,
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
