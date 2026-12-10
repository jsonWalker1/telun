import Foundation
import XCTest
@testable import BridgeyMac

final class MacTrustRegistryTests: XCTestCase {
    func testMigratesTrustRecordsFromUserDefaultsToKeychain() throws {
        let namespace = UUID().uuidString
        let suiteName = "dev.bridgey.tests.\(namespace)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let deviceID = UUID().uuidString.lowercased()
        let identityKey = Data("test-public-key".utf8).base64EncodedString()
        defaults.set([deviceID], forKey: "trustedDeviceIDs")
        defaults.set("Test phone", forKey: "trusted.\(deviceID).name")
        defaults.set(identityKey, forKey: "trusted.\(deviceID).identityKey")

        let service = "dev.bridgey.tests.trust.\(namespace)"
        let registry = MacTrustRegistry(service: service, migrating: [defaults])
        defer { registry.deleteStorageForTesting() }

        XCTAssertEqual(registry.deviceIDs, [deviceID])
        XCTAssertEqual(registry.identityKey(for: deviceID), identityKey)
        XCTAssertEqual(registry.devices.first?.name, "Test phone")
        XCTAssertNil(defaults.array(forKey: "trustedDeviceIDs"))
        XCTAssertNil(defaults.string(forKey: "trusted.\(deviceID).identityKey"))

        let reloaded = MacTrustRegistry(service: service, migrating: [])
        XCTAssertEqual(reloaded.deviceIDs, [deviceID])
        XCTAssertEqual(reloaded.identityKey(for: deviceID), identityKey)
    }

    // MARK: - QR Pairing v1 replacePin (§6.4, E5)

    private func memoryRegistry(failing: @escaping () -> Bool = { false }) -> MacTrustRegistry {
        let registry = MacTrustRegistry(service: "dev.bridgey.tests.qr.\(UUID().uuidString)", migrating: [],
                                        persist: { _ in !failing() })
        return registry
    }

    private let keyA = Data(repeating: 1, count: 65).base64EncodedString()
    private let keyB = Data(repeating: 2, count: 65).base64EncodedString()

