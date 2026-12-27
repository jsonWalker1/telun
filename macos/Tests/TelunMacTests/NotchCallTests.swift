import XCTest
@testable import TelunMac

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

    func testTitlesInThePhonesLanguageFallBackToTheOrder() {
        let czech = NotchCall.split(call("incoming", actions: ["Odmítnout", "Přijmout"]).actions)
        XCTAssertEqual(czech.decline?.title, "Odmítnout")
        XCTAssertEqual(czech.answer?.title, "Přijmout")
        XCTAssertTrue(NotchCall.split(call("incoming", actions: ["Ztlumit"]).actions).answer == nil,
                      "one unknown action is not guessed into a button")
        XCTAssertTrue(NotchCall.split(call("incoming", actions: ["Ztlumit"]).actions).decline == nil)
    }

    func testHangUpStandsInForAMissingDecline() {
        // HW 2026-12-27: a Samsung call the phone could not tell from ringing had only Hang Up; no button showed.
        let parts = NotchCall.split(call("incoming", actions: ["Hang Up"]).actions)
        XCTAssertEqual(parts.decline?.title, "Hang Up")
        XCTAssertNil(parts.answer)
        XCTAssertTrue(parts.others.isEmpty)
        XCTAssertNil(NotchCall.split(call("incoming", actions: ["Send message"]).actions).decline, "only Hang Up stands in")
    }

    func testANewRingingCallGetsItsOwnGuardAndAnnouncement() {
        var timing = NotchCallTiming()
        let t0 = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(timing.observe(call("incoming"), now: t0))
        XCTAssertFalse(timing.observe(call("incoming"), now: t0.addingTimeInterval(1)), "the same call is announced once")
        XCTAssertEqual(timing.ringingSince, t0)
        var other = call("incoming")
        other = RemoteCallStatus(notificationID: "m", deviceID: "q", applicationName: other.applicationName, caller: "Petr",
                                 detail: "", type: "incoming", actions: [], source: .notification)
        XCTAssertTrue(timing.observe(other, now: t0.addingTimeInterval(2)), "another call rings: announced again")
        XCTAssertEqual(timing.ringingSince, t0.addingTimeInterval(2), "and its own 300 ms guard")
    }

    func testTheTimerSurvivesAndStartsWhenTheCallIsAnswered() {
        var timing = NotchCallTiming()
        let t0 = Date(timeIntervalSince1970: 0)
        _ = timing.observe(call("incoming"), now: t0)
        _ = timing.observe(call("ongoing"), now: t0.addingTimeInterval(5))
        XCTAssertEqual(timing.activeSince, t0.addingTimeInterval(5))
        XCTAssertNil(timing.ringingSince)
        _ = timing.observe(call("ongoing"), now: t0.addingTimeInterval(60))
        XCTAssertEqual(timing.activeSince, t0.addingTimeInterval(5), "updates of the same call keep the start")
        _ = timing.observe(nil, now: t0.addingTimeInterval(61))
        XCTAssertEqual(timing, NotchCallTiming())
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

    // UX 2026-11-26: the caller is a name when known, else the whole number, grouped.
    func testTheCallerIsANameOrAWholeGroupedNumber() {
        XCTAssertEqual(NotchCall.formattedNumber("+420777123456"), "+420 777 123 456")
        XCTAssertEqual(NotchCall.formattedNumber("777123456"), "777 123 456")
        XCTAssertEqual(NotchCall.formattedNumber("+44 20 7946 0958"), "+44 20 7946 0958", "the phone's own grouping stays")
        XCTAssertEqual(NotchCall.formattedNumber("1234"), "1234", "short codes stay as they are")
        XCTAssertFalse(NotchCall.isNumber("Jana Nováková"))
        let byNumber = RemoteCallStatus(notificationID: "n", deviceID: "d", applicationName: "Phone", caller: "+420777123456",
                                        detail: "", type: "incoming", actions: [], source: .notification)
        XCTAssertEqual(NotchCall.caller(byNumber, contactName: nil), .init(title: "+420 777 123 456", number: nil, titleIsNumber: true))
        XCTAssertEqual(NotchCall.caller(byNumber, contactName: "Jana"), .init(title: "Jana", number: "+420 777 123 456", titleIsNumber: false))
        let named = RemoteCallStatus(notificationID: "n", deviceID: "d", applicationName: "Phone", caller: "Petr",
                                     detail: "+420604000111", type: "ongoing", actions: [], source: .telecom)
        XCTAssertEqual(NotchCall.caller(named, contactName: nil), .init(title: "Petr", number: "+420 604 000 111", titleIsNumber: false))
    }
}
