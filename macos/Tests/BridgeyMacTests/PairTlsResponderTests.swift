import CryptoKit
import XCTest
@testable import BridgeyMac

/// TLS step 4: the Mac side of pair-v1 (QrPairingResponder's TLS path) against a phone built only from PairTls, so every message is
/// the real protocol. The offer, timers and trust rules are the QR v1 ones; only the messages and the pin moment differ.
final class PairTlsResponderTests: XCTestCase {
    private let macID = "ff185f1a-3937-46c7-af02-a48265daecbf"
    private let phoneID = "25b15cab-0000-4000-8000-000000000001"
    private let macKey = P256.Signing.PrivateKey()
    private let phoneKey = P256.Signing.PrivateKey()
    private var pins: [String: QrPinnedDevice] = [:]
    private var clock: TimeInterval = 1_000
    private let connectionObject = NSObject(), otherObject = NSObject()
    private var connection: ObjectIdentifier { ObjectIdentifier(connectionObject) }
    private var other: ObjectIdentifier { ObjectIdentifier(otherObject) }
    private let exporter = Data((0..<32).map { UInt8($0) })
    private let macLeaf = P256.Signing.PrivateKey().publicKey.x963Representation
    private let phoneLeaf = P256.Signing.PrivateKey().publicKey.x963Representation

    private func responder(localDeviceID: String? = nil) -> QrPairingResponder {
        QrPairingResponder(
            localDeviceID: localDeviceID ?? macID, localName: { "Test Mac" },
            identityKey: { [macKey] in macKey.publicKey.x963Representation },
            sign: { [macKey] in try? macKey.signature(for: $0).derRepresentation },
            pinnedDevice: { [unowned self] id in self.pins.values.first { QrPairingResponder.sameUUID($0.deviceID, id) } },
            isRepairable: { _ in true },
            now: { [unowned self] in self.clock })
    }

    /// The QR the Mac shows, read like the phone does.
    private func qr(_ mac: QrPairingResponder) throws -> QrPairingV1.Payload {
        let uri = try XCTUnwrap(mac.start(mode: .new))
        guard case let .payload(payload) = QrPairingV1.scan(uri) else { XCTFail("not a pairing code"); throw XCTSkip() }
        return payload
    }

    private func inputs(_ qr: QrPairingV1.Payload, nonce: Data) -> PairTls.Inputs {
        PairTls.Inputs(ps: qr.secret, pid: qr.pid, nonce: nonce, exporter: exporter, offererID: macID, scannerID: phoneID,
                       offererIdentityKey: macKey.publicKey.x963Representation, scannerIdentityKey: phoneKey.publicKey.x963Representation,
                       offererLeaf: macLeaf, scannerLeaf: phoneLeaf)
    }

    private func bind(_ mac: QrPairingResponder, _ qr: QrPairingV1.Payload, binder: Data? = nil, from token: ObjectIdentifier? = nil) -> QrPairingResponder.TlsReply {
        let nonce = Data(repeating: 7, count: 32)
        return mac.receiveTlsBind(pid: qr.pid, nonce: nonce, scannerID: phoneID, scannerKey: phoneKey.publicKey.x963Representation, scannerName: "Pixel",
                                  binder: binder ?? PairTls.binder(inputs(qr, nonce: nonce)), exporter: exporter, offererLeaf: macLeaf,
                                  scannerLeaf: phoneLeaf, from: token ?? connection)
    }

    /// The phone's side up to the Mac's prompt; returns the transcript the phone computed.
    private func untilPrompt(_ mac: QrPairingResponder, _ qr: QrPairingV1.Payload) throws -> Data {
        guard case let .send(.offerer(id, key, name, signature)) = bind(mac, qr) else { XCTFail("no pair.offerer"); throw XCTSkip() }
        // The phone's checks (§4 row 2): mfp, mid, the signature over its own transcript.
        XCTAssertEqual(Data(SHA256.hash(data: key)), qr.macFingerprint)
        XCTAssertEqual(id, macID)
        XCTAssertEqual(name, "Test Mac")
        let input = inputs(qr, nonce: Data(repeating: 7, count: 32))
        let t = PairTls.transcript(input, binder: PairTls.binder(input))
        XCTAssertTrue(PairTls.verify(publicKey: key, message: PairTls.context(.offerer, transcript: t), signature: signature))
        let sig = try phoneKey.signature(for: PairTls.context(.scanner, transcript: t)).derRepresentation
        XCTAssertEqual(mac.receiveTlsScanner(signature: sig, from: connection), .wait)
        return t
    }

