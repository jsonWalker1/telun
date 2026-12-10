import CryptoKit
import XCTest
@testable import BridgeyMac

/// M2.4-U1: the real Mac responder state machine replayed through the whole handshake M1 to M6 with the fixed
/// values of protocol/test-vectors/qr-pairing-v1.json, which an independent Python reference produced (its output
/// was verified to equal the committed file). Every comparison below is against a value of that reference, except
/// where a comment says CONSISTENCY. The reference's identity signatures use a fixed nonce, so the signing closure
/// acts as an oracle: it records the signature input the state machine hands it and answers with the reference's
/// signature.
final class QrPairingVectorReplayTests: XCTestCase {
    private typealias Q = QrPairingV1

    private struct Vector {
        let inputs: [String: String]
        let expected: [String: Any]
        func input(_ key: String) -> Data { Data(base64Encoded: inputs[key]!)! }
        func data(_ key: String) -> Data { Data(base64Encoded: expected[key] as! String)! }
        func text(_ key: String) -> String { expected[key] as! String }
    }

    private lazy var vector: Vector = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/qr-pairing-v1.json")
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return Vector(inputs: json["inputs"] as! [String: String], expected: json["expected"] as! [String: Any])
    }()

    private let token = ObjectIdentifier(NSObject())
    private var hsid: String { vector.inputs["hsid"]! }

    /// The signature inputs the state machine passed to the signer, in order.
    private final class SignLog { var inputs: [Data] = [] }

    /// A responder whose identity, randomness and ephemeral key are the vector's. The randomness is consumed in the
    /// order the responder asks for it (pid, ps, then the Mac nonce); a request of another size or order returns nil.
    private func responder(_ log: SignLog = SignLog()) -> QrPairingResponder {
        let v = vector
        var queue = [v.input("pid"), v.input("ps"), v.input("macNonce")]
        var asked = 0
        let sizes = [16, 32, 32]
        return QrPairingResponder(
            localDeviceID: v.inputs["macDeviceId"]!, localName: { v.inputs["macName"]! },
            identityKey: { v.input("macIdentityKey") },
            sign: { data in log.inputs.append(data); return v.input("macSignature") },
            pinnedDevice: { _ in nil }, isRepairable: { _ in false },
            now: { 1_000 },
            random: { count in
                asked += 1
                guard !queue.isEmpty, asked <= sizes.count, sizes[asked - 1] == count else { return nil }
                return queue.removeFirst()
            },
            ephemeralKey: { try! P256.KeyAgreement.PrivateKey(rawRepresentation: v.input("macEphemeralPrivate")) })
    }

    private func m1(binder: Data? = nil, hsid: String? = nil, pid: Data? = nil) -> QrPairingMessage {
        let v = vector
        return .initiate(handshakeID: hsid ?? v.inputs["hsid"]!, pid: pid ?? v.input("pid"),
                         ephemeralKey: v.data("phoneEphemeralKey"), nonce: v.input("phoneNonce"), binder: binder ?? v.data("binder"))
    }

    private func flipped(_ data: Data, at index: Int) -> Data {
        var copy = data
        copy[index] ^= 0x01
        return copy
    }

    func testTheOfferTheResponderMakesFromTheVectorsRandomnessIsTheVectorsUri() throws {
        let mac = responder()
        let uri = try XCTUnwrap(mac.start(mode: .new))
        XCTAssertEqual(uri, vector.text("uri"))
        XCTAssertEqual(Q.scan(uri), .payload(Q.Payload(pid: vector.input("pid"), secret: vector.input("ps"),
                                                       macID: vector.data("mid"), macFingerprint: vector.data("mfp"))))
    }

    func testTheWholeHandshakeOfTheRealResponderMatchesTheIndependentReferenceValueByValue() throws {
        let log = SignLog()
        let mac = responder(log)
        _ = try XCTUnwrap(mac.start(mode: .new))

        // M1: the vector's, whose binder the reference computed. Accepting it needs the responder's context, binder
        // key, handshake id and early secret to equal the reference's.
        guard case let .send(replies) = mac.receiveInit(m1(), from: token) else {
            return XCTFail("the binder computed by the independent reference was not accepted: \(mac.phase)")
        }
        XCTAssertEqual(mac.phase, .connecting)
        XCTAssertEqual(replies.count, 2, "M2 and M3")

        // M2: the injected key and nonce (CONSISTENCY: echoes of what was injected).
        guard case let .response(handshakeID, macEphemeral, macNonce) = replies[0] else { return XCTFail("first reply is not M2") }
        XCTAssertEqual(handshakeID, hsid)
        XCTAssertEqual(macEphemeral, vector.data("macEphemeralKey"), "CONSISTENCY: the injected key")
        XCTAssertEqual(macNonce, vector.input("macNonce"), "CONSISTENCY: the injected nonce")

        // M3: sealed with the Mac's AEAD key and IV over T_3 (identity, signature, Finished). Equality with the
        // reference's record covers the ECDH result z, the early and handshake secrets, T_1/T_2, the signature input
        // and FIN_M.
        guard case let .macAuth(_, macRecord) = replies[1] else { return XCTFail("second reply is not M3") }
        XCTAssertEqual(macRecord, vector.data("macAuthRecord"), "M3 record")
        XCTAssertEqual(log.inputs, [vector.data("macSignatureInput")], "the signature input handed to the signer is the reference's")

        // M4: the reference's phone record. Opening and verifying it needs the phone-to-Mac key and IV, the phone's
        // signature over the reference's transcript, FIN_P and T_4 to be right.
        XCTAssertEqual(mac.receive(.phoneAuth(handshakeID: hsid, record: vector.data("phoneAuthRecord")), from: token), .send([]))
        guard case let .confirm(prompt) = mac.phase else { return XCTFail("no prompt after M4: \(mac.phase)") }
        XCTAssertEqual(prompt.checkCode, UInt32(vector.expected["checkCode"] as! Int), "check code")
        XCTAssertEqual(prompt.kind, .newPairing)
        XCTAssertEqual(prompt.name, vector.inputs["phoneName"])

        // M5: after Accept.
        let accepted = try XCTUnwrap(mac.accept())
        XCTAssertEqual(accepted.reply, .send([.done(handshakeID: hsid, mac: vector.data("doneMac"))]), "DONE_M")
        XCTAssertEqual(mac.phase, .finishing)

        // M6 and the write.
        guard case let .write(write) = mac.receive(.done(handshakeID: hsid, mac: vector.data("donePhone")), from: token) else {
            return XCTFail("the reference's DONE_P was not accepted: \(mac.phase)")
        }
        XCTAssertEqual(write.sessionID, vector.text("sessionId"), "session id")
        XCTAssertEqual(write.sessionKey, vector.data("sessionKey"), "session key")
        XCTAssertEqual(write.deviceID, vector.inputs["phoneDeviceId"])
        XCTAssertEqual(write.identityKey, vector.inputs["phoneIdentityKey"], "the pinned key text is the reference's phone key")
        XCTAssertEqual(write.name, vector.inputs["phoneName"])
        XCTAssertEqual(write.expected, .absent)
        XCTAssertEqual(write.verifiedPlatform, "android")
    }

    func testAnyChangedBitOfTheVectorsM1IsRefused() throws {
        for index in 0..<32 {
            let mac = responder()
            _ = try XCTUnwrap(mac.start(mode: .new))
            XCTAssertEqual(mac.receiveInit(m1(binder: flipped(vector.data("binder"), at: index)), from: token), .close(.failed), "binder byte \(index)")
        }
        let mac = responder()
        _ = try XCTUnwrap(mac.start(mode: .new))
        let last = hsid.hasSuffix("0") ? "1" : "0"
        XCTAssertEqual(mac.receiveInit(m1(hsid: String(hsid.dropLast()) + last), from: token), .close(.failed),
                       "the handshake id is part of the context the binder covers")
        let other = responder()
        _ = try XCTUnwrap(other.start(mode: .new))
        XCTAssertEqual(other.receiveInit(m1(pid: flipped(vector.input("pid"), at: 0)), from: token), .close(.expiredOrUnknown))
    }

    func testAnyChangedBitOfThePhonesAuthenticationRecordFailsAndWritesNothing() throws {
        let record = vector.data("phoneAuthRecord")
        for index in record.indices {
            let mac = responder()
            _ = try XCTUnwrap(mac.start(mode: .new))
            guard case .send = mac.receiveInit(m1(), from: token) else { return XCTFail("M1") }
            let reply = mac.receive(.phoneAuth(handshakeID: hsid, record: flipped(record, at: index)), from: token)
            XCTAssertEqual(reply, .close(.failed), "record byte \(index)")
            XCTAssertEqual(mac.phase, .ended(.failed), "record byte \(index)")
        }
    }

    func testAnyChangedBitOfThePhonesDoneValueNeverWrites() throws {
        for index in 0..<32 {
            let mac = responder()
            _ = try XCTUnwrap(mac.start(mode: .new))
            guard case .send = mac.receiveInit(m1(), from: token) else { return XCTFail("M1") }
            XCTAssertEqual(mac.receive(.phoneAuth(handshakeID: hsid, record: vector.data("phoneAuthRecord")), from: token), .send([]))
            _ = try XCTUnwrap(mac.accept())
            let reply = mac.receive(.done(handshakeID: hsid, mac: flipped(vector.data("donePhone"), at: index)), from: token)
            if case .write = reply { XCTFail("DONE_P byte \(index) was accepted") }
            XCTAssertEqual(reply, .close(.failed), "DONE_P byte \(index)")
        }
    }

    func testAnInvalidPhoneEphemeralKeyInM1IsRefusedBeforeTheBinder() throws {
        let mac = responder()
        _ = try XCTUnwrap(mac.start(mode: .new))
        let wrong = QrPairingMessage.initiate(handshakeID: hsid, pid: vector.input("pid"),
                                              ephemeralKey: flipped(vector.data("phoneEphemeralKey"), at: 40),
                                              nonce: vector.input("phoneNonce"), binder: vector.data("binder"))
        XCTAssertEqual(mac.receiveInit(wrong, from: token), .close(.failed))
    }

    func testTheProductionDefaultStillUsesAFreshEphemeralKeyPerHandshake() throws {
        // A responder built without the new parameter (as the coordinator builds it) uses a fresh key each time.
        func m2Key() throws -> Data {
            let id = "ff185f1a-3937-46c7-af02-a48265daecbf"
            let key = P256.Signing.PrivateKey()
            let mac = QrPairingResponder(localDeviceID: id, localName: { "Mac" }, identityKey: { key.publicKey.x963Representation },
                                         sign: { try? key.signature(for: $0).derRepresentation },
                                         pinnedDevice: { _ in nil }, isRepairable: { _ in false })
            let phone = QrTestPhone(uri: try XCTUnwrap(mac.start(mode: .new)))
            guard case let .send(replies) = mac.receiveInit(phone.m1(), from: token), case let .response(_, eM, _) = replies[0] else {
                throw XCTSkip("no M2")
            }
            return eM
        }
        let first = try m2Key()
        let second = try m2Key()
        XCTAssertEqual(first.count, 65)
        XCTAssertNotNil(Q.ephemeralKey(first))
        XCTAssertNotEqual(first, second)
    }

    func testNoProductionCodeInjectsAFixedEphemeralKey() throws {
        // A supplementary static check (a source scan run as a test): the coordinator builds the responder without
        // the `ephemeralKey:` parameter.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
        let text = try String(contentsOf: root.appendingPathComponent("macos/Sources/BridgeyMac/Pairing.swift"), encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "QrPairingResponder("))
        var depth = 0
        var end = start.lowerBound
        for index in text[start.lowerBound...].indices {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" { depth -= 1; if depth == 0 { end = index; break } }
        }
        XCTAssertFalse(text[start.lowerBound...end].contains("ephemeralKey"), "the coordinator passes no ephemeral key")
    }
}
