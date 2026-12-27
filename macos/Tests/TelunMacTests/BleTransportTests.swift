import CryptoKit
import XCTest
@testable import TelunMac

/// BLE transport (Phase B1): the Mac's handshake over production primitives, sealed link frames,
/// stream framing, and the cross-platform vectors shared with android BleTransportTest.
final class BleTransportTests: XCTestCase {
    private struct Device {
        let id: String
        let key = P256.Signing.PrivateKey()
        var identityKey: String { key.publicKey.x963Representation.base64EncodedString() }
        var identity: BleIdentity {
            let key = self.key
            return BleIdentity(deviceID: id, identityKey: { key.publicKey.x963Representation.base64EncodedString() },
                               sign: { try? key.signature(for: $0).derRepresentation.base64EncodedString() })
        }
    }

    /// The phone's side (production code is Kotlin: BleResponderHandshake), mirrored for these tests.
    private final class TestResponder {
        let local: Device
        let trusted: [String: String]
        var signer: ((Data) -> String?)?
        private(set) var key: Data?
        private(set) var transcript: Data?

        init(local: Device, trusted: [String: String]) {
            self.local = local
            self.trusted = trusted
        }

        func answer(_ offer: [String: Any]) -> [String: Any]? {
            guard let linkID = offer["linkId"] as? String, let macID = offer["deviceId"] as? String,
                  let macEph = offer["publicKey"] as? String, trusted[macID] != nil else { return nil }
            let ephemeral = P256.KeyAgreement.PrivateKey()
            let eph = ephemeral.publicKey.x963Representation.base64EncodedString()
            guard let material = try? ProtocolCrypto.material(privateKey: ephemeral, remoteKey: macEph, sessionID: linkID) else { return nil }
            let t = BleWire.transcript(linkID: linkID, initiatorID: macID, responderID: local.id, initiatorEph: macEph, responderEph: eph)
            key = material.key
            transcript = t
            let sign = signer ?? local.identity.sign
            return ["k": "ble.answer", "v": 1, "linkId": linkID, "deviceId": local.id, "publicKey": eph,
                    "identityKey": local.identityKey,
                    "proof": ProtocolCrypto.proof(key: material.key, sessionID: linkID, deviceID: local.id, identityKey: local.identityKey),
                    "signature": sign(t) ?? ""]
        }

        /// The responder's checks on ble.confirm (what the phone does), returning its cipher.
        func confirm(_ message: [String: Any], macID: String) -> BleLinkCipher? {
            guard let key, let transcript, let linkID = message["linkId"] as? String,
                  let identityKey = message["identityKey"] as? String, identityKey == trusted[macID],
                  let proof = message["proof"] as? String, let signature = message["signature"] as? String,
                  ProtocolCrypto.isValid(proof: proof, key: key, sessionID: linkID, deviceID: macID, identityKey: identityKey),
                  bleVerifySignature(signature, identityKey: identityKey, data: transcript) else { return nil }
            return BleLinkCipher.forResponder(key: key, linkID: linkID)
        }
    }

    private let mac = Device(id: "25b15cab-0000-4000-8000-000000000001")
    private let phone = Device(id: "ff185f1a-0000-4000-8000-000000000002")
    private let stranger = Device(id: "0badc0de-0000-4000-8000-000000000003")

    private func reason(_ block: () throws -> Void) -> String? {
        do { try block(); return nil } catch let error as BleHandshakeError { return error.reason } catch { return "other" }
    }

    private func payload(_ frame: Data?) -> Data { Data(frame!.dropFirst(4)) }

    func testTrustedDevicesAuthenticateBothWaysAndExchangeSealedMessages() throws {
        let responder = TestResponder(local: phone, trusted: [mac.id: mac.identityKey])
        let initiator = BleInitiatorHandshake(local: mac.identity, trustedKey: { $0 == self.phone.id ? self.phone.identityKey : nil })
        let answer = try XCTUnwrap(responder.answer(initiator.offer()))
        let result = try initiator.onAnswer(answer)
        XCTAssertEqual(result.peerID, phone.id)
        let phoneCipher = try XCTUnwrap(responder.confirm(result.confirm, macID: mac.id), "the phone accepts the Mac's confirm")
        XCTAssertEqual(phoneCipher.open(payload(result.cipher.seal(["t": "ping", "n": 3])))?["n"] as? Int, 3)
        XCTAssertEqual(result.cipher.open(payload(phoneCipher.seal(["t": "ready"])))?["t"] as? String, "ready")
    }

