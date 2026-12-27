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
}
