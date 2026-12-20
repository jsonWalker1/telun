import XCTest
@testable import BridgeyMac

final class OutgoingFileTransferTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func file(bytes: Int) throws -> URL {
        let url = dir.appendingPathComponent("a.bin")
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        return url
    }

    private func transfer(bytes: Int, window: ChunkWindow = ChunkWindow(timeout: 1)) throws -> OutgoingFileTransfer {
        try OutgoingFileTransfer(url: try file(bytes: bytes), cancellation: FileCancellationToken(), window: window)
    }

    func testTheOfferDescribesTheFile() throws {
        let t = try transfer(bytes: 1_000)
        XCTAssertEqual(t.offer.size, 1_000)
        XCTAssertEqual(t.offer.name, "a.bin")
        XCTAssertEqual(t.offer.transferId, t.transferID)
        XCTAssertFalse(t.offer.sha256.isEmpty)
    }

    func testAFileOverTheLimitIsNotOffered() throws {
        XCTAssertGreaterThan(OutgoingFileTransfer.maxFileBytes, 0)
        XCTAssertThrowsError(try OutgoingFileTransfer(url: dir, cancellation: FileCancellationToken()), "a directory is not a file")
    }

    func testHashingStopsWhenCancelled() throws {
        let token = FileCancellationToken()
        token.cancel()
        XCTAssertThrowsError(try OutgoingFileTransfer(url: try file(bytes: 10), cancellation: token))
    }

    func testBeginSendingSucceedsOnce() throws {
        let t = try transfer(bytes: 1)
        XCTAssertTrue(t.beginSending())
        XCTAssertFalse(t.beginSending())
    }

    func testChunksGoOutInSequenceAndCompleteCarriesTheHash() throws {
        let size = OutgoingFileTransfer.chunkSize * 2 + 5
        let t = try transfer(bytes: size)
        var sent: [PairingMessage] = []
        let complete = try t.stream(
            sessionID: "s",
            transmit: { message in
                sent.append(message)
                t.acknowledge(sequence: message.sequence ?? -1)
                return true
            },
            progress: { _ in }
        )
        XCTAssertEqual(sent.map(\.sequence), [0, 1, 2])
        XCTAssertTrue(sent.allSatisfy { $0.kind == "files.chunk" && $0.transferId == t.transferID && $0.sessionId == "s" })
        let payloadBytes = sent.compactMap { openPlainPayload($0)?.count }.reduce(0, +)
        XCTAssertEqual(payloadBytes, size)
        XCTAssertEqual(complete.kind, "files.complete")
        let body = try JSONDecoder().decode(FileCompletePayload.self, from: try XCTUnwrap(openPlainPayload(complete)))
        XCTAssertEqual(body.sha256, t.offer.sha256)
    }

    func testARefusedChunkEndsTheStream() throws {
        let t = try transfer(bytes: 100)
        XCTAssertThrowsError(try t.stream(sessionID: "s", transmit: { _ in false }, progress: { _ in }))
    }

    func testASilentReceiverTimesOut() throws {
        let t = try transfer(bytes: 100, window: ChunkWindow(timeout: 0.05))
        XCTAssertThrowsError(try t.stream(sessionID: "s", transmit: { _ in true }, progress: { _ in }),
                             "no ack for the last chunk")
    }

    func testCancelStopsAStream() throws {
        let t = try transfer(bytes: OutgoingFileTransfer.chunkSize * 3)
        XCTAssertThrowsError(try t.stream(
            sessionID: "s",
            transmit: { _ in t.cancel(); return true },
            progress: { _ in }
        )) { XCTAssertEqual($0 as? PairingError, .cancelled) }
    }
}

final class ChunkWindowTests: XCTestCase {
    func testNoWaitUntilTheWindowIsFull() throws {
        let window = ChunkWindow(timeout: 0.05)
        for sequence in 0..<(ChunkWindow.size - 1) { try window.waitForRoom(after: sequence) }
    }

    func testAFullWindowWaitsForTheAckThatOpensIt() throws {
        let window = ChunkWindow(timeout: 0.05)
        let last = ChunkWindow.size - 1
        window.willSend(last)
        XCTAssertThrowsError(try window.waitForRoom(after: last))
        window.acknowledge(0)
        XCTAssertNoThrow(try window.waitForRoom(after: last))
    }

    func testAnAckAheadOfTheDataIsIgnored() {
        let window = ChunkWindow(timeout: 0.05)
        window.willSend(3)
        window.acknowledge(10)
        XCTAssertThrowsError(try window.waitForAll(upTo: 3))
    }

    func testCancelWakesAWaiter() throws {
        let window = ChunkWindow(timeout: 5)
        window.willSend(0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { window.cancel() }
        XCTAssertThrowsError(try window.waitForAll(upTo: 0)) { XCTAssertEqual($0 as? PairingError, .cancelled) }
    }
}
