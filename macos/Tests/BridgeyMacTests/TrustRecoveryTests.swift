import Foundation
import Security
import XCTest
@testable import BridgeyMac

/// N4 pre-commit cleanup (M1, L1, L3, L5). `PairingCoordinator` cannot be unit-constructed, so these test the
/// decision types it delegates to; how the coordinator calls them is covered by review, not by these tests.
final class TrustRecoveryTests: XCTestCase {
    private let service = "dev.bridgey.tests.recovery"
    private let account = "trusted-devices-v1"
    private let keyA = Data(repeating: 1, count: 65).base64EncodedString()
    private let a = UUID().uuidString.lowercased()

    private final class NoRevocations: RevocationStoring {
        func read() -> RevocationState { .empty }
        func begin(_ id: String) -> Bool { true }
        func complete(_ id: String) -> Bool { true }
    }

    private func keychain(withPin: Bool) throws -> FakeKeychain {
        let keychain = FakeKeychain()
        if withPin {
            let blob = try JSONEncoder().encode([a: MacTrustedDevice(id: a, name: "Phone", identityKey: keyA)])
            keychain.seed(blob, service: service, account: account)
        }
        return keychain
    }

    private func registry(_ keychain: FakeKeychain) -> DeviceRegistry {
        DeviceRegistry(trust: MacTrustRegistry(service: service, migrating: [], revocations: NoRevocations(), keychain: keychain))
    }

    // MARK: - M1: Reset Identity never runs on an unreadable pairing list

    func testResetIdentityIsRefusedWhileTheRegistryIsUnreadableAndTheMessageSaysNothingWasReset() throws {
        let kc = try keychain(withPin: true)
        kc.readFailure = errSecInteractionNotAllowed
        let devices = registry(kc)
        XCTAssertTrue(devices.trustedDeviceIDs.isEmpty, "the visible set is empty while unreadable…")
        guard case let .refuse(message) = ResetIdentityGate.decide(known: devices.knownTrustedDeviceIDs) else {
            return XCTFail("…but an unreadable registry must not be taken for an empty one")
        }
        XCTAssertTrue(message.contains("nothing was reset"), message)
        XCTAssertTrue(message.contains("couldn't be read"), message)
        XCTAssertEqual(kc.writes, 0, "no pairing state was modified")
    }

    func testResetIdentityProceedsOnASuccessfullyEmptyRegistryAndOnAPopulatedOne() throws {
        let empty = registry(try keychain(withPin: false))
        XCTAssertEqual(ResetIdentityGate.decide(known: empty.knownTrustedDeviceIDs), .proceed(paired: []),
                       "a successfully read empty registry is a real 'nothing to forget'")
        let populated = registry(try keychain(withPin: true))
        XCTAssertEqual(ResetIdentityGate.decide(known: populated.knownTrustedDeviceIDs), .proceed(paired: [a]))
    }

    func testResetIdentityIsAllowedAgainOnlyAfterTheRegistryRecovers() throws {
        let kc = try keychain(withPin: true)
        kc.readFailure = errSecInteractionNotAllowed
        let devices = registry(kc)
        XCTAssertEqual(ResetIdentityGate.decide(known: devices.knownTrustedDeviceIDs),
                       ResetIdentityGate.decide(known: nil), "refused while locked")
        kc.readFailure = nil
        devices.recoverTrustIfLocked {}
        XCTAssertEqual(ResetIdentityGate.decide(known: devices.knownTrustedDeviceIDs), .proceed(paired: [a]))
    }

    // MARK: - L1: a failed Forget survives an unrelated successful authentication

    func testAFailedForgetWarningIsNotClearedByAnotherDevicesSuccessfulAuthentication() {
        var slot = FailureSlot()
        let warning = ForgetOutcome.notStarted.message(productName: "Telun")
        slot.assignSticky(warning!)
        slot.clearTransient() // what a successful authentication of ANOTHER device does
        XCTAssertEqual(slot.message, warning)
        slot.clearTransient()
        XCTAssertEqual(slot.message, warning)
    }

    func testAnOrdinaryTransientErrorIsStillClearedByASuccessfulAuthentication() {
        var slot = FailureSlot()
        slot.assign("Could not connect to Pixel")
        slot.clearTransient()
        XCTAssertNil(slot.message, "existing behaviour for unrelated transient errors is preserved")
    }

    func testExplicitUserActionsAndNewMessagesStillReplaceAStickyWarning() {
        var slot = FailureSlot()
        slot.assignSticky("Couldn't remove this device.")
        slot.assign("Invalid peer port")
        XCTAssertEqual(slot.message, "Invalid peer port", "a new failure replaces it and is itself transient")
        slot.clearTransient()
        XCTAssertNil(slot.message)
        slot.assignSticky("again")
        slot.assign(nil) // an explicit user action (pair, cancel, reset…) clears everything as before
        XCTAssertNil(slot.message)
        slot.clearTransient()
        XCTAssertNil(slot.message)
    }

    func testAnIncompleteForgetWarningIsAlsoSticky() {
        var slot = FailureSlot()
        slot.assignSticky(ForgetOutcome.incomplete.message(productName: "Telun")!)
        slot.clearTransient()
        XCTAssertNotNil(slot.message)
    }

    // MARK: - L3: BLE is told once, only after a successful recovery

    func testTheRecoveryCallbackRunsOnceAndOnlyAfterTheRegistryIsReadable() throws {
        let kc = try keychain(withPin: true)
        kc.readFailure = errSecInteractionNotAllowed
        let devices = registry(kc)
        var calls = 0
        var exposedInsideCallback: Set<String> = []
        var lockInsideCallback: TrustLock?

        for _ in 0..<3 {
            XCTAssertEqual(devices.recoverTrustIfLocked { calls += 1 }, .stillLocked)
        }
        XCTAssertEqual(calls, 0, "an unreadable retry never notifies")

        kc.readFailure = nil
        XCTAssertEqual(devices.recoverTrustIfLocked {
            calls += 1
            exposedInsideCallback = devices.trustedDeviceIDs
            lockInsideCallback = devices.trustLock
        }, .recovered)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(lockInsideCallback, "the callback runs after the registry is readable")
        XCTAssertEqual(exposedInsideCallback, [a], "…and after the pins are loaded")

        XCTAssertEqual(devices.recoverTrustIfLocked { calls += 1 }, .notLocked)
        XCTAssertEqual(devices.recoverTrustIfLocked { calls += 1 }, .notLocked)
        XCTAssertEqual(calls, 1, "no duplicate notification on later passes")
    }

    func testAnUnlockedRegistryIsNeverReadAgainByTheRetryHelper() throws {
        let kc = try keychain(withPin: true)
        let devices = registry(kc)
        kc.readFailure = errSecInteractionNotAllowed // would lock the registry if the helper read it
        XCTAssertEqual(devices.recoverTrustIfLocked { XCTFail("not locked: no recovery") }, .notLocked)
        XCTAssertNil(devices.trustLock)
        XCTAssertEqual(devices.trustedDeviceIDs, [a], "pins were not cleared mid-session by a retry")
    }
}
