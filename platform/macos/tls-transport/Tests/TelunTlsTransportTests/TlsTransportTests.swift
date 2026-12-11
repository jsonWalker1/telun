import CryptoKit
import Foundation
import Network
import Security
import TelunTlsAuth
import XCTest
@testable import TelunTlsTransport

/// Real Network.framework over loopback, with listener and connection created in TEST code only: the adapter layer has no listener or dialer.
@available(macOS 15.0, *)
final class TlsTransportTests: XCTestCase {
    private let queue = DispatchQueue(label: "tls-transport-tests")
    private var listener: NWListener?
    private var keep: [NWConnection] = []
    override func tearDown() { listener?.cancel(); keep.forEach { $0.cancel() }; keep = []; listener = nil }

    /// Connects a client to a listener with the given parameters. Returns nil connections when the handshake did not complete within `timeout`.
    private func connect(server: NWParameters, client: NWParameters, timeout: TimeInterval = 8) throws -> (server: NWConnection, client: NWConnection)? {
        let listening = DispatchSemaphore(value: 0), ready = DispatchSemaphore(value: 0)
        var serverConnection: NWConnection?
        let lock = NSLock()
        let l = try NWListener(using: server, on: .any); listener = l
        l.newConnectionHandler = { connection in
            lock.lock(); serverConnection = connection; lock.unlock()
            connection.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            connection.start(queue: self.queue)
        }
        l.stateUpdateHandler = { if case .ready = $0 { listening.signal() } }
        l.start(queue: queue)
        XCTAssertEqual(listening.wait(timeout: .now() + 5), .success)
        let port = try XCTUnwrap(l.port)
        let c = NWConnection(host: "127.0.0.1", port: port, using: client)
        c.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        c.start(queue: queue)
        keep = [c]
        guard ready.wait(timeout: .now() + timeout) == .success, ready.wait(timeout: .now() + timeout) == .success else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let s = serverConnection else { return nil }
        keep.append(s)
        return (s, c)
    }

    private func parameters(_ leaf: TlsLeafIdentity) -> NWParameters { TlsTransportParameters.make(identity: leaf, queue: queue) }

    // MARK: TLS 1.3 only, anonymous throw-away certificates, mutual

    func testMutualTls13HandshakeWithThrowAwayCertificatesAndAcceptAnyVerifyPolicy() throws {
        let serverLeaf = try TlsLeafIdentityFactory.make(), clientLeaf = try TlsLeafIdentityFactory.make()
        let pair = try XCTUnwrap(try connect(server: parameters(serverLeaf), client: parameters(clientLeaf)), "the handshake must complete with certificates nobody trusts")
        let serverFacts = try NetworkTlsFacts.extract(from: pair.server, ownLeafPublicKey: serverLeaf.publicKey).get()
        let clientFacts = try NetworkTlsFacts.extract(from: pair.client, ownLeafPublicKey: clientLeaf.publicKey).get()
        XCTAssertEqual(serverFacts.exporter, clientFacts.exporter, "the TLS exporter is equal on both ends")
        XCTAssertEqual(serverFacts.exporter.count, 32); XCTAssertNotEqual(serverFacts.exporter, Data(count: 32))
        XCTAssertEqual(serverFacts.peerLeafPublicKey, clientLeaf.publicKey, "the acceptor sees the dialer's leaf key")
        XCTAssertEqual(clientFacts.peerLeafPublicKey, serverLeaf.publicKey, "the dialer sees the acceptor's leaf key")
        XCTAssertEqual(serverFacts.ownLeafPublicKey, serverLeaf.publicKey)
        XCTAssertEqual(clientFacts.remote.port, try XCTUnwrap(listener?.port).rawValue, "the dialer's remote endpoint is the listener's port")
        XCTAssertEqual(NetworkTlsFacts.negotiatedVersion(of: pair.server), 0x0304, "TLS 1.3")
    }

    func testEveryConnectionHasItsOwnExporter() throws {
        let serverLeaf = try TlsLeafIdentityFactory.make(), clientLeaf = try TlsLeafIdentityFactory.make()
        var exporters = Set<Data>()
        for _ in 0..<3 {
            let pair = try XCTUnwrap(try connect(server: parameters(serverLeaf), client: parameters(clientLeaf)))
            exporters.insert(try NetworkTlsFacts.extract(from: pair.client, ownLeafPublicKey: clientLeaf.publicKey).get().exporter)
            listener?.cancel(); keep.forEach { $0.cancel() }
        }
        XCTAssertEqual(exporters.count, 3, "a new session, a new exporter: a captured signature cannot be replayed on another connection")
    }

