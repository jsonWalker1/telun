import XCTest
@testable import BridgeyMac

final class FileOfferPayloadTests: XCTestCase {
    private let digest = Data(repeating: 7, count: 32).base64EncodedString()

    private func offer(id: String = UUID().uuidString, name: String = "a.txt", size: Int64 = 10, sha256: String? = nil) -> FileOfferPayload {
        FileOfferPayload(transferId: id, name: name, mimeType: "text/plain", size: size, sha256: sha256 ?? digest)
    }

    func testAnOrdinaryOfferIsWellFormed() {
        XCTAssertTrue(offer().isWellFormed)
        XCTAssertTrue(offer(size: 0).isWellFormed)
    }

    func testTheTransferIdMustBeAUUID() {
        XCTAssertFalse(offer(id: "not-a-uuid").isWellFormed)
    }

    func testTheNameMayNotBeEmpty() {
        XCTAssertFalse(offer(name: "").isWellFormed)
    }

    func testTheSizeStaysWithinTenGigabytes() {
        XCTAssertTrue(offer(size: maximumIncomingFileBytes).isWellFormed)
        XCTAssertFalse(offer(size: maximumIncomingFileBytes + 1).isWellFormed)
        XCTAssertFalse(offer(size: -1).isWellFormed)
    }

    func testTheDigestIsThirtyTwoBytesOfBase64() {
        XCTAssertFalse(offer(sha256: Data(repeating: 1, count: 31).base64EncodedString()).isWellFormed)
        XCTAssertFalse(offer(sha256: "###").isWellFormed)
    }
}
