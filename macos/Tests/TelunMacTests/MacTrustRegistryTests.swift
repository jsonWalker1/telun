import Foundation
import XCTest
@testable import TelunMac

final class MacTrustRegistryTests: XCTestCase {
    func testPinsInUserDefaultsAreDeletedNeverImported() throws {
        let namespace = UUID().uuidString
        let suiteName = "dev.telun.tests.\(namespace)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let deviceID = UUID().uuidString.lowercased()
        let identityKey = Data("test-public-key".utf8).base64EncodedString()
        defaults.set([deviceID], forKey: "trustedDeviceIDs")
        defaults.set("Test phone", forKey: "trusted.\(deviceID).name")
        defaults.set(identityKey, forKey: "trusted.\(deviceID).identityKey")

        let service = "dev.telun.tests.trust.\(namespace)"
        let registry = MacTrustRegistry(service: service, migrating: [defaults])
        defer { registry.deleteStorageForTesting() }

        // Audit S-1: another process of the user can write these keys, so they never become a trusted pin.
        XCTAssertTrue(registry.deviceIDs.isEmpty)
        XCTAssertNil(registry.identityKey(for: deviceID))
        XCTAssertNil(defaults.array(forKey: "trustedDeviceIDs"))
        XCTAssertNil(defaults.string(forKey: "trusted.\(deviceID).identityKey"))
        XCTAssertNil(defaults.string(forKey: "trusted.\(deviceID).name"))

        let reloaded = MacTrustRegistry(service: service, migrating: [])
        XCTAssertTrue(reloaded.deviceIDs.isEmpty)
    }

    // MARK: - QR Pairing v1 replacePin (§6.4, E5)

    private func memoryRegistry(failing: @escaping () -> Bool = { false }) -> MacTrustRegistry {
        let registry = MacTrustRegistry(service: "dev.telun.tests.qr.\(UUID().uuidString)", migrating: [],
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

    // MARK: - Forget (the B-02 rollback rule was superseded by N4; see TrustLifecycleTests for failure paths)

    func testRemoveDeletesThePinAndReportsSuccess() {
        let registry = memoryRegistry()
        let id = UUID().uuidString.lowercased()
        XCTAssertTrue(registry.remember(deviceID: id, name: "Pixel", identityKey: keyA))
        XCTAssertTrue(registry.remove(deviceID: id))
        XCTAssertNil(registry.identityKey(for: id))
        XCTAssertNil(registry.device(id))
        XCTAssertEqual(registry.deviceIDs, [])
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
