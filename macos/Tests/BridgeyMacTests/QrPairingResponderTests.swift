import CryptoKit
import XCTest
@testable import BridgeyMac

/// The Mac's QR offer (docs/QR_PAIRING_V1.md §6.0-§6.4: lifetime, invalidation, trust rules R3-R5, R3-6) as pair-v1 drives it since
/// TLS step 5. The phone is built only from PairTls, so every message is the real protocol. PairTlsResponderTests covers the pair-v1
/// steps themselves (pin moment, rollback, idle connections).
final class QrPairingResponderTests: XCTestCase {
    private let macID = "ff185f1a-3937-46c7-af02-a48265daecbf"
    private let macKey = P256.Signing.PrivateKey()
    private var pins: [String: QrPinnedDevice] = [:]
    private var repairable: Set<String> = []
    private var clock: TimeInterval = 1_000
    // The objects stay alive, so their identities never coincide.
    private let connectionObject = NSObject()
    private var connection: ObjectIdentifier { ObjectIdentifier(connectionObject) }
    private let exporter = Data((0..<32).map { UInt8($0) })
    private let macLeaf = P256.Signing.PrivateKey().publicKey.x963Representation
    private let phoneLeaf = P256.Signing.PrivateKey().publicKey.x963Representation

    private func responder(identity: @escaping () -> P256.Signing.PrivateKey? = { nil }) -> QrPairingResponder {
        QrPairingResponder(
            localDeviceID: macID, localName: { "Test Mac" },
            identityKey: { [macKey] in (identity() ?? macKey).publicKey.x963Representation },
            sign: { [macKey] in try? (identity() ?? macKey).signature(for: $0).derRepresentation },
            pinnedDevice: { [unowned self] id in self.pins.values.first { QrPairingResponder.sameUUID($0.deviceID, id) } },
            isRepairable: { [unowned self] in self.repairable.contains($0) },
            now: { [unowned self] in self.clock })
    }

    /// A phone: its id, key and name, and what it sends.
    private struct Phone {
        var id = UUID().uuidString.lowercased()
        var key = P256.Signing.PrivateKey()
        var name = "Pixel"
        var keyText: String { key.publicKey.x963Representation.base64EncodedString() }
    }

    private func payload(_ uri: String) throws -> QrPairingV1.Payload {
        guard case let .payload(payload) = QrPairingV1.scan(uri) else { XCTFail("not a pairing code"); throw XCTSkip() }
        return payload
    }

    private func inputs(_ qr: QrPairingV1.Payload, _ phone: Phone) -> PairTls.Inputs {
        PairTls.Inputs(ps: qr.secret, pid: qr.pid, nonce: Data(repeating: 7, count: 32), exporter: exporter, offererID: macID,
                       scannerID: phone.id, offererIdentityKey: macKey.publicKey.x963Representation,
                       scannerIdentityKey: phone.key.publicKey.x963Representation, offererLeaf: macLeaf, scannerLeaf: phoneLeaf)
    }

    private func bind(_ mac: QrPairingResponder, _ uri: String, _ phone: Phone) throws -> QrPairingResponder.TlsReply {
        let qr = try payload(uri)
        let input = inputs(qr, phone)
        return mac.receiveTlsBind(pid: qr.pid, nonce: input.nonce, scannerID: phone.id, scannerKey: phone.key.publicKey.x963Representation,
                                  scannerName: phone.name, binder: PairTls.binder(input), exporter: exporter, offererLeaf: macLeaf,
                                  scannerLeaf: phoneLeaf, from: connection)
    }

    /// bind → offerer → the phone's signature: the Mac's answer to `pair.scanner`.
    private func scanner(_ mac: QrPairingResponder, _ uri: String, _ phone: Phone) throws -> QrPairingResponder.TlsReply {
        guard case .send(.offerer) = try bind(mac, uri, phone) else { XCTFail("no pair.offerer: \(mac.phase)"); throw XCTSkip() }
        let input = inputs(try payload(uri), phone)
        let t = PairTls.transcript(input, binder: PairTls.binder(input))
        return mac.receiveTlsScanner(signature: try phone.key.signature(for: PairTls.context(.scanner, transcript: t)).derRepresentation,
                                     from: connection)
    }

    private func prompt(_ mac: QrPairingResponder, _ uri: String, _ phone: Phone) throws -> QrPairingResponder.Prompt {
        XCTAssertEqual(try scanner(mac, uri, phone), .wait)
        guard case let .confirm(prompt) = mac.phase else { XCTFail("no prompt: \(mac.phase)"); throw XCTSkip() }
        return prompt
    }

    // MARK: - Trust rules (§6.4, R3-R5)

    func testANewPhoneIsANewPairingUnderItsSanitizedName() throws {
        let mac = responder()
        var phone = Phone()
        phone.name = "Pixel\u{202E} 8"
        let prompt = try prompt(mac, try XCTUnwrap(mac.start(mode: .new)), phone)
        XCTAssertEqual(prompt.kind, .newPairing)
        XCTAssertEqual(prompt.name, "Pixel 8")
        XCTAssertEqual(try XCTUnwrap(mac.acceptTls()).write.expected, .absent)
    }

