import AppKit
import XCTest
@testable import BridgeyMac

/// Passwords are never sent; recently received files are newest first and bounded.
final class ClipboardSensitivityTests: XCTestCase {
    func testConcealedItemsArePasswords() {
        XCTAssertTrue(ClipboardSensitivity.isConcealed([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")]))
        XCTAssertFalse(ClipboardSensitivity.isConcealed([.string, .html]))
    }

    func testRecentFilesAreNewestFirstWithoutDuplicatesAndBounded() {
        let at = Date()
        var list: [RecentFile] = []
        for i in 0..<7 { list = RecentFiles.adding(RecentFile(url: URL(fileURLWithPath: "/tmp/f\(i)"), from: "S23", at: at), to: list) }
        XCTAssertEqual(list.map(\.name), ["f6", "f5", "f4", "f3", "f2"])
        list = RecentFiles.adding(RecentFile(url: URL(fileURLWithPath: "/tmp/f3"), from: "S23", at: at), to: list)
        XCTAssertEqual(list.map(\.name), ["f3", "f6", "f5", "f4", "f2"], "a file received again moves to the top")
        XCTAssertEqual(RecentFiles.existing(list), [], "files no longer on disk drop out")
    }
}
