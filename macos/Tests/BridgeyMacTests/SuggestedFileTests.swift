import XCTest
@testable import BridgeyMac

/// "Send the file you're working on" (ux 2026-11-22): only the user's own plain, recent files.
final class SuggestedFileTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, age: TimeInterval = 0) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("cv".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    func testARecentPlainFileIsSuggested() throws {
        let cv = try file("CV_2026.pdf", age: 180)
        let found = FileSuggester.suggestable(cv, appName: "Preview", excluding: [], anyAge: false)
        XCTAssertEqual(found?.name, "CV_2026.pdf")
        XCTAssertEqual(found.map { FileSuggester.subtitle($0) }?.hasPrefix("Open in Preview · "), true)
        XCTAssertTrue(found.map { FileSuggester.subtitle($0) }?.hasSuffix("edited 3 min ago") == true)
    }

    func testOldFilesOnlyWhenOpen() throws {
        let old = try file("notes.txt", age: 3 * 3600)
        XCTAssertNil(FileSuggester.suggestable(old, appName: nil, excluding: [], anyAge: false))
        XCTAssertNotNil(FileSuggester.suggestable(old, appName: "TextEdit", excluding: [], anyAge: true), "an open document at any age")
    }

    func testFoldersPackagesAppsAndReceivedFilesAreNot() throws {
        let received = folder.appendingPathComponent("Bridgey", isDirectory: true)
        try FileManager.default.createDirectory(at: received, withIntermediateDirectories: true)
        let fromPhone = received.appendingPathComponent("photo.jpg")
        try Data().write(to: fromPhone)
        XCTAssertNil(FileSuggester.suggestable(fromPhone, appName: nil, excluding: [received], anyAge: true), "a file the phone sent")
        XCTAssertNil(FileSuggester.suggestable(received, appName: nil, excluding: [], anyAge: true), "a folder")
        let hidden = try file(".secret")
        XCTAssertNil(FileSuggester.suggestable(hidden, appName: nil, excluding: [], anyAge: true), "a hidden file")
    }

    func testAPagesDocumentGoesAsWord() throws {
        let doc = folder.appendingPathComponent("CV.pages", isDirectory: true)
        try FileManager.default.createDirectory(at: doc, withIntermediateDirectories: true)
        try XCTSkipUnless((try? doc.resourceValues(forKeys: [.isPackageKey]).isPackage) == true, "Pages's document type isn't registered here")
        let found = try XCTUnwrap(FileSuggester.suggestable(doc, appName: "Pages", excluding: [], anyAge: true))
        XCTAssertEqual(found.export?.fileExtension, "docx")
        XCTAssertEqual(found.sentName, "CV.docx")
        XCTAssertTrue(FileSuggester.subtitle(found).contains("sends a Word copy"))
    }

    func testICloudDriveIsAllowedButTheRestOfLibraryIsNot() throws {
        let cloud = folder.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        let caches = folder.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        let inCloud = cloud.appendingPathComponent("CV.pdf")
        let inCaches = caches.appendingPathComponent("cache.pdf")
        try Data("x".utf8).write(to: inCloud)
        try Data("x".utf8).write(to: inCaches)
        XCTAssertNotNil(FileSuggester.suggestable(inCloud, appName: nil, excluding: [], anyAge: false))
        XCTAssertNil(FileSuggester.suggestable(inCaches, appName: nil, excluding: [], anyAge: false))
    }

    func testTheNewestEditedFileIsFoundByWalkingNotSpotlight() throws {
        let received = folder.appendingPathComponent("Bridgey", isDirectory: true)
        let docs = folder.appendingPathComponent("Documents/Work", isDirectory: true)
        try FileManager.default.createDirectory(at: received, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: received.appendingPathComponent("from-phone.jpg"))
        let older = docs.appendingPathComponent("old.pdf")
        try Data("x".utf8).write(to: older)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: older.path)
        let newest = docs.appendingPathComponent("CV.docx")
        try Data("x".utf8).write(to: newest)
        XCTAssertEqual(FileSuggester.newest(in: [folder], excluding: [received], limit: 3).map(\.name), ["CV.docx", "old.pdf"],
                       "newest first; a phone's files never")
    }
}

final class WebcamStatusTests: XCTestCase {
    func testReadsAStateAndBoundsWhatThePhoneSends() {
        let status = WebcamStatus(payload: ["version": 1, "state": "paused", "lens": "3×", "lenses": ["0.6×", "1×", "3×", "Front"],
                                            "notice": String(repeating: "x", count: 500)], deviceID: "p")
        XCTAssertEqual(status?.state, .paused)
        XCTAssertEqual(status?.lenses.count, 4)
        XCTAssertEqual(status?.notice?.count, 140)
        XCTAssertTrue(status?.isActive == true)
        XCTAssertNil(WebcamStatus(payload: ["version": 2, "state": "on"], deviceID: "p"))
        XCTAssertNil(WebcamStatus(payload: ["version": 1, "state": "recording"], deviceID: "p"))
    }
}