    func testAClientThatOnlyOffersTls12CannotConnect() throws {
        let serverLeaf = try TlsLeafIdentityFactory.make()
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, queue)
        let client = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        XCTAssertNil(try connect(server: parameters(serverLeaf), client: client, timeout: 3), "TLS 1.3 only: a TLS 1.2 client must fail")
    }

    func testAnAcceptorRefusesADialerThatPresentsNoCertificate() throws {
        let serverLeaf = try TlsLeafIdentityFactory.make()
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, queue)
        let client = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let pair = try connect(server: parameters(serverLeaf), client: client, timeout: 3)
        if let pair {   // the client may report ready before the server rejects (TLS 1.3 client certificates arrive after the client's Finished): the facts must then fail on the server
            if case .failure = NetworkTlsFacts.extract(from: pair.server, ownLeafPublicKey: serverLeaf.publicKey) {} else { XCTFail("a server connection without a peer certificate must not yield facts") }
        }
    }

    func testFactsFailClosedWithATypedErrorWhenThereIsNoTlsSession() {
        let plain = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        if case .failure(let error) = NetworkTlsFacts.extract(from: plain, ownLeafPublicKey: Data(count: 65)) { XCTAssertEqual(error, .noTlsMetadata) } else { XCTFail() }
    }

    // MARK: the byte stream

    func testByteStreamCarriesBytesBothWaysAndReportsCloseExactlyOnce() throws {
        let a = try TlsLeafIdentityFactory.make(), b = try TlsLeafIdentityFactory.make()
        let pair = try XCTUnwrap(try connect(server: parameters(a), client: parameters(b)))
        let server = NWByteStream(connection: pair.server, queue: queue), client = NWByteStream(connection: pair.client, queue: queue)
        let received = XCTestExpectation(description: "server received"), echoed = XCTestExpectation(description: "client received"), closed = XCTestExpectation(description: "server saw close")
        var serverGot = Data(), clientGot = Data(); var closedCount = 0
        let lock = NSLock()
        server.onBytes = { data in lock.lock(); serverGot.append(data); let done = serverGot.count >= 5; lock.unlock(); if done { received.fulfill() } }
        client.onBytes = { data in lock.lock(); clientGot.append(data); let done = clientGot.count >= 3; lock.unlock(); if done { echoed.fulfill() } }
        server.onClosed = { lock.lock(); closedCount += 1; lock.unlock(); closed.fulfill() }
        client.write(Data("hello".utf8)); server.write(Data("hey".utf8))
        wait(for: [received, echoed], timeout: 5)
        XCTAssertEqual(serverGot, Data("hello".utf8)); XCTAssertEqual(clientGot, Data("hey".utf8))
        client.close()
        wait(for: [closed], timeout: 5)
        server.onBytes = nil
        Thread.sleep(forTimeInterval: 0.3)
        lock.lock(); XCTAssertEqual(closedCount, 1, "close is reported once"); lock.unlock()
    }

    func testReplacingTheReceiverDuringACallbackLosesNoBytes() throws {
        let a = try TlsLeafIdentityFactory.make(), b = try TlsLeafIdentityFactory.make()
        let pair = try XCTUnwrap(try connect(server: parameters(a), client: parameters(b)))
        let server = NWByteStream(connection: pair.server, queue: queue), client = NWByteStream(connection: pair.client, queue: queue)
        let done = XCTestExpectation(description: "both chunks"); let lock = NSLock(); var first = Data(), second = Data()
        server.onBytes = { data in      // what a SecureChannel does: it replaces the stream's callbacks from inside the first delivery
            lock.lock(); first.append(data); lock.unlock()
            server.onBytes = { data in lock.lock(); second.append(data); lock.unlock(); done.fulfill() }
        }
        client.write(Data("one".utf8))
        Thread.sleep(forTimeInterval: 0.3)
        client.write(Data("two".utf8))
        wait(for: [done], timeout: 5)
        lock.lock(); XCTAssertEqual(first, Data("one".utf8)); XCTAssertEqual(second, Data("two".utf8)); lock.unlock()
    }
}
