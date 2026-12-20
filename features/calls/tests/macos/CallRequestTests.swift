import XCTest
@testable import BridgeyMac

final class CallRequestTests: XCTestCase {
    func testUsualFormattingIsStripped() {
        XCTAssertEqual(normalizedPhoneNumber(" +7 (999) 123-45-67 "), "+79991234567")
        XCTAssertEqual(normalizedPhoneNumber("12345"), "12345")
        XCTAssertEqual(normalizedPhoneNumber("602.123.456"), "602123456")
        XCTAssertEqual(normalizedPhoneNumber("\n+420 602 123 456\t"), "+420602123456")
    }

    func testCodesAndLettersAreNotNumbers() {
        XCTAssertNil(normalizedPhoneNumber("*100#"))
        XCTAssertNil(normalizedPhoneNumber("+1 555 CALL-NOW"))
        XCTAssertNil(normalizedPhoneNumber("123;456"))
        XCTAssertNil(normalizedPhoneNumber("123,456"))
    }

    func testTheLengthIsThreeToFifteenDigits() {
        XCTAssertNil(normalizedPhoneNumber("12"))
        XCTAssertEqual(normalizedPhoneNumber("123"), "123")
        XCTAssertEqual(normalizedPhoneNumber("123456789012345"), "123456789012345")
        XCTAssertNil(normalizedPhoneNumber("1234567890123456"))
        XCTAssertNil(normalizedPhoneNumber(""))
    }

    func testThePlusBelongsOnlyAtTheStart() {
        XCTAssertNil(normalizedPhoneNumber("7 +999 123"))
        XCTAssertNil(normalizedPhoneNumber("++420602123456"))
        XCTAssertNil(normalizedPhoneNumber("420+602123456"))
    }

    func testOnlyAsciiDigitsCount() {
        XCTAssertNil(normalizedPhoneNumber("١٢٣٤٥"))
        XCTAssertNil(normalizedPhoneNumber("１２３４５"))
    }

    func testColdLaunchCallWaitsForConnectionAndFeatureNegotiation() {
        XCTAssertFalse(pendingPhoneCallCanDispatch(isConnected: false, featureStateReceived: false))
        XCTAssertFalse(pendingPhoneCallCanDispatch(isConnected: false, featureStateReceived: true))
        XCTAssertFalse(pendingPhoneCallCanDispatch(isConnected: true, featureStateReceived: false))
        XCTAssertTrue(pendingPhoneCallCanDispatch(isConnected: true, featureStateReceived: true))
    }
}