    func testModeNewWithTheSameKeyIsARefreshUnderTheStoredName() throws {
        let phone = Phone()
        pins[phone.id] = QrPinnedDevice(deviceID: phone.id, name: "My Pixel", identityKey: phone.keyText)
        let mac = responder()
        let prompt = try prompt(mac, try XCTUnwrap(mac.start(mode: .new)), phone)
        XCTAssertEqual(prompt.kind, .refreshExisting)
        XCTAssertEqual(prompt.name, "My Pixel", "R7: the stored name, never the peer's")
        XCTAssertEqual(try XCTUnwrap(mac.acceptTls()).write.expected, .key(phone.keyText))
    }

    func testModeNewWithAnotherKeyOrAnotherSpellingFailsClosed() throws {
        let phone = Phone()
        for stored in [QrPinnedDevice(deviceID: phone.id, name: "Old", identityKey: Phone().keyText),
                       QrPinnedDevice(deviceID: phone.id.uppercased(), name: "Old", identityKey: phone.keyText)] {
            pins = [stored.deviceID: stored]
            repairable = [stored.deviceID]
            let mac = responder()
            XCTAssertEqual(try scanner(mac, try XCTUnwrap(mac.start(mode: .new)), phone), .close("failed"))
            XCTAssertEqual(mac.phase, .ended(.alreadyPaired(name: "Old", repairable: true)), "R3 / one device, one pin")
            XCTAssertNil(mac.acceptTls())
        }
    }

    func testRepairOfTheTargetIsARefreshOrAReplacementOfExactlyTheTarget() throws {
        let phone = Phone()
        for (pinned, kind) in [(phone.keyText, QrPairingResponder.Prompt.Kind.refreshRepair), (Phone().keyText, .replace)] {
            let mac = responder()
            let uri = try XCTUnwrap(mac.start(mode: .repair(target: phone.id.uppercased(), storedName: "Target", pinnedKey: pinned)))
            let prompt = try prompt(mac, uri, phone)
            XCTAssertEqual(prompt.kind, kind)
            XCTAssertEqual(prompt.name, "Target")
            let write = try XCTUnwrap(mac.acceptTls()).write
            XCTAssertEqual(write.deviceID, phone.id.uppercased(), "the target as stored")
            XCTAssertEqual(write.expected, .key(pinned))
        }
    }

    func testARepairOfferScannedByAnotherPhoneWritesNothing() throws {
        let mac = responder()
        let uri = try XCTUnwrap(mac.start(mode: .repair(target: UUID().uuidString.lowercased(), storedName: "Target", pinnedKey: "a2V5")))
        XCTAssertEqual(try scanner(mac, uri, Phone()), .close("failed"))
        XCTAssertEqual(mac.phase, .ended(.otherPhone(targetName: "Target")), "R4 / D7")
    }

    func testThePhoneCannotClaimTheMacsOwnDeviceId() throws {
        let mac = responder()
        var phone = Phone()
        phone.id = macID
        XCTAssertEqual(try bind(mac, try XCTUnwrap(mac.start(mode: .new)), phone), .close("failed"))
        XCTAssertNil(mac.lockedTlsSession)
    }

    func testTheIdentityMustStillMatchTheQrWhenSigning() throws {
        var current: P256.Signing.PrivateKey?
        let mac = responder(identity: { current })
        let uri = try XCTUnwrap(mac.start(mode: .new))
        current = P256.Signing.PrivateKey()
        XCTAssertEqual(try bind(mac, uri, Phone()), .close("failed"))
        XCTAssertEqual(mac.phase, .ended(.identityChanged), "R3-6")
    }

    // MARK: - The offer (§6.0, §6.1)

    func testNoOfferWithoutIdentityOrRandomness() {
        let noKey = QrPairingResponder(localDeviceID: macID, localName: { "Mac" }, identityKey: { nil }, sign: { _ in nil },
                                       pinnedDevice: { _ in nil }, isRepairable: { _ in false })
        XCTAssertNil(noKey.start(mode: .new))
        let noRandom = QrPairingResponder(localDeviceID: macID, localName: { "Mac" }, identityKey: { [macKey] in macKey.publicKey.x963Representation },
                                          sign: { _ in nil }, pinnedDevice: { _ in nil }, isRepairable: { _ in false }, random: { _ in nil })
        XCTAssertNil(noRandom.start(mode: .new))
        XCTAssertEqual(noRandom.phase, .idle)
    }

