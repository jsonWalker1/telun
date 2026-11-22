import AppKit
import XCTest
@testable import BridgeyMac

/// Passwords are never sent; recently received files are newest first and bounded.
final class ClipboardSensitivityTests: XCTestCase {
    func testConcealedItemsArePasswords() {
        XCTAssertTrue(ClipboardSensitivity.isConcealed([.string, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")]))
        XCTAssertFalse(ClipboardSensitivity.isConcealed([.string, .html]))
    }

    func testRecentFilesAreNewestFirstWithoutDuplicates() {
        let at = Date()
        var list: [RecentFile] = []
        for i in 0..<4 { list = RecentFiles.adding(RecentFile(url: URL(fileURLWithPath: "/tmp/f\(i)"), from: "S23", at: at), to: list) }
        XCTAssertEqual(list.map(\.name), ["f3", "f2", "f1", "f0"])
        list = RecentFiles.adding(RecentFile(url: URL(fileURLWithPath: "/tmp/f1"), from: "S23", at: at), to: list)
        XCTAssertEqual(list.map(\.name), ["f1", "f3", "f2", "f0"], "a file received again moves to the top")
        XCTAssertEqual(RecentFiles.existing(list), [], "files no longer on disk drop out")
    }

    func testFilesFromOnePhoneWithinTheWindowAreOneBatch() {
        let t0 = Date()
        func file(_ name: String, _ device: String, _ seconds: TimeInterval) -> RecentFile {
            RecentFile(url: URL(fileURLWithPath: "/tmp/\(name)"), from: device, at: t0.addingTimeInterval(seconds), deviceID: device)
        }
        var list: [RecentFile] = []
        for (name, device, at) in [("a.jpg", "s23", 0.0), ("b.jpg", "s23", 4), ("x.pdf", "tab", 5), ("c.jpg", "s23", 9), ("d.jpg", "s23", 30)] {
            list = RecentFiles.adding(file(name, device, at), to: list)
        }
        let groups = RecentFiles.groups(list)
        XCTAssertEqual(groups.map { $0.files.map(\.name) }, [["d.jpg"], ["x.pdf"], ["c.jpg", "b.jpg", "a.jpg"]],
                       "newest batch first by start; another phone in between does not split a batch; a gap starts a new one")
        XCTAssertEqual(groups[2].label, "3 photos")
        XCTAssertEqual(RecentFiles.label([URL(fileURLWithPath: "/tmp/a.jpg"), URL(fileURLWithPath: "/tmp/b.mov")]), "2 items")
        XCTAssertEqual(RecentFiles.label([URL(fileURLWithPath: "/tmp/a.jpg"), URL(fileURLWithPath: "/tmp/b.pdf")]), "2 files")
    }

    func testASlowBatchStaysOneWhileThePhoneIsStillSending() {
        let t0 = Date()
        var list: [RecentFile] = []
        for i in 0..<10 {
            let file = RecentFile(url: URL(fileURLWithPath: "/tmp/big\(i).jpg"), from: "S23", at: t0.addingTimeInterval(Double(i) * 25), deviceID: "s23")
            list = RecentFiles.adding(file, to: list, continuing: i > 0)
        }
        XCTAssertEqual(RecentFiles.groups(list).count, 1, "25 s per 60 MB photo, still one batch")
        list = RecentFiles.adding(RecentFile(url: URL(fileURLWithPath: "/tmp/later.jpg"), from: "S23", at: t0.addingTimeInterval(400), deviceID: "s23"), to: list)
        XCTAssertEqual(RecentFiles.groups(list).count, 2, "after the phone stopped sending, a later file starts a new batch")
    }

    func testTheOldestWholeBatchGoesOverTheLimit() {
        let t0 = Date()
        var list: [RecentFile] = []
        for i in 0..<60 { list = RecentFiles.adding(RecentFile(url: URL(fileURLWithPath: "/tmp/old\(i)"), from: "S23", at: t0, deviceID: "a"), to: list) }
        for i in 0..<50 { list = RecentFiles.adding(RecentFile(url: URL(fileURLWithPath: "/tmp/new\(i)"), from: "S23", at: t0.addingTimeInterval(60), deviceID: "a"), to: list) }
        XCTAssertEqual(list.count, 50, "the 60-file batch goes whole instead of being cut")
        XCTAssertTrue(list.allSatisfy { $0.name.hasPrefix("new") })
    }
}
