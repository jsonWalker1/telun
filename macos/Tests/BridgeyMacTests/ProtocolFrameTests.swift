import Network
import XCTest
@testable import BridgeyMac

final class ProtocolFrameTests: XCTestCase {
    private func frame(kind: String = "features.update", session: String = "s") -> Data {
        Data(#"{"kind":"\#(kind)","sessionId":"\#(session)"}"#.utf8)
    }

    func testAWellFormedFrameDecodes() throws {
        XCTAssertEqual(try decodeProtocolMessage(frame()).kind, "features.update")
    }

    func testEmptyOversizeAndNonJsonFramesThrow() {
        XCTAssertThrowsError(try decodeProtocolMessage(Data()))
        XCTAssertThrowsError(try decodeProtocolMessage(Data(repeating: 0x78, count: maximumProtocolFrameBytes + 1)))
        XCTAssertThrowsError(try decodeProtocolMessage(Data("not json".utf8)))
        XCTAssertThrowsError(try decodeProtocolMessage(Data("{}".utf8)))
    }

    func testKindAndSessionAreBounded() {
        XCTAssertThrowsError(try decodeProtocolMessage(frame(kind: "")))
        XCTAssertThrowsError(try decodeProtocolMessage(frame(kind: String(repeating: "k", count: 65))))
        XCTAssertThrowsError(try decodeProtocolMessage(frame(session: "")))
        XCTAssertThrowsError(try decodeProtocolMessage(frame(session: String(repeating: "s", count: 129))))
        XCTAssertNoThrow(try decodeProtocolMessage(frame(kind: String(repeating: "k", count: 64), session: String(repeating: "s", count: 128))))
    }
}

final class TransportDiagnosticsTests: XCTestCase {
    func testLocalNetworkRefusalIsRecognised() {
        XCTAssertTrue(localNetworkPermissionDenied(.posix(.EACCES)))
        XCTAssertTrue(localNetworkPermissionDenied(.dns(-65570)))
        XCTAssertFalse(localNetworkPermissionDenied(.posix(.ECONNREFUSED)))
        XCTAssertFalse(localNetworkPermissionDenied(.dns(-1)))
    }

    func testEveryStateHasAShortToken() {
        XCTAssertEqual(transportStateToken(.setup), "setup")
        XCTAssertEqual(transportStateToken(.preparing), "preparing")
        XCTAssertEqual(transportStateToken(.ready), "ready")
        XCTAssertEqual(transportStateToken(.cancelled), "cancelled")
        XCTAssertEqual(transportStateToken(.failed(.posix(.ECONNRESET))), "failed", "never the error text")
        XCTAssertEqual(transportStateToken(.waiting(.posix(.ENETDOWN))), "waiting")
    }
}
