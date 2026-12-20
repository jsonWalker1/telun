import XCTest
@testable import BridgeyMac

final class InvalidMessageBudgetTests: XCTestCase {
    private let start: TimeInterval = 1_000_000

    func testAFewDroppedMessagesNeverEndTheSession() {
        var budget = InvalidMessageBudget()
        for i in 0..<InvalidMessageBudget.limit {
            XCTAssertFalse(budget.spend(at: start + Double(i)))
        }
    }

    func testOneMoreThanTheLimitInsideTheWindowEndsIt() {
        var budget = InvalidMessageBudget()
        for _ in 0..<InvalidMessageBudget.limit { _ = budget.spend(at: start) }
        XCTAssertTrue(budget.spend(at: start + 1))
    }

    func testOldDroppedMessagesFallOutOfTheWindow() {
        var budget = InvalidMessageBudget()
        for _ in 0..<InvalidMessageBudget.limit { _ = budget.spend(at: start) }
        let later = start + InvalidMessageBudget.window + 1
        XCTAssertFalse(budget.spend(at: later), "a slow trickle over a long session is not a flood")
    }

    func testTheWindowEdgeIsInclusive() {
        var budget = InvalidMessageBudget()
        for _ in 0..<InvalidMessageBudget.limit { _ = budget.spend(at: start) }
        XCTAssertTrue(budget.spend(at: start + InvalidMessageBudget.window), "exactly at the window edge the old ones still count")
    }
}
