import XCTest
@testable import TelunMac

/// PROD-57: connection modes. The later change wins on both devices; a Disconnected link carries only the control kinds.
@MainActor
final class ConnectionModeTests: XCTestCase {
    func testTheLaterChangeWinsAndAnOlderDifferentOneIsAnswered() {
        let mine = ConnectionModeState(mode: .disconnected, changedAt: 200)
        XCTAssertEqual(ConnectionModeSync.resolve(local: mine, remote: .init(mode: .automatic, changedAt: 300)), .adopt)
        XCTAssertEqual(ConnectionModeSync.resolve(local: mine, remote: .init(mode: .automatic, changedAt: 100)), .reply)
        XCTAssertEqual(ConnectionModeSync.resolve(local: mine, remote: .init(mode: .disconnected, changedAt: 100)), .keep)
        XCTAssertEqual(ConnectionModeSync.resolve(local: mine, remote: mine), .keep)
        XCTAssertEqual(ConnectionModeSync.resolve(local: .initial, remote: .init(mode: .bluetoothOnly, changedAt: 1)), .adopt)
    }

    func testOnlyDisconnectedMutesTheLinkAndOnlyAutomaticUsesWiFi() {
        XCTAssertTrue(ConnectionModeSync.linkAllows(kind: "notifications.post", mode: .bluetoothOnly))
        XCTAssertFalse(ConnectionModeSync.linkAllows(kind: "notifications.post", mode: .disconnected))
        XCTAssertTrue(ConnectionModeSync.linkAllows(kind: "link.mode", mode: .disconnected))
        XCTAssertTrue(ConnectionModeSync.linkAllows(kind: "net.hotspot", mode: .disconnected))
        XCTAssertEqual(ConnectionMode.allCases.filter(\.usesWiFi), [.automatic])
    }

    func testThePayloadRoundTripsAndRejectsGarbage() {
        let state = ConnectionModeState(mode: .bluetoothOnly, changedAt: 1_798_000_000_000)
        XCTAssertEqual(parseConnectionMode(connectionModePayload(state)), state)
        XCTAssertEqual(String(decoding: connectionModePayload(state), as: UTF8.self).contains("\"bluetooth_only\""), true)
        XCTAssertNil(parseConnectionMode(Data(#"{"mode":"sideways","changedAt":1}"#.utf8)))
        XCTAssertNil(parseConnectionMode(Data(#"{"mode":"automatic","changedAt":-1}"#.utf8)))
        XCTAssertNil(parseConnectionMode(Data(repeating: 0x20, count: 300)))
    }

    func testModesAreKeptAcrossRestarts() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ConnectionModeTests"))
        defaults.removePersistentDomain(forName: "ConnectionModeTests")
        let store = ConnectionModeStore(defaults: defaults)
        XCTAssertEqual(store.mode(of: "phone"), .automatic)
        store.set(.init(mode: .disconnected, changedAt: 5), for: "phone")
        XCTAssertEqual(ConnectionModeStore(defaults: defaults).state(of: "phone"), .init(mode: .disconnected, changedAt: 5))
        store.forget("phone")
        XCTAssertEqual(ConnectionModeStore(defaults: defaults).mode(of: "phone"), .automatic)
    }

    private func entry(connected: Bool) -> DeviceDirectoryEntry {
        DeviceDirectoryEntry(deviceID: "p", name: "Pixel", isTrusted: true, connection: connected ? .connected : .offline,
                             capabilities: nil, platform: .android, kind: .phone, isRouted: false)
    }

    /// ux 2026-12-27: how each mode reads in the panel; a Disconnected phone is listed with Connect, never as connected.
    func testEachModeReadsAsTheUXSaysInThePanel() {
        let mine = DeviceList.items([entry(connected: false)], bluetoothLinked: ["p"], modes: ["p": .disconnected])
        XCTAssertEqual(mine.map(\.statusText), ["Disconnected"])
        XCTAssertEqual(mine.first?.isConnected, false)
        XCTAssertEqual(DeviceList.items([entry(connected: false)], modes: ["p": .disconnected], modesByPeer: ["p"]).first?.statusText, "Disconnected on Pixel")
        XCTAssertEqual(DeviceList.items([entry(connected: false)], bluetoothLinked: ["p"], modes: ["p": .bluetoothOnly]).first?.statusText, "Bluetooth Only")
        XCTAssertEqual(DeviceList.items([entry(connected: false)], bluetoothLinked: ["p"]).first?.statusText, "Connected over Bluetooth")
        XCTAssertEqual(DeviceList.items([entry(connected: false)], turnedOff: ["p"]).first?.statusText, "\(ProductName.display) is off on Pixel")
    }

    /// Review D1: equal stamps, different modes: both devices end on the more private one.
    func testATieConvergesOnTheMorePrivateModeOnBothDevices() {
        let a = ConnectionModeState(mode: .automatic, changedAt: 500), b = ConnectionModeState(mode: .disconnected, changedAt: 500)
        XCTAssertEqual(ConnectionModeSync.resolve(local: a, remote: b), .adopt)
        XCTAssertEqual(ConnectionModeSync.resolve(local: b, remote: a), .reply)
    }

    /// Review F1/L-1: a peer's far-future stamp is capped, and the user's next change still wins.
    func testASkewedOrHostileClockNeverPinsAMode() {
        let now: Int64 = 1_735_300_000_000
        let adopted = ConnectionModeSync.bounded(.init(mode: .disconnected, changedAt: .max), now: now)
        XCTAssertEqual(adopted.changedAt, now + ConnectionModeSync.maxClockSkewMs)
        let connect = ConnectionModeState(mode: .automatic, changedAt: ConnectionModeSync.stamp(after: adopted, now: now))
        XCTAssertEqual(ConnectionModeSync.resolve(local: adopted, remote: connect), .adopt)
        XCTAssertEqual(ConnectionModeSync.stamp(after: .init(mode: .automatic, changedAt: .max), now: now), .max)
    }

    /// The shared vector (also in ConnectionModeTest.kt) and the Bluetooth "off" payload, parsed, never searched (review L-2).
    func testTheSharedPayloadVectorAndOffParse() {
        XCTAssertEqual(parseConnectionMode(Data(#"{"mode":"disconnected","changedAt":1735300000000}"#.utf8)), .init(mode: .disconnected, changedAt: 1_735_300_000_000))
        XCTAssertTrue(parseTurnedOff(Data(#"{"status":"off"}"#.utf8)))
        XCTAssertFalse(parseTurnedOff(Data(#"{"mode":"automatic","note":"off"}"#.utf8)))
        XCTAssertNil(parseConnectionMode(Data(#"{"status":"off"}"#.utf8)))
    }
}
