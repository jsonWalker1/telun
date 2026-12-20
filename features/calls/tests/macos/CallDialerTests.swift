import XCTest
@testable import BridgeyMac

@MainActor
final class CallDialerTests: XCTestCase {
    /// Timers that run only when the test says so.
    private final class Clock {
        private var timers: [(id: Int, due: TimeInterval, action: @MainActor () -> Void)] = []
        private var next = 0
        private(set) var now: TimeInterval = 0

        func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
            let id = next
            next += 1
            timers.append((id, now + delay, action))
            return { [weak self] in self?.timers.removeAll { $0.id == id } }
        }

        @MainActor func advance(_ seconds: TimeInterval) {
            now += seconds
            let due = timers.filter { $0.due <= now }
            timers.removeAll { $0.due <= now }
            due.forEach { $0.action() }
        }
    }

    private var clock = Clock()
    private var shown: [String?] = []
    private lazy var dialer = CallDialer(schedule: { [clock] in clock.schedule($0, $1) }, onStatus: { [unowned self] in shown.append($0) })

    func testABriefMessageFades() {
        dialer.showBriefly("Hi")
        XCTAssertEqual(dialer.status, "Hi")
        clock.advance(CallDialer.transientSeconds - 1)
        XCTAssertEqual(dialer.status, "Hi")
        clock.advance(1)
        XCTAssertNil(dialer.status)
    }

    func testANewMessageRestartsTheFade() {
        dialer.showBriefly("A")
        clock.advance(4)
        dialer.showBriefly("B")
        clock.advance(4)
        XCTAssertEqual(dialer.status, "B")
        clock.advance(2)
        XCTAssertNil(dialer.status)
    }

    func testAnAnswerFromTheRightPhoneEndsTheWait() {
        dialer.requestSent(id: "m1", to: "phone")
        XCTAssertEqual(dialer.status, "Sending call request…")
        dialer.answered(kind: "calls.started", requestID: "m1", from: "phone")
        XCTAssertEqual(dialer.status, "Call started on Android")
        clock.advance(CallDialer.answerSeconds)
        XCTAssertNil(dialer.status, "the message faded and the answered request left no timeout behind")
    }

    func testAnswersFromElsewhereAreIgnored() {
        dialer.requestSent(id: "m1", to: "phone")
        dialer.answered(kind: "calls.started", requestID: "m1", from: "other")
        dialer.answered(kind: "calls.started", requestID: "m2", from: "phone")
        dialer.answered(kind: "calls.started", requestID: nil, from: "phone")
        XCTAssertEqual(dialer.status, "Sending call request…")
    }

    func testEachAnswerHasItsText() {
        for (kind, text) in [("calls.confirmation_required", "Confirm the call from the Android notification"),
                             ("calls.rejected", "Android rejected the call request")] {
            dialer.requestSent(id: "m", to: "p")
            dialer.answered(kind: kind, requestID: "m", from: "p")
            XCTAssertEqual(dialer.status, text)
        }
    }

    func testNoAnswerInTenSecondsSaysSo() {
        dialer.requestSent(id: "m1", to: "phone")
        clock.advance(CallDialer.answerSeconds)
        XCTAssertEqual(dialer.status, "Android did not confirm the call request")
        dialer.answered(kind: "calls.started", requestID: "m1", from: "phone")
        XCTAssertEqual(dialer.status, "Android did not confirm the call request", "a late answer is not ours any more")
    }

    func testAQueuedCallWaitsThenRunsWhenReady() {
        var ready = false
        var dialed: [String] = []
        dialer.queue("123", isReady: { ready }, dispatch: { dialed.append($0) })
        XCTAssertEqual(dialer.status, "Waiting for Android connection…")
        XCTAssertFalse(dialer.flush())
        ready = true
        XCTAssertTrue(dialer.flush())
        XCTAssertEqual(dialed, ["123"])
        XCTAssertFalse(dialer.flush(), "it runs once")
    }

    func testAQueuedCallRunsAtOnceWhenReady() {
        var dialed: [String] = []
        dialer.queue("123", isReady: { true }, dispatch: { dialed.append($0) })
        XCTAssertEqual(dialed, ["123"])
        XCTAssertNotEqual(dialer.status, "Waiting for Android connection…")
    }

    func testAQueuedCallGivesUpAfterThirtySeconds() {
        var dialed: [String] = []
        dialer.queue("123", isReady: { false }, dispatch: { dialed.append($0) })
        clock.advance(CallDialer.connectionSeconds)
        XCTAssertEqual(dialer.status, "Android did not connect in time")
        XCTAssertFalse(dialer.flush())
        XCTAssertTrue(dialed.isEmpty)
    }

    func testDroppingTheQueuedCallCancelsIt() {
        var dialed: [String] = []
        dialer.queue("123", isReady: { false }, dispatch: { dialed.append($0) })
        dialer.dropQueued()
        clock.advance(CallDialer.connectionSeconds)
        XCTAssertFalse(dialer.flush())
        XCTAssertTrue(dialed.isEmpty)
    }

    func testClearEndsTheWaitAndTheStatus() {
        dialer.requestSent(id: "m1", to: "phone")
        dialer.clear()
        XCTAssertNil(dialer.status)
        clock.advance(CallDialer.answerSeconds)
        XCTAssertNil(dialer.status)
    }
}