    func testAFullPairingWritesThePinAtAcceptAndCompletesOnAValidDone() throws {
        let mac = responder()
        let qr = try qr(mac)
        let t = try untilPrompt(mac, qr)
        guard case let .confirm(prompt) = mac.phase else { return XCTFail("no prompt: \(mac.phase)") }
        XCTAssertEqual(prompt.kind, .newPairing)
        XCTAssertEqual(prompt.name, "Pixel")
        let kDone = PairTls.doneKey(ps: qr.secret, exporter: exporter)
        XCTAssertEqual(String(format: "%06u", prompt.checkCode), PairTls.code(doneKey: kDone, transcript: t), "both screens show the same code")
        let (token, write) = try XCTUnwrap(mac.acceptTls())
        XCTAssertEqual(token, connection)
        XCTAssertEqual(write.deviceID, phoneID)
        XCTAssertEqual(write.expected, .absent)
        guard case let .send(.accept(macO)) = mac.tlsPinWritten(.created(deviceID: phoneID)) else { return XCTFail("no pair.accept") }
        XCTAssertEqual(macO, PairTls.offererMac(doneKey: kDone, transcript: t), "the phone can verify it")
        let done = mac.receiveTlsDone(mac: PairTls.scannerMac(doneKey: kDone, transcript: t), from: connection)
        XCTAssertEqual(done.reply, .close(nil))
        XCTAssertNil(done.rollback)
        XCTAssertEqual(mac.phase, .paired(name: "Pixel"))
    }

    func testAWrongBinderClosesOnlyThatConnectionAndTheOfferSurvives() throws {
        let mac = responder()
        let qr = try qr(mac)
        for _ in 0..<(QrPairingResponder.maxBadBinders + 2) {
            XCTAssertEqual(bind(mac, qr, binder: Data(repeating: 0, count: 32), from: other), .close(nil), "nothing is disclosed")
        }
        guard case .showing = mac.phase else { return XCTFail("the offer must survive: \(mac.phase)") }
        _ = try untilPrompt(mac, qr)
    }

    func testASecondBindWhileLockedIsBusyAndAMissingDoneRollsTheAcceptedPinBack() throws {
        let mac = responder()
        let qr = try qr(mac)
        _ = try untilPrompt(mac, qr)
        XCTAssertEqual(bind(mac, qr, from: other), .close("busy"))
        _ = try XCTUnwrap(mac.acceptTls())
        guard case .send(.accept) = mac.tlsPinWritten(.created(deviceID: phoneID)) else { return XCTFail("no pair.accept") }
        clock += QrPairingResponder.tlsDoneTimeout + 1
        let tick = try XCTUnwrap(mac.tlsTick())
        XCTAssertEqual(tick.rollback, phoneID, "the pin written at Accept is removed again")
        guard case .ended(.timedOut) = mac.phase else { return XCTFail("\(mac.phase)") }
    }

    func testAnInvalidDoneOrAClosedConnectionAfterAcceptRollsBack() throws {
        for closeInstead in [false, true] {
            let mac = responder()
            let qr = try qr(mac)
            _ = try untilPrompt(mac, qr)
            _ = try XCTUnwrap(mac.acceptTls())
            _ = mac.tlsPinWritten(.created(deviceID: phoneID))
            let rollback = closeInstead ? mac.tlsSessionEnded(connection) : mac.receiveTlsDone(mac: Data(repeating: 1, count: 32), from: connection).rollback
            XCTAssertEqual(rollback, phoneID)
        }
    }

