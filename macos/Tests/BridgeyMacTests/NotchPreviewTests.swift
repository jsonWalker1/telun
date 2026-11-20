import XCTest
@testable import BridgeyMac

/// The notch's file preview opens on purpose (Space), browses with ←/→ and closes with Space or Esc.
@MainActor
final class NotchPreviewTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/tmp/a.jpg"), b = URL(fileURLWithPath: "/tmp/b.pdf")

    func testSpacePreviewsTheHoveredFileElseTheFirstAndClosesAgain() {
        let model = NotchOverviewModel()
        model.files = [a, b]
        XCTAssertTrue(model.handleKey(49))
        XCTAssertEqual(model.previewURL, a)
        XCTAssertTrue(model.handleKey(49))
        XCTAssertNil(model.previewURL)
        model.hoveredURL = b
        _ = model.handleKey(49)
        XCTAssertEqual(model.previewURL, b)
    }

    func testArrowsBrowseWithinTheListAndEscClosesOnlyThePreview() {
        let model = NotchOverviewModel()
        model.files = [a, b]
        XCTAssertFalse(model.handleKey(124), "no preview: arrows are not ours")
        model.previewURL = a
        _ = model.handleKey(124)
        XCTAssertEqual(model.previewURL, b)
        _ = model.handleKey(124)
        XCTAssertEqual(model.previewURL, b, "stays on the last file")
        _ = model.handleKey(123)
        XCTAssertEqual(model.previewURL, a)
        XCTAssertTrue(model.handleKey(53))
        XCTAssertNil(model.previewURL)
        XCTAssertFalse(model.handleKey(53), "the next Esc closes the overview")
    }

    func testNoFilesNoPreview() {
        XCTAssertFalse(NotchOverviewModel().handleKey(49))
    }
}

final class NotchTimeTests: XCTestCase {
    func testShortTimesReadAtAGlance() {
        let now = Date()
        XCTAssertEqual(NotchTime.short(now.addingTimeInterval(-20), now: now), "now")
        XCTAssertEqual(NotchTime.short(now.addingTimeInterval(-5 * 60), now: now), "5m")
        XCTAssertEqual(NotchTime.short(now.addingTimeInterval(-6 * 86_400), now: now).count, 3, "a weekday like Tue")
    }
}
