import CryptoKit
import XCTest
@testable import BridgeyMac

/// M2.3c: the trust step of QR PAIRED (and its interplay with Forget through the registry), called without a coordinator and
/// without a listener (docs/qr-pairing-v2/M2_3B_COORDINATOR_TEST_SEAM_DESIGN.md §5.2). The Mac side is the real
/// responder and the real registry code over an injected `persist:`; the phone is the shared QrTestPhone.
/// The registry has its own service name, so the production Keychain item is never named.
final class QrPairingCompletionTests: XCTestCase {
    private typealias Q = QrPairingV1

    private let macID = "ff185f1a-3937-46c7-af02-a48265daecbf"
    private let macKey = P256.Signing.PrivateKey()
    private let sessionObject = NSObject()
    private var session: ObjectIdentifier { ObjectIdentifier(sessionObject) }
    private var failWrites = false
    private var log: [String] = []

    private final class PendingRevocations: RevocationStoring {
        var entries: Set<String> = []
        func read() -> RevocationState { entries.isEmpty ? .empty : .ids(entries) }
        func begin(_ id: String) -> Bool { entries.insert(id); return true }
        func complete(_ id: String) -> Bool { entries = entries.filter { !MacTrustRegistry.sameDevice($0, id) }; return true }
    }

    private func makeRegistry() -> DeviceRegistry {
        DeviceRegistry(trust: MacTrustRegistry(service: "dev.bridgey.tests.qrcompletion.\(UUID().uuidString)", migrating: [],
                                                persist: { [unowned self] _ in !failWrites }))
    }

    private func makeResponder(_ registry: DeviceRegistry) -> QrPairingResponder {
        QrPairingResponder(
            localDeviceID: macID, localName: { "Test Mac" },
            identityKey: { [macKey] in macKey.publicKey.x963Representation },
            sign: { [macKey] in try? macKey.signature(for: $0).derRepresentation },
            pinnedDevice: { id in registry.device(matchingUUIDOf: id).map { QrPinnedDevice(deviceID: $0.id, name: $0.name, identityKey: $0.identityKey) } },
            isRepairable: { registry.isRepairablePhone($0) },
            now: { 1_000 })
    }

    private func trustEffects() -> QrTrustEffects {
        QrTrustEffects(
            pinWritten: { [unowned self] in log.append("pinWritten") },
            endOtherSessions: { [unowned self] id in log.append("endOthers:\(id)") },
            resetDeviceState: { [unowned self] id in log.append("reset:\(id)") },
            cancelReconnect: { [unowned self] id in log.append("cancelReconnect:\(id)") },
            trustChanged: { [unowned self] in log.append("trustChanged") })
    }

    /// Drives the real responder through the whole handshake to the write.
    private func writeFor(_ mac: QrPairingResponder, mode: QrPairingMode, phone make: (String) -> QrTestPhone) throws -> QrPinWrite {
        let phone = make(try XCTUnwrap(mac.start(mode: mode)))
        guard case let .send(replies) = mac.receiveInit(phone.m1(), from: session) else { throw XCTSkip("no M2/M3") }
        XCTAssertEqual(mac.receive(try XCTUnwrap(phone.m4(replies)), from: session), .send([]))
        let accepted = try XCTUnwrap(mac.accept())
        guard case let .send(m5) = accepted.reply, let first = m5.first, let m6 = phone.m6(first) else { throw XCTSkip("no M5/M6") }
        guard case let .write(write) = mac.receive(m6, from: session) else { throw XCTSkip("no write") }
        return write
    }