    func testAForgedScannerSignatureOrAnotherSignerFails() throws {
        let mac = responder()
        let qr = try qr(mac)
        _ = bind(mac, qr)
        let forged = try P256.Signing.PrivateKey().signature(for: Data("x".utf8)).derRepresentation
        XCTAssertEqual(mac.receiveTlsScanner(signature: forged, from: connection), .close("failed"))
        guard case .ended(.failed) = mac.phase else { return XCTFail("\(mac.phase)") }
    }

    func testDeclineEndsWithoutAPinAndAnExpiredOfferRefuses() throws {
        let mac = responder()
        let qr = try qr(mac)
        _ = try untilPrompt(mac, qr)
        XCTAssertEqual(mac.declineTls()?.reply, .close("declined"))
        XCTAssertNil(mac.acceptTls())
        let late = responder()
        let qr2 = try self.qr(late)
        clock += QrPairingResponder.offerLifetime + 1
        XCTAssertEqual(bind(late, qr2), .close("expired"))
    }

    func testModeNewNeverReplacesAnotherKeyOfAPinnedPhone() throws {
        pins[phoneID] = QrPinnedDevice(deviceID: phoneID, name: "Old", identityKey: P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString())
        let mac = responder()
        let qr = try qr(mac)
        guard case .send(.offerer) = bind(mac, qr) else { return XCTFail("no pair.offerer") }
        let input = inputs(qr, nonce: Data(repeating: 7, count: 32))
        let sig = try phoneKey.signature(for: PairTls.context(.scanner, transcript: PairTls.transcript(input, binder: PairTls.binder(input)))).derRepresentation
        XCTAssertEqual(mac.receiveTlsScanner(signature: sig, from: connection), .close("failed"))
        guard case .ended(.alreadyPaired(name: "Old", repairable: true)) = mac.phase else { return XCTFail("\(mac.phase)") }
    }
    /// PV1-1: Cancel, window closed, New Code, sleep or screen lock while the Mac waits for `pair.done` after Accept must close the
    /// pairing connection and remove the pin written at Accept; before Accept nothing was written, so nothing is rolled back.
    func testInvalidationAfterAcceptClosesTheConnectionAndRollsThePinBack() throws {
        let cases: [(QrPairingResponder.Invalidation, String)] = [(.cancelled, "declined"), (.sleep, "failed"), (.screenLocked, "failed"),
                                                                  (.identityChanged, "failed")]
        for (reason, rejectReason) in cases {
            let mac = responder()
            let qr = try qr(mac)
            _ = try untilPrompt(mac, qr)
            _ = try XCTUnwrap(mac.acceptTls())
            _ = mac.tlsPinWritten(.created(deviceID: phoneID))
            let result = try XCTUnwrap(mac.invalidate(reason), "\(reason)")
            XCTAssertNil(result.reply, "\(reason): no V1 session")
            XCTAssertEqual(result.tls, .init(token: connection, reply: .close(rejectReason), rollback: phoneID), "\(reason)")
            XCTAssertNil(mac.lockedTlsSession, "\(reason)")
            XCTAssertNil(mac.tlsSessionEnded(connection), "\(reason): the close that follows rolls back nothing twice")
            XCTAssertNil(mac.tlsTick(), "\(reason): no later timeout either")
            XCTAssertEqual(mac.phase, .ended(reason == .cancelled ? .cancelled : reason == .sleep ? .sleep
                                             : reason == .screenLocked ? .screenLocked : .identityChanged), "\(reason)")
        }
    }

    func testInvalidationBeforeAcceptOrAfterARefreshClosesWithoutRollback() throws {
        let prompt = responder()
        _ = try untilPrompt(prompt, try qr(prompt))
        XCTAssertEqual(prompt.invalidate(.cancelled)?.tls, .init(token: connection, reply: .close("declined"), rollback: nil))

        let refreshed = responder()
        _ = try untilPrompt(refreshed, try qr(refreshed))
        _ = try XCTUnwrap(refreshed.acceptTls())
        _ = refreshed.tlsPinWritten(.refreshed(deviceID: phoneID))
        XCTAssertEqual(refreshed.invalidate(.sleep)?.tls, .init(token: connection, reply: .close("failed"), rollback: nil),
                       "a refresh changed nothing, so nothing is removed")
    }