    func testTheMacRefusesAPhoneItDoesNotTrustOrThatPresentsAnotherKey() throws {
        let responder = TestResponder(local: phone, trusted: [mac.id: mac.identityKey])
        let untrusting = BleInitiatorHandshake(local: mac.identity, trustedKey: { _ in nil })
        XCTAssertEqual(reason { _ = try untrusting.onAnswer(responder.answer(untrusting.offer())!) }, "not_trusted")

        let wrongPin = BleInitiatorHandshake(local: mac.identity, trustedKey: { _ in self.stranger.identityKey })
        XCTAssertEqual(reason { _ = try wrongPin.onAnswer(responder.answer(wrongPin.offer())!) }, "identity_mismatch")
    }

    func testAPinnedKeyWithAForeignSignatureOrASwappedEphemeralIsRefused() throws {
        let trusts: (String) -> String? = { $0 == self.phone.id ? self.phone.identityKey : nil }
        let forger = TestResponder(local: phone, trusted: [mac.id: mac.identityKey])
        forger.signer = stranger.identity.sign // claims the phone's pinned key, signs with another
        let initiator = BleInitiatorHandshake(local: mac.identity, trustedKey: trusts)
        XCTAssertEqual(reason { _ = try initiator.onAnswer(forger.answer(initiator.offer())!) }, "bad_signature")

        let honest = TestResponder(local: phone, trusted: [mac.id: mac.identityKey])
        let second = BleInitiatorHandshake(local: mac.identity, trustedKey: trusts)
        var answer = try XCTUnwrap(honest.answer(second.offer()))
        answer["publicKey"] = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        XCTAssertEqual(reason { _ = try second.onAnswer(answer) }, "bad_proof")
        answer["linkId"] = UUID().uuidString.lowercased()
        XCTAssertEqual(reason { _ = try second.onAnswer(answer) }, "bad_answer")
    }

    func testAnUnavailableIdentityPresentsNothing() throws {
        let responder = TestResponder(local: phone, trusted: [mac.id: mac.identityKey])
        let locked = BleIdentity(deviceID: mac.id, identityKey: { nil }, sign: { _ in nil })
        let initiator = BleInitiatorHandshake(local: locked, trustedKey: { _ in self.phone.identityKey })
        XCTAssertEqual(reason { _ = try initiator.onAnswer(responder.answer(initiator.offer())!) }, "identity_unavailable")
    }

    func testReplayedReorderedTamperedAndReflectedFramesAreRejected() throws {
        let key = Data((1...32).map { UInt8($0) })
        let mac = BleLinkCipher.forInitiator(key: key, linkID: "l")
        let phone = BleLinkCipher.forResponder(key: key, linkID: "l")
        let first = payload(mac.seal(["t": "ping", "n": 1]))
        let second = payload(mac.seal(["t": "ping", "n": 2]))
        XCTAssertNil(phone.open(second), "reordered")
        XCTAssertNotNil(phone.open(first))
        XCTAssertNil(phone.open(first), "replayed")
        var tampered = second
        tampered[tampered.count - 1] ^= 1
        XCTAssertNil(phone.open(tampered), "tampered")
        XCTAssertNotNil(phone.open(second))
        XCTAssertNil(phone.open(payload(phone.seal(["t": "pong"]))), "reflected")
        XCTAssertNil(BleLinkCipher.forResponder(key: key, linkID: "other").open(payload(mac.seal(["t": "ping"]))), "another link")
    }

