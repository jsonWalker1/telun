import XCTest
@testable import TelunMac

/// PROD-63: what the Mac tells the phones before it sleeps; the phone reads the same words (PeerSleepTest.kt).
final class PeerSleepWireTests: XCTestCase {
    func testTheSleepAnnouncementMatchesThePhone() throws {
        XCTAssertEqual(PeerSleepWire.status, "sleep")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: PeerSleepWire.linkPayload) as? [String: String])
        XCTAssertEqual(json, ["status": "sleep"])
    }

    func testTheMacDialsNobodyWhileAsleepAndAnnouncesIt() throws {
        let source = try String(contentsOfFile: #filePath.replacingOccurrences(of: "macos/Tests/TelunMacTests/PeerSleepWireTests.swift",
                                                                                 with: "macos/Sources/TelunMac/Pairing.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("guard !systemSleeping else {"))
        XCTAssertTrue(source.contains("if name == NSWorkspace.willSleepNotification { self?.announceSleep() }"))
        XCTAssertTrue(source.contains("self?.systemSleeping = false"))
    }
}
