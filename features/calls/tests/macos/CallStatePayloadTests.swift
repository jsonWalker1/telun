import XCTest
@testable import BridgeyMac

final class CallStatePayloadTests: XCTestCase {
    private func call(version: Int = 1, id: String = UUID().uuidString, state: String = "ringing",
                      name: String = "Anna", number: String = "+420123456789") -> CallStatePayload {
        CallStatePayload(version: version, callId: id, state: state, callerName: name, callerNumber: number)
    }

    func testAnOrdinaryCallIsUsable() {
        XCTAssertTrue(call().isUsable)
    }

    func testAnotherVersionIsNotUsable() {
        XCTAssertFalse(call(version: 2).isUsable)
    }

    func testTheCallIdMustBeAUUID() {
        XCTAssertFalse(call(id: "not-a-uuid").isUsable)
    }

    func testAnUnknownStateIsNotUsable() {
        XCTAssertFalse(call(state: "levitating").isUsable)
    }

    func testTheCallerIsBoundedInBytes() {
        XCTAssertTrue(call(name: String(repeating: "a", count: 128), number: String(repeating: "1", count: 64)).isUsable)
        XCTAssertFalse(call(name: String(repeating: "a", count: 129)).isUsable)
        XCTAssertFalse(call(number: String(repeating: "1", count: 65)).isUsable)
        XCTAssertFalse(call(name: String(repeating: "é", count: 65)).isUsable)   // 130 bytes
    }
}
