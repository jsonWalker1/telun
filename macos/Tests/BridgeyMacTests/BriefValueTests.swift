import XCTest
@testable import BridgeyMac

@MainActor
final class BriefValueTests: XCTestCase {
    private var scheduled: [(delay: TimeInterval, action: @MainActor () -> Void, cancelled: Bool)] = []
    private var seen: [String?] = []

    private func makeValue() -> BriefValue<String> {
        BriefValue<String>(schedule: { [unowned self] delay, action in
            scheduled.append((delay, action, false))
            let index = scheduled.count - 1
            return { [unowned self] in scheduled[index].cancelled = true }
        }, onChange: { [unowned self] in seen.append($0) })
    }

    private func fire(_ index: Int) {
        if !scheduled[index].cancelled { scheduled[index].action() }
    }

    func testAShownValueGoesWhenItsTimeIsUp() {
        let brief = makeValue()
        brief.show("Pinging", for: 6)
        XCTAssertEqual(brief.value, "Pinging")
        XCTAssertEqual(scheduled.first?.delay, 6)
        fire(0)
        XCTAssertNil(brief.value)
        XCTAssertEqual(seen, ["Pinging", nil])
    }

    func testANewValueRestartsTheClock() {
        let brief = makeValue()
        brief.show("one", for: 6)
        brief.show("two", for: 6)
        fire(0)                         // the first timer was cancelled: it must not clear "two"
        XCTAssertEqual(brief.value, "two")
        fire(1)
        XCTAssertNil(brief.value)
    }

    func testAHeldValueStaysAndCancelsAPendingTimer() {
        let brief = makeValue()
        brief.show("brief", for: 6)
        brief.hold("held")
        fire(0)
        XCTAssertEqual(brief.value, "held")
    }

    func testClearEndsItAtOnce() {
        let brief = makeValue()
        brief.show("x", for: 6)
        brief.clear()
        XCTAssertNil(brief.value)
        fire(0)
        XCTAssertEqual(seen, ["x", nil])
    }
}