    func testReplacePinCreatesRefreshesAndReplacesByCompareAndSet() {
        let registry = memoryRegistry()
        let id = UUID().uuidString.lowercased()
        let now = Date()
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .key(keyA), identityKey: keyA, name: "P",
                                           verifiedPlatform: "android", at: now), .failed, "expected a key, found none")
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .absent, identityKey: keyA, name: "Pixel",
                                           verifiedPlatform: "android", at: now), .created(deviceID: id))
        XCTAssertEqual(registry.device(id)?.verifiedPlatform, "android")
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .absent, identityKey: keyA, name: "Pixel",
                                           verifiedPlatform: "android", at: now), .failed, "a pin appeared meanwhile")
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .key(keyA), identityKey: keyA, name: "Other",
                                           verifiedPlatform: "android", at: now), .refreshed(deviceID: id))
        XCTAssertEqual(registry.device(id)?.name, "Pixel", "a refresh keeps the stored name")
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .key(keyB), identityKey: keyB, name: "X",
                                           verifiedPlatform: "android", at: now), .failed, "the pin changed since it was chosen")
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .key(keyA), identityKey: keyB, name: "X",
                                           verifiedPlatform: "android", at: now), .replaced(deviceID: id))
        XCTAssertEqual(registry.identityKey(for: id), keyB)
        XCTAssertEqual(registry.device(id)?.name, "Pixel", "D10: a replacement keeps the stored name")
    }

    func testReplacePinLooksUpByUuidValueAndWritesUnderTheStoredSpelling() {
        let registry = memoryRegistry()
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(registry.remember(deviceID: id.uppercased(), name: "Legacy", identityKey: keyA))
        XCTAssertEqual(registry.device(matchingUUIDOf: id)?.id, id.uppercased())
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .absent, identityKey: keyA, name: "N",
                                           verifiedPlatform: "android", at: Date()), .failed, "never a second pin")
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .key(keyA), identityKey: keyB, name: "N",
                                           verifiedPlatform: "android", at: Date()), .replaced(deviceID: id.uppercased()))
        XCTAssertEqual(registry.deviceIDs, [id.uppercased()])
    }

    func testAFailedPinWriteRollsBack() {
        var fail = false
        let registry = memoryRegistry(failing: { fail })
        let id = UUID().uuidString.lowercased()
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .absent, identityKey: keyA, name: "P",
                                           verifiedPlatform: "android", at: Date()), .created(deviceID: id))
        fail = true
        XCTAssertEqual(registry.replacePin(deviceID: id, expected: .key(keyA), identityKey: keyB, name: "P",
                                           verifiedPlatform: "android", at: Date()), .failed)
        XCTAssertEqual(registry.identityKey(for: id), keyA, "rolled back")
        let other = UUID().uuidString.lowercased()
        XCTAssertEqual(registry.replacePin(deviceID: other, expected: .absent, identityKey: keyA, name: "P",
                                           verifiedPlatform: "android", at: Date()), .failed)
        XCTAssertNil(registry.device(other))
    }

    // MARK: - Forget reliability (B-02 of docs/qr-pairing-v2/V1_BASELINE_ANALYSIS.md)

    func testRemoveDeletesThePinAndReportsSuccess() {
        let registry = memoryRegistry()
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(registry.remember(deviceID: id, name: "Pixel", identityKey: keyA))
        XCTAssertTrue(registry.remove(deviceID: id))
        XCTAssertNil(registry.identityKey(for: id))
        XCTAssertNil(registry.device(id))
        XCTAssertEqual(registry.deviceIDs, [])
    }

    func testAFailedKeychainWriteKeepsThePinAndReportsFailure() {
        var fail = false
        let registry = memoryRegistry(failing: { fail })
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(registry.remember(deviceID: id, name: "Pixel", identityKey: keyA))
        XCTAssertTrue(registry.updateMetadata(deviceID: id, name: "Pixel", platform: "android", deviceType: "phone",
                                              protocolVersion: 1, lastSeen: Date()))
        let before = registry.device(id)

        fail = true
        XCTAssertFalse(registry.remove(deviceID: id), "Forget must not report success while the pin remains")

        XCTAssertEqual(registry.identityKey(for: id), keyA, "the pin is still trusted")
        XCTAssertEqual(registry.device(id), before, "every field of the record is back")
        XCTAssertEqual(registry.deviceIDs, [id])
    }

    func testForgetCanBeRepeatedAfterAFailure() {
        var fail = false
        let registry = memoryRegistry(failing: { fail })
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(registry.remember(deviceID: id, name: "Pixel", identityKey: keyA))
        fail = true
        XCTAssertFalse(registry.remove(deviceID: id))
        fail = false
        XCTAssertTrue(registry.remove(deviceID: id))
        XCTAssertNil(registry.identityKey(for: id))
    }

    func testAFailedRemovalDoesNotTouchOtherPins() {
        var fail = false
        let registry = memoryRegistry(failing: { fail })
        let id = UUID().uuidString.lowercased()
        let other = UUID().uuidString.lowercased()
        XCTAssertTrue(registry.remember(deviceID: id, name: "Pixel", identityKey: keyA))
        XCTAssertTrue(registry.remember(deviceID: other, name: "Galaxy", identityKey: keyB))
        fail = true
        XCTAssertFalse(registry.remove(deviceID: id))
        XCTAssertEqual(registry.identityKey(for: other), keyB)
        XCTAssertEqual(registry.deviceIDs, [id, other])
    }

    func testRemovingADeviceThatIsNotPinnedIsNotAFailure() {
        let registry = memoryRegistry(failing: { true })
        XCTAssertTrue(registry.remove(deviceID: UUID().uuidString.lowercased()))
    }

    func testTheDeviceRegistryPropagatesTheOutcomeOfForget() {
        var fail = false
        let trust = memoryRegistry(failing: { fail })
        let devices = DeviceRegistry(trust: trust)
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(devices.remember(deviceID: id, name: "Pixel", identityKey: keyA))
        fail = true
        XCTAssertFalse(devices.forget(id))
        XCTAssertEqual(devices.evaluate(deviceID: id, identityKey: keyA), .trusted, "still pinned")
        fail = false
        XCTAssertTrue(devices.forget(id))
        XCTAssertEqual(devices.evaluate(deviceID: id, identityKey: keyA), .unknown)
    }

    func testOnlyAQrPinWriteSetsTheVerifiedPlatform() {
        let registry = memoryRegistry()
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(registry.remember(deviceID: id, name: "Six-digit pin", identityKey: keyA))
        XCTAssertTrue(registry.updateMetadata(deviceID: id, name: "Six-digit pin", platform: "android", deviceType: "phone",
                                              protocolVersion: 1, lastSeen: Date()))
        XCTAssertEqual(registry.device(id)?.platform, "android", "mDNS hint: display only")
        XCTAssertNil(registry.device(id)?.verifiedPlatform, "E5: discovery never makes a pin repairable")
        let devices = DeviceRegistry(trust: registry)
        XCTAssertFalse(devices.isRepairablePhone(id))
        _ = registry.replacePin(deviceID: id, expected: .key(keyA), identityKey: keyA, name: "x", verifiedPlatform: "android", at: Date())
        XCTAssertTrue(devices.isRepairablePhone(id))
        XCTAssertTrue(registry.updateMetadata(deviceID: id, name: "n", platform: "macos", deviceType: nil, protocolVersion: nil, lastSeen: Date()))
        XCTAssertTrue(devices.isRepairablePhone(id), "a later mDNS value cannot take it back either")
        XCTAssertTrue(registry.remember(deviceID: id, name: "legacy refresh", identityKey: keyA))
        XCTAssertTrue(devices.isRepairablePhone(id), "a legacy reconnect keeps it")
    }
}
