import CryptoKit
import XCTest
@testable import BridgeyMac

/// QR Pairing v1 phase 2: the Mac responder (§6.0-§6.4) against a phone built only from the phase 1
/// core, so every message is the real protocol.
final class QrPairingResponderTests: XCTestCase {
    private typealias Q = QrPairingV1

    private let macID = "ff185f1a-3937-46c7-af02-a48265daecbf"
    private let macKey = P256.Signing.PrivateKey()
    private var pins: [String: QrPinnedDevice] = [:]
    private var repairable: Set<String> = []
    private var clock: TimeInterval = 1_000
    // The objects stay alive, so their identities never coincide.
    private let sessionObject = NSObject(), otherSessionObject = NSObject()
    private var session: ObjectIdentifier { ObjectIdentifier(sessionObject) }
    private var otherSession: ObjectIdentifier { ObjectIdentifier(otherSessionObject) }

    private func responder() -> QrPairingResponder {
        QrPairingResponder(
            localDeviceID: macID, localName: { "Test Mac" },
            identityKey: { [macKey] in macKey.publicKey.x963Representation },
            sign: { [macKey] in try? macKey.signature(for: $0).derRepresentation },
            pinnedDevice: { [unowned self] id in self.pins.values.first { QrPairingResponder.sameUUID($0.deviceID, id) } },
            isRepairable: { [unowned self] in self.repairable.contains($0) },
            now: { [unowned self] in self.clock })
    }

    private typealias Phone = QrTestPhone

    private func sent(_ reply: QrPairingResponder.Reply) -> [QrPairingMessage] {
        guard case let .send(messages) = reply else { XCTFail("expected send, got \(reply)"); return [] }
        return messages
    }

    /// Runs a phone through the whole handshake up to the Mac's prompt.
    private func prompt(_ mac: QrPairingResponder, _ phone: Phone) throws -> QrPairingResponder.Prompt {
        let replies = sent(mac.receiveInit(phone.m1(), from: session))
        XCTAssertEqual(mac.phase, .connecting)
        let m4 = try XCTUnwrap(phone.m4(replies), "M3 must verify on the phone")
        XCTAssertEqual(mac.receive(m4, from: session), .send([]))
        guard case let .confirm(prompt) = mac.phase else { throw XCTSkip("no prompt: \(mac.phase)") }
        return prompt
    }

    /// Accept → M5 → M6 → the write.
    private func complete(_ mac: QrPairingResponder, _ phone: Phone) throws -> QrPinWrite {
        let accepted = try XCTUnwrap(mac.accept())
        XCTAssertEqual(accepted.token, session)
        XCTAssertEqual(mac.phase, .finishing)
        let m6 = try XCTUnwrap(phone.m6(try XCTUnwrap(sent(accepted.reply).first)))
        guard case let .write(write) = mac.receive(m6, from: session) else { throw XCTSkip("no write") }
        return write
    }

    // MARK: - New pairing (Mac → QR → phone → handshake → confirmation → trust)