    /// The same values are asserted in android BleTransportTest: computed by an independent
    /// implementation of the production derivation (HKDF-SHA256 + AES-GCM, fixed nonce).
    func testCrossPlatformVectors() throws {
        let key = Data((1...32).map { UInt8($0) })
        let link = "11111111-2222-4333-8444-555555555555"
        let hex = { (d: Data) in d.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(ChannelSecurity.deriveChannelKey(pairingKey: key, sessionId: link, purpose: "ble", direction: "i2r")),
                       "2959558b52e31ba7f411bd1730d5fb06987c5243be0d5012a730d633b4b3565f")
        XCTAssertEqual(hex(ChannelSecurity.deriveChannelKey(pairingKey: key, sessionId: link, purpose: "ble", direction: "r2i")),
                       "af4d45f54eb93657480b660b8157b3054133f3aeb60bc66044306ead72792bf1")
        // The phone's first sealed frame ({"t":"ready"}, sequence 0, fixed nonce) opens on the Mac.
        let sealed = Data(hexString: "01000102030405060708090a0bb4e272c12bb6fc82014e0b3b2e6b9c56a3489888734685ba967a9d1bfcb32a607029ea3449")
        XCTAssertEqual(BleLinkCipher.forInitiator(key: key, linkID: link).open(sealed)?["t"] as? String, "ready")
        XCTAssertEqual(BleWire.transcript(linkID: "l", initiatorID: "a", responderID: "b", initiatorEph: "x", responderEph: "y"),
                       Data("bridgey-ble-auth-v1\u{0}l\u{0}a\u{0}b\u{0}x\u{0}y".utf8))
        XCTAssertEqual(BleWire.serviceUUID, "8f700001-bbf7-48b7-b961-96ea99d3934c")
    }

    func testFramesAreReassembledAndLimitsEnforced() throws {
        var decoder = BleFrameDecoder()
        decoder.maxFrame = BleWire.maxFrame
        let stream = BleWire.frame(Data(repeating: 1, count: 700))! + BleWire.frame(Data([2, 2, 2]))!
        var frames: [Data] = []
        var offset = 0
        while offset < stream.count {
            frames += try decoder.push(stream.subdata(in: offset..<min(stream.count, offset + 512)))
            offset += 512
        }
        XCTAssertEqual(frames, [Data(repeating: 1, count: 700), Data([2, 2, 2])])
        XCTAssertEqual(BleWire.chunkSize(maximumWrite: 514), 512) // never above the attribute limit
        XCTAssertEqual(BleWire.chunkSize(maximumWrite: 3), 20)
        var early = BleFrameDecoder()
        XCTAssertThrowsError(try early.push(BleWire.frame(Data(count: BleWire.maxHandshakeFrame + 1))!))
        var empty = BleFrameDecoder()
        XCTAssertThrowsError(try empty.push(Data([0, 0, 0, 0])))
        XCTAssertNil(BleWire.frame(Data(count: BleWire.maxFrame + 1)))
    }

    func testTheLinkAllowlistIsTheControlPlaneOnly() {
        // Security v2 / BLE control plane: small control messages only - never KVM input, files or video.
        XCTAssertEqual(BleWire.macAcceptedMessageKinds,
                       ["media.remote.state", "media.remote.action.ack", "notifications.post", "notifications.remove",
                       "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected", "battery.update",
                       "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
                       "find.start", "find.stop", "find.started", "find.stopped", "attention.state", "phone.page", "phone.changed", "sms.sent",
                        "calls.started", "calls.confirmation_required", "calls.rejected", "features.link", "net.hotspot", "link.mode"])
        XCTAssertNotNil(BleWire.parseAppMessage(["t": "msg", "kind": "media.remote.state", "p": "{}"],
                                                accepted: BleWire.macAcceptedMessageKinds))
        for kind in ["input.offer", "video.offer", "files.offer", "files.chunk", "ping.request", "notifications.action", "calls.request"] {
            let message: [String: Any] = ["t": "msg", "kind": kind, "p": "{}"]
            XCTAssertNil(BleWire.parseAppMessage(message, accepted: BleWire.macAcceptedMessageKinds), kind)
        }
    }

    func testTheTransportIsOffByDefaultUntilTheUserTurnsItOn() {
        let defaults = UserDefaults(suiteName: "BleTransportTests-\(UUID().uuidString)")!
        XCTAssertFalse(TelunSettings.bleTransportEnabled(in: defaults), "setup guide 2026-12-25: the user turns Bluetooth on")
        defaults.set(true, forKey: TelunSettings.bleTransportKey)
        XCTAssertTrue(TelunSettings.bleTransportEnabled(in: defaults))
        defaults.set(false, forKey: TelunSettings.bleTransportKey)
        XCTAssertFalse(TelunSettings.bleTransportEnabled(in: defaults))
        defaults.set(true, forKey: TelunSettings.bleTransportKey)
        XCTAssertTrue(TelunSettings.bleTransportEnabled(in: defaults))
        XCTAssertEqual(TelunSettings.bleTransportKey, "settings.transport.ble.enabled")
    }
}

private extension Data {
    init(hexString: String) {
        var bytes: [UInt8] = []
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            bytes.append(UInt8(hexString[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }
}
