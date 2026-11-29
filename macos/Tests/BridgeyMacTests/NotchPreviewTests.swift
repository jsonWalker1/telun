import XCTest
@testable import BridgeyMac

/// The notch's file preview opens on purpose (Space), browses with ←/→ and closes with Space or Esc.
@MainActor
final class NotchPreviewTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/tmp/a.jpg"), b = URL(fileURLWithPath: "/tmp/b.pdf")

    /// TLN-0025: Space opens macOS Quick Look over the received files, at the hovered one (else the first).
    func testSpaceOpensQuickLookAtTheHoveredFileElseTheFirst() {
        let model = NotchOverviewModel()
        var shown: [([URL], Int)] = []
        model.onQuickLook = { shown.append(($0, $1)) }
        model.files = [a, b]
        XCTAssertTrue(model.handleKey(49))
        model.hoveredURL = b
        XCTAssertTrue(model.handleKey(49))
        XCTAssertEqual(shown.map(\.0), [[a, b], [a, b]])
        XCTAssertEqual(shown.map(\.1), [0, 1])
        XCTAssertNil(model.previewURL, "the small in-notch preview is not used for Space")
    }

    func testSpaceInAnInNotchPreviewOpensQuickLookAtThatFile() {
        let model = NotchOverviewModel()
        var index: Int?
        model.onQuickLook = { index = $1 }
        model.files = [a, b]
        model.previewURL = b
        XCTAssertTrue(model.handleKey(49))
        XCTAssertEqual(index, 1)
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
