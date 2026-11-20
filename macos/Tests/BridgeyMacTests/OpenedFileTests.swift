import XCTest
@testable import BridgeyMac

/// Security review SE-3: a file is sent from one descriptor opened without following symlinks.
final class OpenedFileTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testARegularFileOpens() throws {
        let file = dir.appendingPathComponent("a.txt")
        try Data("hi".utf8).write(to: file)
        XCTAssertEqual(try OpenedFile.regular(file).readToEnd(), Data("hi".utf8))
    }

    func testASymlinkIsRefusedEvenToARegularFile() throws {
        let target = dir.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: target)
        let link = dir.appendingPathComponent("photo.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try OpenedFile.regular(link))
    }

    func testAFolderIsRefused() {
        XCTAssertThrowsError(try OpenedFile.regular(dir))
    }
}
