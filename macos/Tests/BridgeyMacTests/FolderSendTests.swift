import XCTest
@testable import BridgeyMac

/// Sending a folder (ux 2026-11-22): every file with its folder path; hidden files and links stay.
final class FolderSendTests: XCTestCase {
    func testEveryFileGoesWithItsFolderPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let holiday = root.appendingPathComponent("Holiday", isDirectory: true)
        let day = holiday.appendingPathComponent("Day 1", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a".utf8).write(to: holiday.appendingPathComponent("plan.txt"))
        try Data("b".utf8).write(to: day.appendingPathComponent("photo.jpg"))
        try Data("c".utf8).write(to: holiday.appendingPathComponent(".DS_Store"))
        try FileManager.default.createSymbolicLink(at: holiday.appendingPathComponent("link.txt"), withDestinationURL: holiday.appendingPathComponent("plan.txt"))

        guard case let .files(items) = FolderSend.plan(holiday) else { return XCTFail("expected files") }
        XCTAssertEqual(Set(items.map { "\($0.folder)/\($0.url.lastPathComponent)" }), ["Holiday/plan.txt", "Holiday/Day 1/photo.jpg"])
    }

    func testAnEmptyFolderIsSaidSo() throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        XCTAssertEqual(FolderSend.plan(empty), .empty)
    }
}

final class FolderSendLeftoverTests: XCTestCase {
    func testLeftoverZipsAndExportsGoAndNothingElse() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("leftover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for name in ["Telun-folder-1", "Telun-export-2", "Keep-me"] {
            try FileManager.default.createDirectory(at: tmp.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        FolderSend.removeLeftoverCopies(in: tmp)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tmp.path), ["Keep-me"])
    }
}
