import XCTest
@testable import BridgeyMac

/// TLS-30: a device that forgot this Mac. Mirrors Android's ForgottenThereTest.
final class ForgottenThereTests: XCTestCase {
    private let phone = "10000000-0000-4000-8000-00000000000a"
    private let other = "20000000-0000-4000-8000-00000000000b"

    func testRefusalsGiveOnlyAHintAndOnlyAfterTheThresholdTheDialsGoOn() {
        var state = ForgottenThere()
        for _ in 1..<ForgottenThere.refusalsForHint { XCTAssertFalse(state.dialRefused(phone)) }
        XCTAssertTrue(state.suspected.isEmpty)
        XCTAssertTrue(state.dialRefused(phone), "the hint appears at the threshold")
        XCTAssertFalse(state.dialRefused(phone), "and only once")
        XCTAssertEqual(state.suspected, [phone])
        XCTAssertTrue(state.confirmed.isEmpty)
        XCTAssertTrue(state.mayDial(phone), "anyone can refuse a connection: a refusal never stops the dials")
        XCTAssertTrue(state.suspected.isDisjoint(with: [other]))
    }

    func testTheNoticeConfirmsReplacesTheHintAndStopsTheDials() {
        var state = ForgottenThere()
        for _ in 0..<ForgottenThere.refusalsForHint { _ = state.dialRefused(phone) }
        XCTAssertTrue(state.notice(phone))
        XCTAssertFalse(state.notice(phone), "a repeated notice changes nothing")
        XCTAssertEqual(state.confirmed, [phone])
        XCTAssertTrue(state.suspected.isEmpty)
        XCTAssertFalse(state.mayDial(phone))
        XCTAssertTrue(state.mayDial(other), "only that device")
        XCTAssertFalse(state.dialRefused(phone), "no hint on top of the notice")
        XCTAssertTrue(state.suspected.isEmpty)
    }

    func testAuthenticatingAgainOrForgettingHereClearsEverythingIncludingTheCount() {
        var state = ForgottenThere()
        _ = state.notice(phone)
        for _ in 1..<ForgottenThere.refusalsForHint { _ = state.dialRefused(other) }
        state.clear(phone); state.clear(other)
        XCTAssertEqual(state, ForgottenThere())
        XCTAssertTrue(state.mayDial(phone))
        XCTAssertFalse(state.dialRefused(other), "the count started again")
    }

    // MARK: PendingForgets (security review S3, code review F4)

    func testOneWaitingForgetPerDeviceAndItRunsWhileTheTrustIsUnchanged() {
        var pending = PendingForgets()
        XCTAssertTrue(pending.begin(phone, generation: 3))
        XCTAssertFalse(pending.begin(phone, generation: 3), "a second click while it waits does nothing")
        XCTAssertTrue(pending.begin(other, generation: 1))
        XCTAssertEqual(pending.finish(phone, generation: 3), .run)
        XCTAssertEqual(pending.finish(phone, generation: 3), .notWaiting, "it runs once")
    }

    func testANewPairingInTheMeantimeIsNotRemovedByTheOldForget() {
        var pending = PendingForgets()
        XCTAssertTrue(pending.begin(phone, generation: 3))
        XCTAssertEqual(pending.finish(phone, generation: 4), .superseded)
        XCTAssertTrue(pending.waiting.isEmpty)
    }
}