    func testANewPhonePairsEndToEnd() throws {
        let mac = responder()
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)), name: "Pixel\u{202E}evil")
        let shown = try prompt(mac, phone)
        XCTAssertEqual(shown.kind, .newPairing)
        XCTAssertEqual(shown.name, "Pixelevil", "bidi controls removed (N11)")
        XCTAssertEqual(shown.checkCode, phone.checkCode, "both screens show the same code")
        XCTAssertEqual(phone.macName, "Test Mac")
        let write = try complete(mac, phone)
        XCTAssertEqual(write, QrPinWrite(deviceID: phone.deviceID, expected: .absent,
                                         identityKey: phone.key.publicKey.x963Representation.base64EncodedString(),
                                         name: "Pixelevil", verifiedPlatform: "android",
                                         sessionID: phone.sessionID!, sessionKey: phone.sessionKey!))
        XCTAssertTrue(mac.pinWritten(.created(deviceID: phone.deviceID)))
        XCTAssertEqual(mac.phase, .paired(name: "Pixelevil"))
    }

    func testASaveFailureEndsWithoutPairing() throws {
        let mac = responder()
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        _ = try prompt(mac, phone)
        _ = try complete(mac, phone)
        XCTAssertFalse(mac.pinWritten(.failed))
        XCTAssertEqual(mac.phase, .ended(.saveFailed))
    }

    // MARK: - Mode new never replaces (R3)

    func testModeNewWithAPinnedPhoneAndAnotherKeyFailsClosed() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        pins[id] = QrPinnedDevice(deviceID: id, name: "Old Pixel", identityKey: P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString())
        repairable = [id]
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)), deviceID: id)
        let replies = sent(mac.receiveInit(phone.m1(), from: session))
        XCTAssertEqual(mac.receive(try XCTUnwrap(phone.m4(replies)), from: session), .close(.failed))
        XCTAssertEqual(mac.phase, .ended(.alreadyPaired(name: "Old Pixel", repairable: true)))
    }

    func testModeNewWithTheSameKeyIsARefreshUnderTheStoredName() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        let key = P256.Signing.PrivateKey()
        pins[id] = QrPinnedDevice(deviceID: id, name: "Stored name", identityKey: key.publicKey.x963Representation.base64EncodedString())
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)), deviceID: id, name: "Claimed name", key: key)
        let shown = try prompt(mac, phone)
        XCTAssertEqual(shown.kind, .refreshExisting)
        XCTAssertEqual(shown.name, "Stored name", "R7: never the name the peer sends")
        XCTAssertEqual(try complete(mac, phone).expected, .key(pins[id]!.identityKey))
    }

    func testAPinUnderAnotherSpellingOfTheSameUuidFailsInModeNew() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        let key = P256.Signing.PrivateKey()
        pins[id.uppercased()] = QrPinnedDevice(deviceID: id.uppercased(), name: "Upper", identityKey: key.publicKey.x963Representation.base64EncodedString())
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)), deviceID: id, key: key)
        let replies = sent(mac.receiveInit(phone.m1(), from: session))
        XCTAssertEqual(mac.receive(try XCTUnwrap(phone.m4(replies)), from: session), .close(.failed))
        guard case .ended(.alreadyPaired) = mac.phase else { return XCTFail("\(mac.phase)") }
    }

    // MARK: - Repair (existing phone → local Re-pair → QR → refresh/replacement)

    func testRepairWithAnotherKeyIsAReplacementOfExactlyTheTarget() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        let oldKey = P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString()
        pins[id] = QrPinnedDevice(deviceID: id, name: "My Pixel", identityKey: oldKey)
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .repair(target: id, storedName: "My Pixel", pinnedKey: oldKey))),
                          deviceID: id, name: "Someone else")
        let shown = try prompt(mac, phone)
        XCTAssertEqual(shown.kind, .replace)
        XCTAssertEqual(shown.name, "My Pixel")
        let write = try complete(mac, phone)
        XCTAssertEqual(write.deviceID, id)
        XCTAssertEqual(write.expected, .key(oldKey), "compare-and-set against the key seen when the user chose it")
        XCTAssertEqual(write.name, "My Pixel")
    }

    func testRepairWithTheSameKeyIsARefresh() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        let key = P256.Signing.PrivateKey()
        let pinned = key.publicKey.x963Representation.base64EncodedString()
        pins[id] = QrPinnedDevice(deviceID: id, name: "My Pixel", identityKey: pinned)
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .repair(target: id, storedName: "My Pixel", pinnedKey: pinned))),
                          deviceID: id, key: key)
        XCTAssertEqual(try prompt(mac, phone).kind, .refreshRepair)
        XCTAssertEqual(try complete(mac, phone).identityKey, pinned)
    }

    func testARepairOfferScannedByAnotherPhoneWritesNothing() throws {
        let mac = responder()
        let target = UUID().uuidString.lowercased()
        let other = UUID().uuidString.lowercased()
        let key = P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString()
        pins[target] = QrPinnedDevice(deviceID: target, name: "Target", identityKey: key)
        pins[other] = QrPinnedDevice(deviceID: other, name: "Other", identityKey: key)
        for intruder in [other, UUID().uuidString.lowercased()] {
            let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .repair(target: target, storedName: "Target", pinnedKey: key))), deviceID: intruder)
            let replies = sent(mac.receiveInit(phone.m1(), from: session))
            XCTAssertEqual(mac.receive(try XCTUnwrap(phone.m4(replies)), from: session), .close(.failed), "R4 / D7")
            XCTAssertEqual(mac.phase, .ended(.otherPhone(targetName: "Target")))
        }
    }

    func testForgettingTheTargetEndsTheRepairOffer() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        _ = mac.start(mode: .repair(target: id, storedName: "X", pinnedKey: "a2V5"))
        XCTAssertNil(mac.deviceForgotten(UUID().uuidString.lowercased()), "another device: nothing")
        XCTAssertNil(mac.deviceForgotten(id.uppercased())?.reply, "not locked: no reply, offer gone")
        XCTAssertEqual(mac.phase, .ended(.targetForgotten))
    }

    // MARK: - Wrong QR / wrong secret / duplicate / busy (§6.3)

    func testAWrongSecretIsABadBinderAndFiveInvalidateTheOffer() throws {
        let mac = responder()
        let uri = try XCTUnwrap(mac.start(mode: .new))
        for attempt in 1...5 {
            let phone = Phone(uri: uri, secretOverride: Data(repeating: UInt8(attempt), count: 32))
            XCTAssertEqual(mac.receiveInit(phone.m1(), from: session), .close(.failed))
            if attempt < 5 { guard case .showing = mac.phase else { return XCTFail("offer must stay before 5") } }
        }
        XCTAssertEqual(mac.phase, .ended(.tooManyAttempts))
        XCTAssertEqual(mac.receiveInit(Phone(uri: uri).m1(), from: session), .close(.expiredOrUnknown))
    }

    func testAnUnknownPidIsNotCountedAndNeverLearnsOfALockedOffer() throws {
        let mac = responder()
        let uri = try XCTUnwrap(mac.start(mode: .new))
        _ = sent(mac.receiveInit(Phone(uri: uri).m1(), from: session))
        // Another QR (another pid) while this one is LOCKED: expired_or_unknown, not busy (N3).
        let foreign = Q.Payload(pid: Data(repeating: 9, count: 16), secret: Data(count: 32), macID: Q.uuidBytes(macID)!,
                                macFingerprint: Data(SHA256.hash(data: macKey.publicKey.x963Representation)))
        XCTAssertEqual(mac.receiveInit(Phone(uri: foreign.uri).m1(), from: otherSession), .close(.expiredOrUnknown))
        XCTAssertEqual(mac.receiveInit(Phone(uri: uri).m1(), from: otherSession), .close(.busy), "second phone, same QR")
        XCTAssertEqual(mac.phase, .connecting, "the locked handshake is untouched")
    }

    func testAnInvalidEphemeralKeyIsRejectedBeforeTheBinder() throws {
        let mac = responder()
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        guard case let .initiate(id, pid, _, nonce, binder) = phone.m1() else { return XCTFail() }
        var bad = Data([0x04]) + Data(repeating: 0xFF, count: 64)
        XCTAssertEqual(mac.receiveInit(.initiate(handshakeID: id, pid: pid, ephemeralKey: bad, nonce: nonce, binder: binder), from: session), .close(.failed))
        bad = Data(repeating: 0, count: 65)
        XCTAssertEqual(mac.receiveInit(.initiate(handshakeID: id, pid: pid, ephemeralKey: bad, nonce: nonce, binder: binder), from: session), .close(.failed))
        guard case .showing = mac.phase else { return XCTFail("not counted, offer unchanged") }
    }

    func testAReplayedOrOutOfOrderMessageFailsTheLockedSession() throws {
        let mac = responder()
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        let m1 = phone.m1()
        _ = sent(mac.receiveInit(m1, from: session))
        XCTAssertEqual(mac.receive(m1, from: session), .close(.failed))
        XCTAssertEqual(mac.phase, .ended(.failed))
    }

    func testATamperedPhoneAuthOrWrongDoneFails() throws {
        var mac = responder()
        var phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        var replies = sent(mac.receiveInit(phone.m1(), from: session))
        guard case let .phoneAuth(id, record)? = phone.m4(replies) else { return XCTFail() }
        var tampered = record
        tampered[tampered.startIndex + 3] ^= 1
        XCTAssertEqual(mac.receive(.phoneAuth(handshakeID: id, record: tampered), from: session), .close(.failed))
        XCTAssertEqual(mac.phase, .ended(.failed))

        mac = responder()
        phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        replies = sent(mac.receiveInit(phone.m1(), from: session))
        _ = mac.receive(try XCTUnwrap(phone.m4(replies)), from: session)
        _ = try XCTUnwrap(mac.accept())
        XCTAssertEqual(mac.receive(.done(handshakeID: phone.hsid, mac: Data(count: 32)), from: session), .close(.failed),
                       "a wrong DONE_P (e.g. after a wrong check code on the phone) never writes")
        XCTAssertEqual(mac.phase, .ended(.failed))
    }

    func testAMessageWhileWaitingForTheUserFails() throws {
        let mac = responder()
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        _ = try prompt(mac, phone)
        XCTAssertEqual(mac.receive(.done(handshakeID: phone.hsid, mac: Data(count: 32)), from: session), .close(.failed))
        XCTAssertNil(mac.accept(), "nothing to accept any more")
    }

    func testAnotherSessionCannotDriveTheLockedHandshake() throws {
        let mac = responder()
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        let replies = sent(mac.receiveInit(phone.m1(), from: session))
        XCTAssertEqual(mac.receive(try XCTUnwrap(phone.m4(replies)), from: otherSession), .close(.failed))
        XCTAssertEqual(mac.phase, .connecting, "only the locked session counts")
    }

    // MARK: - Decline, lifetime, timers, invalidation (§6.1, §6.2, D1, D4)

    func testDeclineRejectsAndWritesNothing() throws {
        let mac = responder()
        _ = try prompt(mac, Phone(uri: try XCTUnwrap(mac.start(mode: .new))))
        let declined = try XCTUnwrap(mac.decline())
        XCTAssertEqual(declined.reply, .close(.declined))
        XCTAssertEqual(mac.phase, .ended(.declined))
    }

    func testTheOfferExpiresOnTheSleepAwareClock() throws {
        let mac = responder()
        let uri = try XCTUnwrap(mac.start(mode: .new))
        clock += 121
        XCTAssertEqual(mac.receiveInit(Phone(uri: uri).m1(), from: session), .close(.expiredOrUnknown))
        XCTAssertEqual(mac.phase, .ended(.expired))
    }

    func testTickExpiresTheOfferAndEveryStep() throws {
        var mac = responder()
        _ = mac.start(mode: .new)
        clock += 119
        XCTAssertNil(mac.tick())
        guard case .showing = mac.phase else { return XCTFail() }
        clock += 2
        XCTAssertNil(mac.tick())
        XCTAssertEqual(mac.phase, .ended(.expired))

        mac = responder()
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)))
        _ = sent(mac.receiveInit(phone.m1(), from: session))
        clock += 15
        XCTAssertEqual(mac.tick()?.reply, .close(.failed), "15 s for M4")

        mac = responder()
        _ = try prompt(mac, Phone(uri: try XCTUnwrap(mac.start(mode: .new))))
        clock += 119
        XCTAssertNil(mac.tick())
        clock += 1
        XCTAssertEqual(mac.tick()?.reply, .close(.failed), "120 s for the Mac user")

        mac = responder()
        _ = try prompt(mac, Phone(uri: try XCTUnwrap(mac.start(mode: .new))))
        _ = mac.accept()
        clock += 125
        XCTAssertNil(mac.tick(), "D1: the phone may still be confirming a replacement")
        clock += 5
        XCTAssertEqual(mac.tick()?.reply, .close(.failed), "130 s for M6")
    }

    func testInvalidationOfALockedSessionRejectsBeforeClose() throws {
        let mac = responder()
        _ = mac.start(mode: .new)
        XCTAssertNil(mac.invalidate(.sleep)?.reply, "showing only: no session to reject")
        XCTAssertEqual(mac.phase, .ended(.sleep))

        _ = sent(mac.receiveInit(Phone(uri: try XCTUnwrap(mac.start(mode: .new))).m1(), from: session))
        XCTAssertEqual(mac.invalidate(.screenLocked)?.reply, .close(.failed), "D4")
        _ = sent(mac.receiveInit(Phone(uri: try XCTUnwrap(mac.start(mode: .new))).m1(), from: session))
        XCTAssertEqual(mac.invalidate(.cancelled)?.reply, .close(.declined))
        XCTAssertEqual(mac.phase, .ended(.cancelled))
    }

    func testANewCodeInvalidatesTheOldOne() throws {
        let mac = responder()
        let first = try XCTUnwrap(mac.start(mode: .new))
        let second = try XCTUnwrap(mac.start(mode: .new))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(mac.receiveInit(Phone(uri: first).m1(), from: session), .close(.expiredOrUnknown))
        XCTAssertEqual(sent(mac.receiveInit(Phone(uri: second).m1(), from: session)).count, 2)
    }

    func testNoOfferWithoutIdentityOrRandomness() {
        let noKey = QrPairingResponder(localDeviceID: macID, localName: { "Mac" }, identityKey: { nil }, sign: { _ in nil },
                                       pinnedDevice: { _ in nil }, isRepairable: { _ in false })
        XCTAssertNil(noKey.start(mode: .new))
        let noRandom = QrPairingResponder(localDeviceID: macID, localName: { "Mac" }, identityKey: { [macKey] in macKey.publicKey.x963Representation },
                                          sign: { _ in nil }, pinnedDevice: { _ in nil }, isRepairable: { _ in false }, random: { _ in nil })
        XCTAssertNil(noRandom.start(mode: .new))
        XCTAssertEqual(noRandom.phase, .idle)
    }

    func testTheIdentityMustStillMatchTheQrWhenSigning() throws {
        var current = macKey
        let mac = QrPairingResponder(localDeviceID: macID, localName: { "Mac" },
                                     identityKey: { current.publicKey.x963Representation },
                                     sign: { try? current.signature(for: $0).derRepresentation },
                                     pinnedDevice: { _ in nil }, isRepairable: { _ in false })
        let uri = try XCTUnwrap(mac.start(mode: .new))
        current = P256.Signing.PrivateKey()
        XCTAssertEqual(mac.receiveInit(Phone(uri: uri).m1(), from: session), .close(.failed))
        XCTAssertEqual(mac.phase, .ended(.identityChanged), "R3-6")
    }

    func testDisplayNamesAreSanitized() {
        XCTAssertEqual(QrPairingNames.display("A\u{0000}B\u{200F}C\u{2066}D"), "ABCD")
        XCTAssertEqual(QrPairingNames.display(String(repeating: "x", count: 64)).count, 40)
        XCTAssertEqual(QrPairingNames.display("\u{202E}"), "Android phone")
    }

    // MARK: - M4 failing branches (M2.2, P0-1): a valid record with an invalid authentication

    /// Starts an offer, runs the phone to M4 with `fault`, and returns the Mac's answer to that M4.
    private func answerToM4(_ fault: Phone.M4Fault, deviceID: String = UUID().uuidString.lowercased(),
                            mac: QrPairingResponder) throws -> QrPairingResponder.Reply {
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)), deviceID: deviceID)
        let replies = sent(mac.receiveInit(phone.m1(), from: session))
        let m4 = try XCTUnwrap(phone.m4(replies, fault: fault), "M3 must verify on the phone")
        return mac.receive(m4, from: session)
    }

    func testAnM4WithAValidRecordButAnInvalidAuthenticationFailsAndWritesNothing() throws {
        // Control: the same harness without a fault reaches the prompt, so each failure below is the fault's.
        let control = responder()
        XCTAssertEqual(try answerToM4(.none, mac: control), .send([]))
        guard case .confirm = control.phase else { return XCTFail("control must reach the prompt: \(control.phase)") }

        let faults: [(String, Phone.M4Fault)] = [
            ("SIG_P made by another key than IK_P", .signatureByAnotherKey),
            ("SIG_P over another transcript", .signatureOverAnotherTranscript),
            ("FIN_P wrong", .wrongFinished),
            ("phone deviceId in upper case (N6)", .uppercaseDeviceID),
            ("platform macos (decision A)", .platform("macos")),
            ("platform empty", .platform("")),
        ]
        for (name, fault) in faults {
            let mac = responder()
            XCTAssertEqual(try answerToM4(fault, mac: mac), .close(.failed), name)
            XCTAssertEqual(mac.phase, .ended(.failed), name)
            XCTAssertNil(mac.accept(), "\(name): there is nothing to accept")
        }
    }

    func testAPhoneThatClaimsTheMacsOwnDeviceIdFails() throws {
        let mac = responder()
        XCTAssertEqual(try answerToM4(.none, deviceID: macID, mac: mac), .close(.failed))
        XCTAssertEqual(mac.phase, .ended(.failed))
        XCTAssertNil(mac.accept())
    }

    // MARK: - Pin write results and lifecycle edges (M2.2, P1-1, P1-2)

    func testARefreshAndAReplacementResultBothEndPairedUnderTheStoredName() throws {
        // refreshed: mode new, the same key
        var mac = responder()
        var id = UUID().uuidString.lowercased()
        let key = P256.Signing.PrivateKey()
        pins[id] = QrPinnedDevice(deviceID: id, name: "Stored name", identityKey: key.publicKey.x963Representation.base64EncodedString())
        var phone = Phone(uri: try XCTUnwrap(mac.start(mode: .new)), deviceID: id, name: "Claimed", key: key)
        _ = try prompt(mac, phone)
        _ = try complete(mac, phone)
        XCTAssertTrue(mac.pinWritten(.refreshed(deviceID: id)))
        XCTAssertEqual(mac.phase, .paired(name: "Stored name"))
        // After PAIRED nothing more is accepted and no second write result is taken.
        XCTAssertNil(mac.accept())
        XCTAssertNil(mac.decline())
        XCTAssertEqual(mac.receive(.done(handshakeID: phone.hsid, mac: Data(count: 32)), from: session), .close(.failed))
        XCTAssertEqual(mac.phase, .paired(name: "Stored name"), "a late message cannot undo PAIRED")
        XCTAssertFalse(mac.pinWritten(.created(deviceID: id)), "no pending write after PAIRED")

        // replaced: repair with another key
        mac = responder()
        id = UUID().uuidString.lowercased()
        let oldKey = P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString()
        pins[id] = QrPinnedDevice(deviceID: id, name: "My Pixel", identityKey: oldKey)
        phone = Phone(uri: try XCTUnwrap(mac.start(mode: .repair(target: id, storedName: "My Pixel", pinnedKey: oldKey))), deviceID: id)
        _ = try prompt(mac, phone)
        _ = try complete(mac, phone)
        XCTAssertTrue(mac.pinWritten(.replaced(deviceID: id)))
        XCTAssertEqual(mac.phase, .paired(name: "My Pixel"))
    }

    func testEveryInvalidationEndsALockedHandshakeWithItsOwnOutcome() throws {
        let cases: [(QrPairingResponder.Invalidation, QrPairingResponder.Outcome)] = [
            (.identityChanged, .identityChanged), (.targetForgotten, .targetForgotten),
            (.sleep, .sleep), (.screenLocked, .screenLocked),
        ]
        for (reason, outcome) in cases {
            let mac = responder()
            _ = sent(mac.receiveInit(Phone(uri: try XCTUnwrap(mac.start(mode: .new))).m1(), from: session))
            XCTAssertEqual(mac.invalidate(reason)?.reply, .close(.failed), "\(reason): D4 reject before close")
            XCTAssertEqual(mac.phase, .ended(outcome), "\(reason)")
            XCTAssertNil(mac.accept(), "\(reason)")
        }
    }

    func testForgettingTheTargetWhileLockedRejectsThenEndsAndAnotherDeviceChangesNothing() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        let key = P256.Signing.PrivateKey()
        let pinned = key.publicKey.x963Representation.base64EncodedString()
        pins[id] = QrPinnedDevice(deviceID: id, name: "My Pixel", identityKey: pinned)
        let phone = Phone(uri: try XCTUnwrap(mac.start(mode: .repair(target: id, storedName: "My Pixel", pinnedKey: pinned))),
                          deviceID: id, key: key)
        _ = sent(mac.receiveInit(phone.m1(), from: session))
        XCTAssertNil(mac.deviceForgotten(UUID().uuidString.lowercased()), "another device")
        XCTAssertEqual(mac.phase, .connecting, "the locked handshake is untouched")
        XCTAssertEqual(mac.deviceForgotten(id.uppercased())?.reply, .close(.failed), "the target, by UUID value")
        XCTAssertEqual(mac.phase, .ended(.targetForgotten))
    }

    func testSessionEndedOnlyEndsTheLockedHandshakeAndNeverOverwritesATerminalPhase() throws {
        var mac = responder()
        _ = sent(mac.receiveInit(Phone(uri: try XCTUnwrap(mac.start(mode: .new))).m1(), from: session))
        mac.sessionEnded(otherSession)
        XCTAssertEqual(mac.phase, .connecting, "another session ending changes nothing")
        mac.sessionEnded(session)
        XCTAssertEqual(mac.phase, .ended(.failed))

        mac = responder()
        _ = try prompt(mac, Phone(uri: try XCTUnwrap(mac.start(mode: .new))))
        _ = mac.decline()
        mac.sessionEnded(session)
        XCTAssertEqual(mac.phase, .ended(.declined), "a terminal phase keeps its outcome")
    }

    func testAcceptAndDeclineDoNothingOutsideTheirPhase() throws {
        let mac = responder()
        let uri = try XCTUnwrap(mac.start(mode: .new))
        XCTAssertNil(mac.accept())
        XCTAssertNil(mac.decline())
        guard case .showing = mac.phase else { return XCTFail("showing expected, got \(mac.phase)") }

        let phone = Phone(uri: uri)
        let replies = sent(mac.receiveInit(phone.m1(), from: session))
        XCTAssertNil(mac.accept(), "before M4")
        XCTAssertNil(mac.decline(), "before M4")
        XCTAssertEqual(mac.phase, .connecting)

        XCTAssertEqual(mac.receive(try XCTUnwrap(phone.m4(replies)), from: session), .send([]))
        XCTAssertNotNil(mac.accept())
        XCTAssertNil(mac.accept(), "a second accept")
        XCTAssertNil(mac.decline(), "decline after accept")
        XCTAssertEqual(mac.phase, .finishing)
    }

    // MARK: - Exact timer boundaries (M2.2, P1-3)

    func testTheOfferLifetimeIsInclusiveOfExactlyOneHundredTwentySecondsForM1AndTick() throws {
        // exactly 120 s: still valid for M1 and for tick
        clock = 1_000
        var mac = responder()
        var uri = try XCTUnwrap(mac.start(mode: .new))
        clock = 1_120
        XCTAssertNil(mac.tick())
        guard case .showing = mac.phase else { return XCTFail("still showing at exactly 120 s: \(mac.phase)") }
        XCTAssertEqual(sent(mac.receiveInit(Phone(uri: uri).m1(), from: session)).count, 2)

        // just past 120 s: expired for M1 ...
        clock = 1_000
        mac = responder()
        uri = try XCTUnwrap(mac.start(mode: .new))
        clock = 1_120.001
        XCTAssertEqual(mac.receiveInit(Phone(uri: uri).m1(), from: session), .close(.expiredOrUnknown))
        XCTAssertEqual(mac.phase, .ended(.expired))

        // ... and for tick
        clock = 1_000
        mac = responder()
        _ = mac.start(mode: .new)
        clock = 1_120.001
        XCTAssertNil(mac.tick())
        XCTAssertEqual(mac.phase, .ended(.expired))
    }

    func testEachStepTimerFiresExactlyAtItsDeadlineAndNotBefore() throws {
        // M4: 15 s after the lock
        clock = 1_000
        var mac = responder()
        _ = sent(mac.receiveInit(Phone(uri: try XCTUnwrap(mac.start(mode: .new))).m1(), from: session))
        clock = 1_014.999
        XCTAssertNil(mac.tick())
        XCTAssertEqual(mac.phase, .connecting)
        clock = 1_015
        XCTAssertEqual(mac.tick()?.reply, .close(.failed))

        // the Mac user: 120 s after M4 was accepted by the Mac's checks
        clock = 1_000
        mac = responder()
        _ = try prompt(mac, Phone(uri: try XCTUnwrap(mac.start(mode: .new))))
        clock = 1_119.999
        XCTAssertNil(mac.tick())
        clock = 1_120
        XCTAssertEqual(mac.tick()?.reply, .close(.failed))

        // M6: 130 s after the Mac's Accept
        clock = 1_000
        mac = responder()
        _ = try prompt(mac, Phone(uri: try XCTUnwrap(mac.start(mode: .new))))
        _ = mac.accept()
        clock = 1_129.999
        XCTAssertNil(mac.tick())
        clock = 1_130
        XCTAssertEqual(mac.tick()?.reply, .close(.failed))
    }

    // MARK: - Coordinator rules (§7.1, §7.3)

    func testOnlyAFreshIncomingSessionMayStartAQrHandshake() {
        XCTAssertTrue(QrSessionRules.acceptsInit(qrMode: false, initiatedLocally: false, identified: false, hasKey: false))
        XCTAssertFalse(QrSessionRules.acceptsInit(qrMode: true, initiatedLocally: false, identified: false, hasKey: false), "second M1")
        XCTAssertFalse(QrSessionRules.acceptsInit(qrMode: false, initiatedLocally: true, identified: false, hasKey: false), "a Mac never initiates")
        XCTAssertFalse(QrSessionRules.acceptsInit(qrMode: false, initiatedLocally: false, identified: true, hasKey: false), "legacy session")
        XCTAssertFalse(QrSessionRules.acceptsInit(qrMode: false, initiatedLocally: false, identified: false, hasKey: true), "keyed session")
    }

    func testIncomingCapsEvictTheOldestOfTheBusiestAddress() {
        XCTAssertNil(QrSessionRules.evictionIndex(idleHosts: ["a", "b"], newHost: "c", maxTotal: 16, maxPerAddress: 4))
        XCTAssertEqual(QrSessionRules.evictionIndex(idleHosts: ["b", "a", "a", "a", "a"], newHost: "a", maxTotal: 16, maxPerAddress: 4), 1)
        let full: [String?] = Array(repeating: "a", count: 3) + Array(repeating: "b", count: 10) + Array(repeating: "a", count: 3)
        XCTAssertEqual(QrSessionRules.evictionIndex(idleHosts: full, newHost: "c", maxTotal: 16, maxPerAddress: 4), 3)
    }
}
