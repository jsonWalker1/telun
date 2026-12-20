import CryptoKit
import XCTest
@testable import BridgeyMac

/// files.v1 receiving: strict chunk order, the offered size and hash, the partial file, and the quarantine.
final class IncomingFileTransferTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("incoming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func offer(for data: Data, name: String = "report.txt") -> IncomingFileOffer {
        IncomingFileOffer(name: name, size: Int64(data.count), sha256: Data(SHA256.hash(data: data)).base64EncodedString())
    }

    private func transfer(for data: Data, name: String = "report.txt") throws -> IncomingFileTransfer {
        try IncomingFileTransfer(offer: offer(for: data, name: name), directoryAccess: ReceiveDirectoryAccess(url: directory, scoped: false),
                                 origin: "Pixel")
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    func testAFileArrivesInChunksAndOnlyAFinishedOneGetsItsName() throws {
        let data = Data((0..<50_000).map { UInt8($0 % 251) })
        let transfer = try transfer(for: data)
        XCTAssertEqual(try names(), ["report.txt.bridgey-part"])
        try transfer.append(data.prefix(24_576), sequence: 0)
        try transfer.append(data.dropFirst(24_576).prefix(24_576), sequence: 1)
        try transfer.append(data.dropFirst(49_152), sequence: 2)
        let url = try transfer.finish(expectedHash: offer(for: data).sha256)
        XCTAssertEqual(url.lastPathComponent, "report.txt")
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(try names(), ["report.txt"])
    }

    func testThePartialFileIsQuarantinedBeforeTheFirstByte() throws {
        let transfer = try transfer(for: Data("x".utf8))
        let partial = directory.appendingPathComponent("report.txt.bridgey-part")
        XCTAssertTrue(ReceivedFileMetadata.isQuarantined(partial))
        transfer.cancel()
    }

    func testAChunkOutOfOrderTooLargeOrBeyondTheOfferEndsTheTransferNotTheSession() throws {
        let data = Data(repeating: 7, count: 30_000)
        let transfer = try transfer(for: data)
        XCTAssertThrowsError(try transfer.append(Data(repeating: 7, count: 10), sequence: 1)) { XCTAssertEqual($0 as? IncomingFileError, .outOfSequence) }
        XCTAssertThrowsError(try transfer.append(Data(repeating: 7, count: IncomingFileTransfer.maxChunkBytes + 1), sequence: 0)) {
            XCTAssertEqual($0 as? IncomingFileError, .chunkTooLarge)
        }
        try transfer.append(Data(repeating: 7, count: 24_576), sequence: 0)
        XCTAssertThrowsError(try transfer.append(Data(repeating: 7, count: 24_576), sequence: 1)) { XCTAssertEqual($0 as? IncomingFileError, .exceedsOffer) }
        XCTAssertEqual(transfer.receivedSize, 24_576, "a refused chunk is not counted")
    }

    func testAWrongHashOrAShortFileIsRefusedAndNothingIsLeftBehind() throws {
        let data = Data("hello".utf8)
        let wrongHash = try transfer(for: data)
        try wrongHash.append(data, sequence: 0)
        XCTAssertThrowsError(try wrongHash.finish(expectedHash: offer(for: Data("other".utf8)).sha256)) {
            XCTAssertEqual($0 as? IncomingFileError, .verificationFailed)
        }
        XCTAssertEqual(try names(), [])

        let short = try transfer(for: data, name: "short.txt")
        try short.append(Data("hel".utf8), sequence: 0)
        XCTAssertThrowsError(try short.finish(expectedHash: offer(for: data).sha256))
        XCTAssertEqual(try names(), [])
    }

    func testCancelRemovesThePartialFileAndMayBeRepeated() throws {
        let transfer = try transfer(for: Data("abc".utf8))
        try transfer.append(Data("ab".utf8), sequence: 0)
        transfer.cancel()
        transfer.cancel()
        XCTAssertEqual(try names(), [])
    }

    func testASecondFileWithTheSameNameGetsANumberAndAPartialFileBlocksTheNameToo() throws {
        let data = Data("same".utf8)
        let first = try transfer(for: data)
        let second = try transfer(for: data)
        XCTAssertEqual(try names(), ["report 2.txt.bridgey-part", "report.txt.bridgey-part"], "an unfinished file reserves its name")
        try first.append(data, sequence: 0)
        try second.append(data, sequence: 0)
        XCTAssertEqual(try first.finish(expectedHash: offer(for: data).sha256).lastPathComponent, "report.txt")
        XCTAssertEqual(try second.finish(expectedHash: offer(for: data).sha256).lastPathComponent, "report 2.txt")
    }

    func testAPeerChosenNameCannotLeaveTheReceiveFolderOrHideItsExtension() throws {
        let transfer = try transfer(for: Data("x".utf8), name: "../../etc/pass\u{202E}txt.exe")
        XCTAssertFalse(transfer.displayName.contains("/"))
        XCTAssertFalse(transfer.displayName.unicodeScalars.contains { $0.value == 0x202E })
        let created = try names()
        XCTAssertEqual(created.count, 1)
        XCTAssertTrue(created[0].hasSuffix(".bridgey-part"))
        transfer.cancel()
    }

    func testTheProgressLineFollowsTheReceivedBytes() throws {
        let data = Data(repeating: 1, count: 100)
        let transfer = try transfer(for: data)
        try transfer.append(data, sequence: 0)
        let line = try XCTUnwrap(transfer.progressStatus(force: true))
        XCTAssertTrue(line.hasPrefix("100% · "), line)
        transfer.cancel()
    }
}
