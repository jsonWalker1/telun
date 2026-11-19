import XCTest
import UserNotifications
@testable import BridgeyMac

/// M1: received files are marked like downloads and announced with one notification per batch.
final class ReceivedFilesTests: XCTestCase {
    private let a = ReceivedFilesBatch.File(url: URL(fileURLWithPath: "/tmp/a.pdf"), identity: "1:1")
    private let b = ReceivedFilesBatch.File(url: URL(fileURLWithPath: "/tmp/b.jpg"), identity: "1:2")

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testQuarantinePropertiesNameTheProductAsAnOtherDownload() {
        let properties = ReceivedFileMetadata.quarantineProperties()
        XCTAssertEqual(properties[kLSQuarantineAgentNameKey as String] as? String, ProductName.display)
        XCTAssertEqual(properties[kLSQuarantineTypeKey as String] as? String, kLSQuarantineTypeOtherDownload as String)
    }

    func testWhereFromsIsABinaryPlistWithOneString() throws {
        let data = try ReceivedFileMetadata.whereFromsData(deviceName: "Galaxy S23")
        XCTAssertEqual(data.prefix(6), Data("bplist".utf8))
        let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String]
        XCTAssertEqual(decoded, ["\(ProductName.display) — Galaxy S23"])
    }

    func testQuarantineSurvivesTheRenameToTheFinalName() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let partial = directory.appendingPathComponent("tool.command.bridgey-part")
        let final = directory.appendingPathComponent("tool.command")
        FileManager.default.createFile(atPath: partial.path, contents: Data("echo hi".utf8))

        try ReceivedFileMetadata.mark(partial, from: "Galaxy S23")
        try FileManager.default.moveItem(at: partial, to: final)

        let values = try final.resourceValues(forKeys: [.quarantinePropertiesKey])
        XCTAssertEqual(values.quarantineProperties?[kLSQuarantineAgentNameKey as String] as? String, ProductName.display)
        XCTAssertGreaterThan(getxattr(final.path, ReceivedFileMetadata.whereFromsAttribute, nil, 0, 0, 0), 0)
    }

    func testFilesFromOneDeviceWithinTheWindowShareOneNotification() {
        var ids = 0
        let next = { () -> String in ids += 1; return "id\(ids)" }
        let first = ReceivedFilesBatch.adding(a, deviceID: "p", at: 100, to: nil, identifier: next)
        let second = ReceivedFilesBatch.adding(b, deviceID: "p", at: 105, to: first, identifier: next)
        XCTAssertEqual(second.identifier, first.identifier)
        XCTAssertEqual(second.files, [a, b])
        XCTAssertEqual(second.title, "2 files")
        XCTAssertEqual(second.categoryIdentifier, ReceivedFilesBatch.revealCategory)
    }

    func testAnotherDeviceOrALateFileStartsANewNotification() {
        var ids = 0
        let next = { () -> String in ids += 1; return "id\(ids)" }
        let first = ReceivedFilesBatch.adding(a, deviceID: "p", at: 100, to: nil, identifier: next)
        XCTAssertNotEqual(ReceivedFilesBatch.adding(b, deviceID: "q", at: 101, to: first, identifier: next).identifier, first.identifier)
        XCTAssertNotEqual(ReceivedFilesBatch.adding(b, deviceID: "p", at: 111, to: first, identifier: next).identifier, first.identifier)
    }

    func testOneFileIsNamedAndOffersOpen() {
        let batch = ReceivedFilesBatch.adding(a, deviceID: "p", at: 1, to: nil)
        XCTAssertEqual(batch.title, "a.pdf")
        XCTAssertEqual(batch.body(deviceName: "Galaxy S23"), "From Galaxy S23")
        XCTAssertEqual(batch.categoryIdentifier, ReceivedFilesBatch.openableCategory)
        let single = ReceivedFilesBatch.categories.first { $0.identifier == ReceivedFilesBatch.openableCategory }
        let many = ReceivedFilesBatch.categories.first { $0.identifier == ReceivedFilesBatch.revealCategory }
        XCTAssertEqual(single?.actions.map(\.identifier), [ReceivedFilesBatch.showAction, ReceivedFilesBatch.openAction])
        XCTAssertEqual(many?.actions.map(\.identifier), [ReceivedFilesBatch.showAction])
    }

    func testAClickKeepsOnlyTheReceivedFilesNotSymlinksOrALaterFileWithTheSameName() throws {
        let directory = try temporaryDirectory()
        let real = directory.appendingPathComponent("real.txt")
        let link = directory.appendingPathComponent("link.txt")
        let reused = directory.appendingPathComponent("reused.txt")
        FileManager.default.createFile(atPath: real.path, contents: Data())
        FileManager.default.createFile(atPath: reused.path, contents: Data())
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let stale = try XCTUnwrap(ReceivedFilesBatch.File(reused))
        // The user deletes the file and a later file from another device gets the same name.
        try FileManager.default.removeItem(at: reused)
        FileManager.default.createFile(atPath: directory.appendingPathComponent("keep-inode-busy").path, contents: Data())
        FileManager.default.createFile(atPath: reused.path, contents: Data("other".utf8))
        XCTAssertNil(ReceivedFilesBatch.File(link))

        let batch = ReceivedFilesBatch(identifier: "x", deviceID: "p", files: [try XCTUnwrap(ReceivedFilesBatch.File(real)), stale], lastAt: 0)
        let files = ReceivedFilesBatch.existingFiles(from: batch.userInfo)
        XCTAssertEqual(files?.map(\.lastPathComponent), ["real.txt"])
        XCTAssertNil(ReceivedFilesBatch.existingFiles(from: ["androidNotificationId": "x"]))
    }

    func testOneFileThatRunsCodeIsNeverOpenedFromTheNotification() {
        for name in ["Tool.app", "x.command", "run.SH", "setup.pkg", "disk.dmg", "a.workflow"] {
            let file = ReceivedFilesBatch.File(url: URL(fileURLWithPath: "/tmp/\(name)"), identity: "1:9")
            XCTAssertEqual(ReceivedFilesBatch.adding(file, deviceID: "p", at: 1, to: nil).categoryIdentifier,
                           ReceivedFilesBatch.revealCategory, name)
        }
        XCTAssertFalse(ReceivedFilesBatch.runsCode(URL(fileURLWithPath: "/tmp/photo.jpg")))
    }

    func testABidiNameCannotHideItsExtension() {
        let name = PeerText.fileName("a\u{202E}gpj.app")
        XCTAssertEqual(name, "agpj.app")
        XCTAssertTrue(ReceivedFilesBatch.runsCode(URL(fileURLWithPath: "/tmp/\(name)")))
        XCTAssertEqual(PeerText.fileName("../../etc/passwd"), "passwd")
        XCTAssertEqual(PeerText.fileName("a:b\n.txt"), "a_b.txt")
        XCTAssertEqual(PeerText.fileName("\u{200B}"), "file")
    }

    func testALongFileNameFitsNameMaxAndKeepsItsExtension() {
        let name = PeerText.fileName(String(repeating: "ž", count: 300) + ".pdf")
        XCTAssertLessThanOrEqual(name.utf8.count, PeerText.fileNameByteLimit)
        XCTAssertTrue(name.hasSuffix(".pdf"))
    }

    func testTheDeviceNameIsOneCleanShortLine() throws {
        let raw = "Evil\nPhone\u{202E}" + String(repeating: "x", count: 500)
        let data = try ReceivedFileMetadata.whereFromsData(deviceName: raw)
        let decoded = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String])
        XCTAssertEqual(decoded.count, 1)
        XCTAssertFalse(decoded[0].contains("\n"))
        XCTAssertFalse(decoded[0].unicodeScalars.contains { $0.value == 0x202E })
        XCTAssertLessThanOrEqual(PeerText.deviceName(raw).count, PeerText.deviceNameLimit)
        XCTAssertEqual(PeerText.deviceName(" \u{200E} "), PeerText.unknownDevice)
        XCTAssertEqual(ReceivedFilesBatch.adding(a, deviceID: "p", at: 1, to: nil).body(deviceName: "A\nB"), "From AB")
    }
}