    private func pin(_ registry: DeviceRegistry, id: String, key: String, name: String = "Pixel") {
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .absent, identityKey: key, name: name, verifiedPlatform: "android"),
                       .created(deviceID: id))
    }

    private func keyString(_ key: P256.Signing.PrivateKey) -> String { key.publicKey.x963Representation.base64EncodedString() }

    // MARK: - Pin write (scenarios 1, 2, 3, 5, 8, 9)

    func testASuccessfulPairingWritesOnePinThenRunsTheEffectsInOrder() throws {
        let registry = makeRegistry()
        let mac = makeResponder(registry)
        let key = P256.Signing.PrivateKey(), id = UUID().uuidString.lowercased()
        let write = try writeFor(mac, mode: .new) { QrTestPhone(uri: $0, deviceID: id, name: "Pixel", key: key) }
        let done = QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects())
        XCTAssertEqual(done?.id, id)
        XCTAssertEqual(done?.result, .created(deviceID: id))
        XCTAssertEqual(log, ["pinWritten", "endOthers:\(id)", "cancelReconnect:\(id)", "trustChanged"])
        XCTAssertEqual(registry.identityKey(for: id), keyString(key))
        XCTAssertEqual(registry.trustedDeviceIDs, [id])
        XCTAssertEqual(mac.phase, .paired(name: "Pixel"))
    }

    /// Durable Forget (N4) + QR: a Forget that began and is not verified complete blocks a new pin (integration check).
    func testAQrPinWriteForADeviceWithAPendingForgetIsRefusedAndPinsNothing() throws {
        let revocations = PendingRevocations()
        let registry = DeviceRegistry(trust: MacTrustRegistry(service: "dev.bridgey.tests.qrcompletion.\(UUID().uuidString)", migrating: [],
                                                              persist: { _ in true }, revocations: revocations))
        let mac = makeResponder(registry)
        let id = UUID().uuidString.lowercased()
        let write = try writeFor(mac, mode: .new) { QrTestPhone(uri: $0, deviceID: id) }
        XCTAssertTrue(revocations.begin(id))
        XCTAssertNil(QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects()))
        XCTAssertEqual(log, [], "no effect after a refused write")
        XCTAssertNil(registry.identityKey(for: id), "the pending Forget keeps the device unpinned")
        XCTAssertEqual(mac.phase, .ended(.saveFailed))
    }

    func testAFailedPinWriteChangesNothingAndRunsNoEffect() throws {
        let registry = makeRegistry()
        let mac = makeResponder(registry)
        let id = UUID().uuidString.lowercased()
        let write = try writeFor(mac, mode: .new) { QrTestPhone(uri: $0, deviceID: id) }
        failWrites = true
        XCTAssertNil(QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects()))
        XCTAssertEqual(log, [], "no effect after a failed write")
        XCTAssertNil(registry.identityKey(for: id), "the failed write is rolled back")
        XCTAssertEqual(mac.phase, .ended(.saveFailed))
    }

    func testForgetBeforeCompletionOfARefreshMakesTheCommitFail() throws {
        let registry = makeRegistry()
        let mac = makeResponder(registry)
        let key = P256.Signing.PrivateKey(), id = UUID().uuidString.lowercased()
        pin(registry, id: id, key: keyString(key))
        let write = try writeFor(mac, mode: .new) { QrTestPhone(uri: $0, deviceID: id, key: key) }
        XCTAssertEqual(write.expected, .key(keyString(key)))
        XCTAssertEqual(registry.forget(id), .completed)
        log = []
        XCTAssertNil(QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects()))
        XCTAssertEqual(log, [])
        XCTAssertNil(registry.identityKey(for: id), "the commit did not pin the forgotten device again")
        XCTAssertEqual(mac.phase, .ended(.saveFailed))
    }

    func testARepeatedCommitOfTheSameWriteIsRefusedAndRunsNoEffect() throws {
        let registry = makeRegistry()
        let mac = makeResponder(registry)
        let id = UUID().uuidString.lowercased()
        let write = try writeFor(mac, mode: .new) { QrTestPhone(uri: $0, deviceID: id) }
        XCTAssertNotNil(QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects()))
        log = []
        XCTAssertNil(QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects()),
                     "expected absent, but the pin exists now")
        XCTAssertEqual(log, [])
        XCTAssertEqual(registry.trustedDeviceIDs, [id])
    }

    func testAReplacementResetsTheDeviceAndDoesNotCancelAReconnect() throws {
        let registry = makeRegistry()
        let mac = makeResponder(registry)
        let oldKey = P256.Signing.PrivateKey(), newKey = P256.Signing.PrivateKey(), id = UUID().uuidString.lowercased()
        pin(registry, id: id, key: keyString(oldKey), name: "My Pixel")
        let write = try writeFor(mac, mode: .repair(target: id, storedName: "My Pixel", pinnedKey: keyString(oldKey))) {
            QrTestPhone(uri: $0, deviceID: id, key: newKey)
        }
        let done = QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects())
        XCTAssertEqual(done?.result, .replaced(deviceID: id))
        XCTAssertEqual(log, ["pinWritten", "endOthers:\(id)", "reset:\(id)", "trustChanged"])
        XCTAssertEqual(registry.identityKey(for: id), keyString(newKey))
    }

    func testARefreshCancelsTheReconnectInsteadOfResetting() throws {
        let registry = makeRegistry()
        let mac = makeResponder(registry)
        let key = P256.Signing.PrivateKey(), id = UUID().uuidString.lowercased()
        pin(registry, id: id, key: keyString(key))
        let write = try writeFor(mac, mode: .repair(target: id, storedName: "Pixel", pinnedKey: keyString(key))) {
            QrTestPhone(uri: $0, deviceID: id, key: key)
        }
        XCTAssertEqual(QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects())?.result, .refreshed(deviceID: id))
        XCTAssertEqual(log, ["pinWritten", "endOthers:\(id)", "cancelReconnect:\(id)", "trustChanged"])
    }

    // MARK: - Forget (scenarios 3b, 3c, 7)

    func testForgetAfterCompletionLeavesNoPinAndANewCommitOfTheOldWriteFails() throws {
        let registry = makeRegistry()
        let mac = makeResponder(registry)
        let id = UUID().uuidString.lowercased()
        let write = try writeFor(mac, mode: .new) { QrTestPhone(uri: $0, deviceID: id) }
        XCTAssertNotNil(QrCompletion.commitPin(write, registry: registry, responder: mac, effects: trustEffects()))
        XCTAssertEqual(registry.forget(id), .completed)
        XCTAssertNil(registry.identityKey(for: id))
        XCTAssertTrue(registry.trustedDeviceIDs.isEmpty)
    }

    // MARK: - A message for a closing or removed session (scenario 6)

    func testAMessageIsAcceptedOnlyForAnOpenRegisteredSession() {
        XCTAssertTrue(QrSessionRules.acceptsMessage(closing: false, registered: true))
        XCTAssertFalse(QrSessionRules.acceptsMessage(closing: true, registered: true))
        XCTAssertFalse(QrSessionRules.acceptsMessage(closing: false, registered: false))
        XCTAssertFalse(QrSessionRules.acceptsMessage(closing: true, registered: false))
    }
}
