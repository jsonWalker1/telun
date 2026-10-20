#if DEBUG
import CryptoKit
import XCTest
@testable import BridgeyMac

/// Protocol layer of the BLE transport POC: pure, no Bluetooth, no sockets.
final class BlePocProtocolTests: XCTestCase {
    private let macKey = P256.Signing.PrivateKey()
    private let phoneKey = P256.Signing.PrivateKey()
    private let macID = "ff185f1a-mac"
    private let phoneID = "25b15cab-phone"

    private func pub(_ key: P256.Signing.PrivateKey) -> String { key.publicKey.x963Representation.base64EncodedString() }
    private func signer(_ key: P256.Signing.PrivateKey) -> (Data) -> String? {
        { try? key.signature(for: $0).derRepresentation.base64EncodedString() }
    }

    /// A test responder mirroring PocResponder (BlePocProtocol.kt): same transcript, labels and HKDF info.
    private struct Responder {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let nonce = PocCrypto.nonce()
        func reply(to hello: [String: Any], id: String, sign: (Data) -> String?, transport: String) -> ([String: Any], PocChannel) {
            let eph = ephemeral.publicKey.x963Representation.base64EncodedString()
            let t = pocTranscript(transport: transport, initiatorID: hello["id"] as! String, responderID: id,
                                  initiatorEph: hello["eph"] as! String, responderEph: eph,
                                  initiatorNonce: hello["n"] as! String, responderNonce: nonce)
            let remote = try! P256.KeyAgreement.PublicKey(x963Representation: Data(base64Encoded: hello["eph"] as! String)!)
            let shared = try! ephemeral.sharedSecretFromKeyAgreement(with: remote)
            let salt = Data(SHA256.hash(data: Data(base64Encoded: hello["n"] as! String)! + Data(base64Encoded: nonce)!))
            func key(_ d: String) -> SymmetricKey {
                shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("bridgey-poc-v1|\(transport)|\(d)".utf8), outputByteCount: 32)
            }
            return (["t": "hello", "v": 1, "id": id, "eph": eph, "n": nonce, "sig": sign(Data("responder".utf8) + t)!],
                    PocChannel(sendKey: key("r2i"), receiveKey: key("i2r"), peerID: hello["id"] as! String, transport: transport))
        }
    }

    private func payload(_ frame: Data?) -> Data { frame!.dropFirst(4) }

    func testTrustedPeersAuthenticateAndExchangeMessagesBothWays() throws {
        let initiator = PocInitiator(localID: macID, expectedPeerIDs: [phoneID], sign: signer(macKey),
                                     trustedKey: { $0 == self.phoneID ? self.pub(self.phoneKey) : nil }, transport: "ble")
        let (reply, phoneChannel) = Responder().reply(to: initiator.hello(), id: phoneID, sign: signer(phoneKey), transport: "ble")
        let (auth, macChannel) = try initiator.onHello(reply)
        XCTAssertEqual(auth["t"] as? String, "auth")
        XCTAssertEqual(macChannel.peerID, phoneID)
        XCTAssertEqual(phoneChannel.open(payload(macChannel.seal(Data("ping".utf8)))), Data("ping".utf8))
        XCTAssertEqual(macChannel.open(payload(phoneChannel.seal(Data("pong".utf8)))), Data("pong".utf8))
    }

    func testAnUntrustedOrUnexpectedOrImpersonatingResponderIsRejected() {
        let hello = { (initiator: PocInitiator) in initiator.hello() }
        let untrusted = PocInitiator(localID: macID, expectedPeerIDs: [phoneID], sign: signer(macKey), trustedKey: { _ in nil }, transport: "ble")
        XCTAssertThrowsError(try untrusted.onHello(Responder().reply(to: hello(untrusted), id: phoneID, sign: signer(phoneKey), transport: "ble").0)) {
            XCTAssertEqual($0 as? PocHandshakeError, PocHandshakeError(reason: "untrusted_peer"))
        }
        let other = PocInitiator(localID: macID, expectedPeerIDs: ["someone-else"], sign: signer(macKey), trustedKey: { _ in self.pub(self.phoneKey) }, transport: "ble")
        XCTAssertThrowsError(try other.onHello(Responder().reply(to: hello(other), id: phoneID, sign: signer(phoneKey), transport: "ble").0)) {
            XCTAssertEqual($0 as? PocHandshakeError, PocHandshakeError(reason: "unexpected_peer"))
        }
        let impostor = P256.Signing.PrivateKey()
        let checked = PocInitiator(localID: macID, expectedPeerIDs: [phoneID], sign: signer(macKey), trustedKey: { _ in self.pub(self.phoneKey) }, transport: "ble")
        XCTAssertThrowsError(try checked.onHello(Responder().reply(to: hello(checked), id: phoneID, sign: signer(impostor), transport: "ble").0)) {
            XCTAssertEqual($0 as? PocHandshakeError, PocHandshakeError(reason: "bad_signature"))
        }
    }

    func testTamperedReplayedAndReorderedFramesAreRejected() throws {
        let initiator = PocInitiator(localID: macID, expectedPeerIDs: [phoneID], sign: signer(macKey), trustedKey: { _ in self.pub(self.phoneKey) }, transport: "tcp")
        let (reply, phone) = Responder().reply(to: initiator.hello(), id: phoneID, sign: signer(phoneKey), transport: "tcp")
        let (_, mac) = try initiator.onHello(reply)
        let first = payload(mac.seal(Data("1".utf8)))
        let second = payload(mac.seal(Data("2".utf8)))
        var tampered = first
        tampered[tampered.index(before: tampered.endIndex)] ^= 1
        XCTAssertNil(phone.open(tampered))
        XCTAssertNil(phone.open(second), "reordered")
        XCTAssertNotNil(phone.open(first))
        XCTAssertNil(phone.open(first), "replayed")
        XCTAssertNotNil(phone.open(second))
        XCTAssertEqual(phone.rejected, 3)
    }

    func testFramesSurviveArbitraryChunkingAndOversizeIsRefused() throws {
        let decoder = PocFrameDecoder()
        let stream = PocWire.frame(Data("hello".utf8)) + PocWire.frame(Data()) + PocWire.frame(Data(repeating: 7, count: 3_000))
        var frames: [Data] = []
        var offset = 0
        while offset < stream.count {
            frames += try decoder.push(stream.subdata(in: offset..<min(stream.count, offset + 17)))
            offset += 17
        }
        XCTAssertEqual(frames.map(\.count), [5, 0, 3_000])
        XCTAssertThrowsError(try PocFrameDecoder(maxFrame: 10).push(PocWire.frame(Data(count: 11))))
    }

    /// Fixed vectors shared with BlePocProtocolTest.kt (HKDF cross-checked with Python hmac, AES-GCM with JCE).
    func testKeyDerivationAndSealingMatchTheAndroidImplementation() throws {
        func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(repeating: 1, count: 32)), salt: Data(repeating: 2, count: 32),
                                         info: Data("bridgey-poc-v1|ble|i2r".utf8), outputByteCount: 32)
        XCTAssertEqual(hex(key.withUnsafeBytes { Data($0) }), "47902807be3d50814cfd4eec81a80416f8c304d2be69ab3d1e4d0a09b56cb635")
        XCTAssertEqual(hex(try PocCrypto.seal(key, counter: 5, aad: PocChannel.header(5), plaintext: Data("hello".utf8))),
                       "e42acb0744c2a952e367ca9554c59a61b6f27ad6c7")
    }

    func testAnOperationIsAppliedOnceAndStateNeverGoesBack() {
        let state = PocPeerState()
        XCTAssertEqual(state.apply(op: "1", key: "n", version: 1), "applied")
        XCTAssertEqual(state.apply(op: "1", key: "n", version: 1), "duplicate")
        XCTAssertEqual(state.apply(op: "3", key: "n", version: 3), "applied")
        XCTAssertEqual(state.apply(op: "2", key: "n", version: 2), "stale")
        XCTAssertEqual(state.version("n"), 3)
    }
}
#endif
