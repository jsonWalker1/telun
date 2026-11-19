import XCTest
@testable import BridgeyMac

/// Notch N3: call phase, which buttons go where, the timer, and the end of a call.
final class NotchCallTests: XCTestCase {
    private func call(_ type: String, actions: [String] = []) -> RemoteCallStatus {
        RemoteCallStatus(notificationID: "n", deviceID: "p", applicationName: "Phone", caller: "Jana Nováková",
                         detail: "mobile", type: type, actions: actions.enumerated().map { RemoteCallAction(id: "a\($0.offset)", title: $0.element) },
                         source: .notification)
    }

    func testThePhaseFollowsTheCallType() {
        XCTAssertEqual(NotchCall.phase(call("incoming")), .ringing)
        XCTAssertEqual(NotchCall.phase(call("ongoing")), .active)
        XCTAssertEqual(NotchCall.phase(nil), .none)
    }

    func testDeclineAndAnswerAreFoundByMeaningNotPosition() {
        let parts = NotchCall.split(call("incoming", actions: ["Decline", "Answer", "Reply with message"]).actions)
        XCTAssertEqual(parts.decline?.title, "Decline")
        XCTAssertEqual(parts.answer?.title, "Answer")
        XCTAssertEqual(parts.others.map(\.title), ["Reply with message"])
        let whatsapp = NotchCall.split(call("incoming", actions: ["Reject", "Accept"]).actions)
        XCTAssertEqual(whatsapp.decline?.title, "Reject")
        XCTAssertEqual(whatsapp.answer?.title, "Accept")
    }

    func testEndingActionsAreRed() {
        XCTAssertTrue(NotchCall.isEnd("Hang up"))
        XCTAssertTrue(NotchCall.isEnd("Decline"))
        XCTAssertFalse(NotchCall.isEnd("Speaker"))
    }

    func testAClickInTheFirst300msOfRingingIsIgnored() {
        let start = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(NotchCall.acceptsClick(ringingSince: start, now: start.addingTimeInterval(0.1)))
        XCTAssertTrue(NotchCall.acceptsClick(ringingSince: start, now: start.addingTimeInterval(0.35)))
        XCTAssertTrue(NotchCall.acceptsClick(ringingSince: nil, now: start))
    }

    func testTheTimerReadsLikeACallTimer() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(NotchCall.elapsed(since: start, now: start.addingTimeInterval(65)), "1:05")
        XCTAssertEqual(NotchCall.elapsed(since: start, now: start.addingTimeInterval(3725)), "1:02:05")
        XCTAssertEqual(NotchCall.elapsed(since: start, now: start.addingTimeInterval(-3)), "0:00")
    }

    func testAnEndedOrMissedCallIsAMoment() {
        var new = AppState()
        new.finishedCall = FinishedRemoteCall(identity: "i", caller: "Jana", applicationName: "Phone", outcome: .missed)
        XCTAssertEqual(NotchEvents.diff(from: AppState(), to: new), [.callEnded(title: "Missed call", who: "Jana")])
        XCTAssertEqual(NotchEvents.diff(from: new, to: new), [])
        XCTAssertEqual(NotchCompactContent(.callEnded(title: "Call ended", who: "Jana")).transient, .ended)
    }

    func testRingingAndACallKeepTheirPlaceAboveEverything() {
        var inputs = NotchInputs(call: .ringing, drag: .over, overviewOpen: false, transient: .ended, transferring: true)
        XCTAssertEqual(inputs.resolve, .ringing)
        inputs.call = .none
        XCTAssertEqual(inputs.resolve, .drop, "the drop target sits above transients")
    }
}
