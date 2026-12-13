import Foundation
import Security
import XCTest
@testable import BridgeyMac

/// A Keychain whose reads and writes can be made to fail, to test the logic that depends on those results.
/// This is a fake of the boundary, NOT the macOS Keychain: tests using it prove the store's and the registry's
/// decisions, not what the real Keychain does (see `SystemKeychainRevocationTests` for the real API).
final class FakeKeychain: KeychainItemAccess {
    private(set) var items: [String: Data] = [:]
    private(set) var writes = 0
    var readFailure: OSStatus?
    var writeSucceeds = true

    private func key(_ service: String, _ account: String) -> String { "\(service)|\(account)" }
    func read(service: String, account: String) -> KeychainReadResult {
        if let readFailure { return .failure(readFailure) }
        return items[key(service, account)].map(KeychainReadResult.found) ?? .notFound
    }
    func write(service: String, account: String, data: Data) -> Bool {
        guard writeSucceeds else { return false }
        writes += 1
        items[key(service, account)] = data
        return true
    }
    func seed(_ data: Data, service: String, account: String) { items[key(service, account)] = data }
    func raw(service: String, account: String) -> Data? { items[key(service, account)] }
    func remove(service: String, account: String) { items[key(service, account)] = nil }
}

/// T-1, part 1: the REAL `KeychainRevocationStore` logic over a fake Keychain boundary.
final class KeychainRevocationStoreLogicTests: XCTestCase {
    private let service = "dev.bridgey.tests.revocation.logic"
    private let account = "revoked-devices-v1"
    private let a = UUID().uuidString.lowercased()
    private let b = UUID().uuidString.lowercased()

    private func store(_ keychain: FakeKeychain) -> KeychainRevocationStore {
        KeychainRevocationStore(service: service, keychain: keychain)
    }

    func testAnEmptyKeychainIsEmptyNotUnreadable() {
        XCTAssertEqual(store(FakeKeychain()).read(), .empty)
    }

    func testBeginStoresAndSurvivesARestart() {
        let keychain = FakeKeychain()
        XCTAssertTrue(store(keychain).begin(a))
        XCTAssertEqual(store(keychain).read(), .ids([a]), "a new instance (a restart) sees the same record")
    }

    func testMultipleTombstonesAreKeptAndCompletedOneByOne() {
        let keychain = FakeKeychain()
        let s = store(keychain)
        XCTAssertTrue(s.begin(a)); XCTAssertTrue(s.begin(b))
        XCTAssertEqual(s.read(), .ids([a, b]))
        XCTAssertTrue(s.complete(a))
        XCTAssertEqual(s.read(), .ids([b]))
        XCTAssertTrue(s.complete(b))
        XCTAssertEqual(s.read(), .empty, "an empty list is the empty state, not unreadable")
    }

    func testRepeatedBeginAndCompleteAreIdempotentAndCompletingNothingWritesNothing() {
        let keychain = FakeKeychain()
        let s = store(keychain)
        XCTAssertTrue(s.begin(a)); XCTAssertTrue(s.begin(a))
        XCTAssertEqual(s.read(), .ids([a]))
        let before = keychain.writes
        XCTAssertTrue(s.complete(b), "nothing to remove is already complete")
        XCTAssertEqual(keychain.writes, before)
        XCTAssertTrue(s.complete(a)); XCTAssertTrue(s.complete(a))
        XCTAssertEqual(s.read(), .empty)
    }

    func testAnotherSpellingOfTheSameDeviceIdCompletes() {
        let keychain = FakeKeychain()
        let s = store(keychain)
        XCTAssertTrue(s.begin(a))
        XCTAssertTrue(s.complete(a.uppercased()))
        XCTAssertEqual(s.read(), .empty)
    }

    func testMalformedDataIsUnreadableAndIsNeverOverwritten() {
        let keychain = FakeKeychain()
        let garbage = Data("{ not json".utf8)
        keychain.seed(garbage, service: service, account: account)
        let s = store(keychain)
        XCTAssertEqual(s.read(), .unreadable)
        XCTAssertFalse(s.begin(a), "an unreadable record is not blindly replaced")
        XCTAssertFalse(s.complete(a))
        XCTAssertEqual(keychain.raw(service: service, account: account), garbage)
        XCTAssertEqual(keychain.writes, 0)
    }

    func testAReadFailureIsUnreadableAndNothingIsWritten() {
        let keychain = FakeKeychain()
        XCTAssertTrue(store(keychain).begin(a))
        let writes = keychain.writes
        keychain.readFailure = errSecInteractionNotAllowed
        let s = store(keychain)
        XCTAssertEqual(s.read(), .unreadable)
        XCTAssertFalse(s.begin(b))
        XCTAssertFalse(s.complete(a))
        XCTAssertEqual(keychain.writes, writes)
        keychain.readFailure = nil
        XCTAssertEqual(s.read(), .ids([a]), "the record survived the failed reads")
    }

    func testAFailedWriteIsReportedAndPreservesTheExistingTombstones() {
        let keychain = FakeKeychain()
        let s = store(keychain)
        XCTAssertTrue(s.begin(a))
        keychain.writeSucceeds = false
        XCTAssertFalse(s.begin(b))
        XCTAssertFalse(s.complete(a))
        keychain.writeSucceeds = true
        XCTAssertEqual(s.read(), .ids([a]))
    }

    func testAStoredEmptyListIsEmpty() {
        let keychain = FakeKeychain()
        keychain.seed(Data("[]".utf8), service: service, account: account)
        XCTAssertEqual(store(keychain).read(), .empty)
    }
}

/// T-1, part 2: the SAME store over the REAL macOS Keychain (`SystemKeychainItem`), unique service per test.
/// Proven here: not-found versus found, add, update, JSON round trip, malformed bytes being unreadable and
/// not overwritten. NOT provable here: a real read failure (`errSecInteractionNotAllowed` with a locked
/// keychain, `errSecAuthFailed`, a corrupted keychain file) cannot be induced from a test, and write failures
/// such as a full disk or a denied ACL likewise. Those paths are covered only through the fake above.
final class SystemKeychainRevocationTests: XCTestCase {
    private var service = ""
    private let account = "revoked-devices-v1"

    override func setUp() { service = "dev.bridgey.tests.revocation.real.\(UUID().uuidString)" }
    override func tearDown() { SecItemDelete(SystemKeychainItem.query(service: service, account: account) as CFDictionary) }

    func testRoundTripOverTheRealKeychain() {
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
        let first = KeychainRevocationStore(service: service)
        XCTAssertEqual(first.read(), .empty, "errSecItemNotFound on the real Keychain")
        XCTAssertTrue(first.begin(a)) // SecItemAdd
        XCTAssertTrue(first.begin(b)) // SecItemUpdate
        let restarted = KeychainRevocationStore(service: service)
        XCTAssertEqual(restarted.read(), .ids([a, b]))
        XCTAssertTrue(restarted.complete(a))
        XCTAssertTrue(restarted.complete(b))
        XCTAssertEqual(KeychainRevocationStore(service: service).read(), .empty)
    }

    func testMalformedBytesOnTheRealKeychainAreUnreadableAndKept() {
        let garbage = Data([0xff, 0xfe, 0x00, 0x01])
        XCTAssertTrue(SystemKeychainItem().write(service: service, account: account, data: garbage))
        let store = KeychainRevocationStore(service: service)
        XCTAssertEqual(store.read(), .unreadable)
        XCTAssertFalse(store.begin(UUID().uuidString.lowercased()))
        XCTAssertEqual(SystemKeychainItem().read(service: service, account: account), .found(garbage))
    }
}
