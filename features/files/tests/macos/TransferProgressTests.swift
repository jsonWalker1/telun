import XCTest
@testable import BridgeyMac

final class TransferProgressTests: XCTestCase {
    func testALineIsNotBuiltMoreThanFourTimesASecondUnlessForcedOrComplete() {
        var progress = TransferProgress(totalBytes: 1_000_000, now: 100)
        XCTAssertNil(progress.status(transferred: 10_000, now: 100.1))
        XCTAssertNotNil(progress.status(transferred: 10_000, force: true, now: 100.1))
        XCTAssertNotNil(progress.status(transferred: 1_000_000, now: 100.2), "the end always shows")
    }

    func testThePercentTheSizesAndTheEtaAreInTheLine() throws {
        var progress = TransferProgress(totalBytes: 2_000_000, now: 0)
        let line = try XCTUnwrap(progress.status(transferred: 1_000_000, now: 1))
        XCTAssertTrue(line.hasPrefix("50% · "), line)
        XCTAssertTrue(line.contains("/s · 1 sec left"), line)
    }

    func testBeforeAnySpeedIsKnownTheEtaIsCalculating() throws {
        var progress = TransferProgress(totalBytes: 1_000, now: 5)
        let line = try XCTUnwrap(progress.status(transferred: 0, force: true, now: 5))
        XCTAssertTrue(line.hasSuffix("calculating… left"), line)
    }

    func testAnEmptyFileIsHundredPercentAndALongWaitIsShownInHours() throws {
        var empty = TransferProgress(totalBytes: 0, now: 0)
        XCTAssertTrue(try XCTUnwrap(empty.status(transferred: 0, now: 1)).hasPrefix("100% · "))
        var slow = TransferProgress(totalBytes: 10_000_000_000, now: 0)
        let line = try XCTUnwrap(slow.status(transferred: 1_000_000, now: 1))
        XCTAssertTrue(line.contains(" h "), line)
    }
}