    /// Forget of the repair target while it waits for `pair.done`: the Forget itself removes the pin, so no second Forget is asked for.
    func testForgettingTheRepairTargetAfterAcceptClosesWithoutASecondForget() throws {
        let oldKey = P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString()
        pins[phoneID] = QrPinnedDevice(deviceID: phoneID, name: "Pixel", identityKey: oldKey)
        let mac = responder()
        let uri = try XCTUnwrap(mac.start(mode: .repair(target: phoneID, storedName: "Pixel", pinnedKey: oldKey)))
        guard case let .payload(qr) = QrPairingV1.scan(uri) else { return XCTFail("not a pairing code") }
        _ = try untilPrompt(mac, qr)
        _ = try XCTUnwrap(mac.acceptTls())
        _ = mac.tlsPinWritten(.replaced(deviceID: phoneID))
        XCTAssertEqual(mac.deviceForgotten(phoneID.uppercased())?.tls, .init(token: connection, reply: .close("failed"), rollback: nil))
        XCTAssertEqual(mac.phase, .ended(.targetForgotten))
    }

    func testResetAlsoDropsALockedTlsPairing() throws {
        let mac = responder()
        _ = try untilPrompt(mac, try qr(mac))
        mac.reset()
        XCTAssertNil(mac.lockedTlsSession)
        XCTAssertNil(mac.deadline)
    }
    /// PV1-2: before pair.scanner the phone may wait for its user to confirm a replacement, so the Mac gives it the user's time.
    func testTheMacWaitsForPairScannerAsLongAsForAUser() throws {
        let mac = responder()
        let qr = try qr(mac)
        guard case .send(.offerer) = bind(mac, qr) else { return XCTFail("no pair.offerer") }
        clock += QrPairingResponder.stepTimeout + 1
        XCTAssertNil(mac.tlsTick(), "a step's 15 s are not enough for a user")
        clock += QrPairingResponder.userTimeout - QrPairingResponder.stepTimeout
        let tick = try XCTUnwrap(mac.tlsTick())
        XCTAssertNil(tick.rollback, "nothing was written before Accept")
        guard case .ended(.timedOut) = mac.phase else { return XCTFail("\(mac.phase)") }
    }
    /// PV1-5: a Mac whose stored deviceId is uppercase still signs the lowercase idO the phone derives from `mid`; an idS that is not
    /// lowercase UUID text is refused before anything is signed.
    func testDeviceIdsEnterTheTranscriptInCanonicalLowercase() throws {
        let mac = responder(localDeviceID: macID.uppercased())
        let qr = try qr(mac)
        _ = try untilPrompt(mac, qr)   // the phone's own transcript (lowercase idO) verifies the Mac's signature
        guard case .confirm = mac.phase else { return XCTFail("\(mac.phase)") }

        let strict = responder()
        let qr2 = try self.qr(strict)
        let nonce = Data(repeating: 7, count: 32)
        var input = inputs(qr2, nonce: nonce)
        input = PairTls.Inputs(ps: input.ps, pid: input.pid, nonce: nonce, exporter: exporter, offererID: macID, scannerID: phoneID.uppercased(),
                               offererIdentityKey: input.offererIdentityKey, scannerIdentityKey: input.scannerIdentityKey,
                               offererLeaf: macLeaf, scannerLeaf: phoneLeaf)
        let reply = strict.receiveTlsBind(pid: qr2.pid, nonce: nonce, scannerID: phoneID.uppercased(), scannerKey: phoneKey.publicKey.x963Representation,
                                          scannerName: "Pixel", binder: PairTls.binder(input), exporter: exporter, offererLeaf: macLeaf,
                                          scannerLeaf: phoneLeaf, from: connection)
        XCTAssertEqual(reply, .close("failed"))
        XCTAssertNil(strict.lockedTlsSession)
    }
}
