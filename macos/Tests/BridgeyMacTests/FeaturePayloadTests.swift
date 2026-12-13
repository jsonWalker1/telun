import CryptoKit
import XCTest
@testable import BridgeyMac

/// TLS step 2: the one opening step (openFeaturePayload) and the one sealing step (sealFeatureMessage) of feature
/// messages. Every handler and sender of the coordinator goes through them, and step 3 replaces them with TLS.
final class FeaturePayloadTests: XCTestCase {
    private let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    private let payload = Data(#"{"version":1,"alertId":"active"}"#.utf8)

    func testASealedMessageOpensWithTheSameKey() throws {
        let message = try XCTUnwrap(sealFeatureMessage("find.start", payload: payload, sessionID: "s1", key: key, messageID: "m1"))
        XCTAssertEqual(message.kind, "find.start")
        XCTAssertEqual(message.sessionId, "s1")
        XCTAssertEqual(message.messageId, "m1")
        XCTAssertEqual(openFeaturePayload(message, key: key), payload)
    }

    func testTheSealedMessageCarriesTheTransferFields() throws {
        let message = try XCTUnwrap(sealFeatureMessage("files.chunk", payload: payload, sessionID: "s1", key: key, transferID: "t1", sequence: 7))
        XCTAssertEqual(message.transferId, "t1")
        XCTAssertEqual(message.sequence, 7)
        XCTAssertNotEqual(message.ciphertext.flatMap { Data(base64Encoded: $0) }, payload, "the payload is not on the wire in clear")
    }

    func testEverySealUsesAFreshNonce() throws {
        let a = try XCTUnwrap(sealFeatureMessage("ping.request", payload: payload, sessionID: "s1", key: key))
        let b = try XCTUnwrap(sealFeatureMessage("ping.request", payload: payload, sessionID: "s1", key: key))
        XCTAssertNotEqual(a.nonce, b.nonce)
        XCTAssertNotEqual(a.messageId, b.messageId)
    }

    func testNoKeyOpensNothing() throws {
        let message = try XCTUnwrap(sealFeatureMessage("ping.request", payload: payload, sessionID: "s1", key: key))
        XCTAssertNil(openFeaturePayload(message, key: nil))
    }

    func testAMissingEnvelopeOpensNothing() {
        XCTAssertNil(openFeaturePayload(PairingMessage(kind: "clipboard.update", sessionId: "s1", messageId: "m1"), key: key))
        XCTAssertNil(openFeaturePayload(PairingMessage(kind: "clipboard.update", sessionId: "s1", messageId: "m1", nonce: "AAAAAAAAAAAAAAAA"), key: key))
    }

    func testATamperedCiphertextOrAnotherKeyOpensNothing() throws {
        let message = try XCTUnwrap(sealFeatureMessage("clipboard.update", payload: payload, sessionID: "s1", key: key))
        var bytes = try XCTUnwrap(message.ciphertext.flatMap { Data(base64Encoded: $0) })
        bytes[0] ^= 1
        let tampered = PairingMessage(kind: message.kind, sessionId: message.sessionId, messageId: message.messageId,
                                      nonce: message.nonce, ciphertext: bytes.base64EncodedString())
        XCTAssertNil(openFeaturePayload(tampered, key: key))
        XCTAssertNil(openFeaturePayload(message, key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }))
        XCTAssertNil(openFeaturePayload(PairingMessage(kind: "clipboard.update", sessionId: "s1", nonce: message.nonce, ciphertext: "not base64"), key: key))
    }

    /// Source scan (the coordinator is not unit-testable): no handler or sender decrypts or encrypts on its own any more.
    func testTheCoordinatorSealsAndOpensOnlyThroughTheTwoSteps() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BridgeyMac/Pairing.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(source.components(separatedBy: "decrypt(nonce:").count - 1, 1, "only openFeaturePayload decrypts")
        XCTAssertEqual(source.components(separatedBy: "try? encrypt(").count - 1, 1, "only sealFeatureMessage encrypts")
    }
}
