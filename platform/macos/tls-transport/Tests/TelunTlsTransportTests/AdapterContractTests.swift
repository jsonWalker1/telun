import CryptoKit
import Foundation
import Network
import TelunTlsAuth
import XCTest
@testable import TelunTlsTransport

/// ADAPTER CONTRACT TEST, test code only. It drives the public API of the Phase A core with this adapter's facts and byte streams over a real loopback TLS 1.3
/// connection, to show that the facts and the stream are what the core needs. It is **not** the production wiring of tls.auth into the transport (Phase C).
@available(macOS 15.0, *)
final class AdapterContractTests: XCTestCase {
    private let queue = DispatchQueue(label: "adapter-contract")
    private var listener: NWListener?
    private var keep: [NWConnection] = []
    override func tearDown() { listener?.cancel(); keep.forEach { $0.cancel() }; keep = []; listener = nil }

    private final class Signer: IdentitySigner {
        let key = P256.Signing.PrivateKey(); var calls = 0
        var publicKey: Data { key.publicKey.x963Representation }
        func sign(_ message: Data, interaction: SignInteraction) -> SignOutcome { calls += 1; return .signed(der: try! key.signature(for: message).derRepresentation) }
    }
    private final class Pins: PinDirectory { var peers: [String: PinnedPeer] = [:]; func pinnedPeer(deviceID: String) -> PinnedPeer? { peers[deviceID] } }
    private final class NoRevocations: RevocationView { func isRevocationPending(_ deviceID: String) -> Bool { false } }

    private func environment(id: String, signer: Signer, pins: Pins, limits: TlsAuthLimits, clock: MonotonicClock) -> TlsAuthEnvironment {
        let known = KnownSources(limits: limits, clock: clock)
        return TlsAuthEnvironment(ownDeviceID: id, ownIdentityKey: signer.publicKey, pins: pins, revocations: NoRevocations(),
                                  budget: SigningBudget(limits: limits, clock: clock, known: known), limits: limits, clock: clock)
    }

    private func connection() throws -> (server: NWConnection, client: NWConnection, serverLeaf: TlsLeafIdentity, clientLeaf: TlsLeafIdentity) {
        let serverLeaf = try TlsLeafIdentityFactory.make(), clientLeaf = try TlsLeafIdentityFactory.make()
        let ready = DispatchSemaphore(value: 0), listening = DispatchSemaphore(value: 0); var serverConnection: NWConnection?
        let l = try NWListener(using: TlsTransportParameters.make(identity: serverLeaf, queue: queue), on: .any); listener = l
        l.newConnectionHandler = { c in serverConnection = c; c.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }; c.start(queue: self.queue) }
        l.stateUpdateHandler = { if case .ready = $0 { listening.signal() } }
        l.start(queue: queue); XCTAssertEqual(listening.wait(timeout: .now() + 5), .success)
        let c = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(l.port), using: TlsTransportParameters.make(identity: clientLeaf, queue: queue))
        c.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }; c.start(queue: queue)
        XCTAssertEqual(ready.wait(timeout: .now() + 8), .success); XCTAssertEqual(ready.wait(timeout: .now() + 8), .success)
        keep = [c, try XCTUnwrap(serverConnection)]
        return (try XCTUnwrap(serverConnection), c, serverLeaf, clientLeaf)
    }

    func testTheCoreAuthenticatesOverTheAdapterAndAnImpostorIsRefused() throws {
        let clock = SystemMonotonicClock(), timers = DispatchTimerPort(queue: queue), limits = TlsAuthLimits()
        let macSigner = Signer(), phoneSigner = Signer(), impostor = Signer()
        let macPins = Pins(), phonePins = Pins()
        macPins.peers["phone-0001"] = PinnedPeer(deviceID: "phone-0001", identityKey: phoneSigner.publicKey)
        phonePins.peers["mac-0001"] = PinnedPeer(deviceID: "mac-0001", identityKey: macSigner.publicKey)
        for attempt in ["genuine", "impostor"] {
            let c = try connection()
            let serverFacts = try NetworkTlsFacts.extract(from: c.server, ownLeafPublicKey: c.serverLeaf.publicKey).get()
            let clientFacts = try NetworkTlsFacts.extract(from: c.client, ownLeafPublicKey: c.clientLeaf.publicKey).get()
            let acceptor = TlsAuthenticator(environment: environment(id: "mac-0001", signer: macSigner, pins: macPins, limits: limits, clock: clock), signer: macSigner, timers: timers)
            let dialerSigner = attempt == "genuine" ? phoneSigner : impostor
            let dialer = TlsAuthenticator(environment: environment(id: "phone-0001", signer: dialerSigner, pins: phonePins, limits: limits, clock: clock), signer: dialerSigner, timers: timers)
            let acceptorDone = XCTestExpectation(description: "acceptor \(attempt)"), dialerDone = XCTestExpectation(description: "dialer \(attempt)")
            let lock = NSLock(); var acceptorOutcome: AuthOutcome?, dialerOutcome: AuthOutcome?
            let serverStream = NWByteStream(connection: c.server, queue: queue), clientStream = NWByteStream(connection: c.client, queue: queue)
            queue.async {
                acceptor.authenticateAsAcceptor(stream: serverStream, facts: serverFacts) { lock.lock(); acceptorOutcome = $0; lock.unlock(); acceptorDone.fulfill() }
                dialer.authenticateAsDialer(stream: clientStream, facts: clientFacts, intendedAcceptorID: "mac-0001") { lock.lock(); dialerOutcome = $0; lock.unlock(); dialerDone.fulfill() }
            }
            wait(for: [acceptorDone, dialerDone], timeout: 10)
            lock.lock(); defer { lock.unlock() }
            if attempt == "genuine" {
                guard case .authenticated(let a)? = acceptorOutcome, case .authenticated(let d)? = dialerOutcome else { return XCTFail("\(String(describing: acceptorOutcome)) \(String(describing: dialerOutcome))") }
                XCTAssertEqual(a.peerDeviceID, "phone-0001"); XCTAssertEqual(d.peerDeviceID, "mac-0001")
                let got = XCTestExpectation(description: "application bytes"); var bytes = Data()
                a.claim()!.setReceiver { bytes.append($0); got.fulfill() }       // an authenticated channel is used through its one-shot claim
                d.claim()!.send(Data("after tls.auth".utf8))
                lock.unlock(); wait(for: [got], timeout: 5); lock.lock()
                XCTAssertEqual(bytes, Data("after tls.auth".utf8))
            } else {
                guard case .closedSilently? = acceptorOutcome else { return XCTFail("an impostor must be refused silently: \(String(describing: acceptorOutcome))") }
            }
            listener?.cancel(); keep.forEach { $0.cancel() }
        }
    }
}
