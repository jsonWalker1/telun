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
        XCTAssertTrue(source.contains("self?.announceSleep()"))
        XCTAssertTrue(source.contains("self?.systemSleeping = false"))
        // The retries skipped while asleep do not count after the wake (hardware 2026-12-28).
        XCTAssertTrue(source.contains("self?.reconnectAttempts.removeAll()"))
        // Reviews 2026-12-28: a received code or password is cleared at sleep and at quit.
        XCTAssertEqual(source.components(separatedBy: "sensitiveClipboardExpiry.clearPending()").count - 1, 2)
    }
}