    func testANewCodeInvalidatesTheOldOne() throws {
        let mac = responder()
        let first = try XCTUnwrap(mac.start(mode: .new))
        let second = try XCTUnwrap(mac.start(mode: .new))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try bind(mac, first, Phone()), .close(nil), "the old pid is unknown: nothing disclosed")
        guard case .send(.offerer) = try bind(mac, second, Phone()) else { return XCTFail("the new code works") }
    }

    func testTheOfferLifetimeIsInclusiveOfExactlyOneHundredTwentySecondsForBindAndTick() throws {
        clock = 1_000
        var mac = responder()
        var uri = try XCTUnwrap(mac.start(mode: .new))
        clock = 1_120
        XCTAssertNil(mac.tick())
        guard case .showing = mac.phase else { return XCTFail("still showing at exactly 120 s: \(mac.phase)") }
        guard case .send(.offerer) = try bind(mac, uri, Phone()) else { return XCTFail("bind at exactly 120 s") }

        clock = 1_000
        mac = responder()
        uri = try XCTUnwrap(mac.start(mode: .new))
        clock = 1_120.001
        XCTAssertEqual(try bind(mac, uri, Phone()), .close("expired"))
        XCTAssertEqual(mac.phase, .ended(.expired))

        clock = 1_000
        mac = responder()
        _ = mac.start(mode: .new)
        clock = 1_120.001
        XCTAssertNil(mac.tick())
        XCTAssertEqual(mac.phase, .ended(.expired))
    }

    func testEachStepTimerFiresExactlyAtItsDeadlineAndNotBefore() throws {
        // pair.scanner: the user's time (the phone may be confirming a replacement, PV1-2)
        clock = 1_000
        var mac = responder()
        _ = try bind(mac, try XCTUnwrap(mac.start(mode: .new)), Phone())
        clock = 1_119.999
        XCTAssertNil(mac.tick())
        XCTAssertEqual(mac.phase, .connecting)
        clock = 1_120
        XCTAssertEqual(mac.tick(), .init(token: connection, reply: .close("failed"), rollback: nil))

        // the Mac user: 120 s after the prompt
        clock = 1_000
        mac = responder()
        _ = try prompt(mac, try XCTUnwrap(mac.start(mode: .new)), Phone())
        clock = 1_119.999
        XCTAssertNil(mac.tick())
        clock = 1_120
        XCTAssertEqual(mac.tick()?.rollback, .some(nil), "nothing written before Accept")
        XCTAssertEqual(mac.phase, .ended(.timedOut))

        // pair.done: 30 s after Accept, then the pin goes again
        clock = 1_000
        mac = responder()
        let phone = Phone()
        _ = try prompt(mac, try XCTUnwrap(mac.start(mode: .new)), phone)
        _ = mac.acceptTls()
        _ = mac.tlsPinWritten(.created(deviceID: phone.id))
        clock = 1_000 + QrPairingResponder.tlsDoneTimeout - 0.001
        XCTAssertNil(mac.tick())
        clock = 1_000 + QrPairingResponder.tlsDoneTimeout
        XCTAssertEqual(mac.tick()?.rollback, phone.id)
    }

    func testEveryInvalidationEndsTheOfferWithItsOwnOutcome() throws {
        let cases: [(QrPairingResponder.Invalidation, QrPairingResponder.Outcome)] = [
            (.cancelled, .cancelled), (.identityChanged, .identityChanged), (.targetForgotten, .targetForgotten),
            (.sleep, .sleep), (.screenLocked, .screenLocked),
        ]
        for (reason, outcome) in cases {
            let mac = responder()
            _ = mac.start(mode: .new)
            XCTAssertNil(mac.invalidate(reason), "\(reason): showing only, nothing to close")
            XCTAssertEqual(mac.phase, .ended(outcome), "\(reason)")
            XCTAssertNil(mac.invalidate(reason), "\(reason): nothing left")
        }
    }

    func testForgettingTheTargetEndsTheRepairOfferAndAnotherDeviceChangesNothing() throws {
        let mac = responder()
        let id = UUID().uuidString.lowercased()
        _ = mac.start(mode: .repair(target: id, storedName: "X", pinnedKey: "a2V5"))
        XCTAssertNil(mac.deviceForgotten(UUID().uuidString.lowercased()), "another device")
        guard case .showing = mac.phase else { return XCTFail("\(mac.phase)") }
        XCTAssertNil(mac.deviceForgotten(id.uppercased()), "not locked: nothing to close")
        XCTAssertEqual(mac.phase, .ended(.targetForgotten))
    }

    func testDisplayNamesAreSanitized() {
        XCTAssertEqual(QrPairingNames.display("A\u{0000}B\u{200F}C\u{2066}D"), "ABCD")
        XCTAssertEqual(QrPairingNames.display(String(repeating: "x", count: 64)).count, 40)
        XCTAssertEqual(QrPairingNames.display("\u{202E}"), "Android phone")
    }

    func testIncomingCapsEvictTheOldestOfTheBusiestAddress() {
        XCTAssertNil(QrSessionRules.evictionIndex(idleHosts: ["a", "b"], newHost: "c", maxTotal: 16, maxPerAddress: 4))
        XCTAssertEqual(QrSessionRules.evictionIndex(idleHosts: ["b", "a", "a", "a", "a"], newHost: "a", maxTotal: 16, maxPerAddress: 4), 1)
        let full: [String?] = Array(repeating: "a", count: 3) + Array(repeating: "b", count: 10) + Array(repeating: "a", count: 3)
        XCTAssertEqual(QrSessionRules.evictionIndex(idleHosts: full, newHost: "c", maxTotal: 16, maxPerAddress: 4), 3)
    }
}
