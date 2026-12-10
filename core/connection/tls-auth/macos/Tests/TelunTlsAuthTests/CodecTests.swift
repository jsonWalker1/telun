import XCTest
@testable import TelunTlsAuth

final class CodecTests: XCTestCase {
    private let cap = 1024

    func testRoundTripOfAllFrames() throws {
        let frames: [TlsAuthFrame] = [.hello(Hello(version: 1, dialerID: "phone-1", acceptorID: "mac-1")), .authAcceptor(signature: Data([1, 2, 3])),
                                      .authDialer(signature: Data(repeating: 9, count: 70)), .ok]
        for frame in frames {
            var buffer = TlsAuthCodec.encode(frame)
            XCTAssertEqual(try TlsAuthCodec.decode(&buffer, cap: cap), frame)
            XCTAssertTrue(buffer.isEmpty)
        }
    }

    func testIncompleteInputNeedsMoreBytesAndKeepsTheBuffer() throws {
        let full = TlsAuthCodec.encode(.authDialer(signature: Data(repeating: 1, count: 40)))
        for cut in [0, 1, 3, 4, 5, full.count - 1] {
            var buffer = full.prefix(cut)
            XCTAssertNil(try TlsAuthCodec.decode(&buffer, cap: cap), "cut at \(cut)")
            XCTAssertEqual(buffer.count, cut, "an incomplete frame must stay in the buffer")
        }
    }

    func testSurplusBytesAreReturnedNotSwallowed() throws {
        var buffer = TlsAuthCodec.encode(.ok) + Data([0xAA, 0xBB, 0xCC])
        XCTAssertEqual(try TlsAuthCodec.decode(&buffer, cap: cap), .ok)
        XCTAssertEqual(buffer, Data([0xAA, 0xBB, 0xCC]), "bytes behind a frame must never be consumed by the codec")
    }

    func testTwoFramesInOneBufferDecodeInOrder() throws {
        var buffer = TlsAuthCodec.encode(.authAcceptor(signature: Data([7]))) + TlsAuthCodec.encode(.ok)
        XCTAssertEqual(try TlsAuthCodec.decode(&buffer, cap: cap), .authAcceptor(signature: Data([7])))
        XCTAssertEqual(try TlsAuthCodec.decode(&buffer, cap: cap), .ok)
    }

    func testOversizeFrameIsRejectedBeforeItIsBuffered() {
        var header = Data([0, 0, 0xFF, 0xFF, 2])            // claims 65535 bytes
        XCTAssertThrowsError(try TlsAuthCodec.decode(&header, cap: cap)) { XCTAssertEqual($0 as? FrameDecodeError, .oversize) }
        var edge = Data([0, 0, 0x04, 0x02, 3]) + Data(repeating: 0, count: 1025)   // body of cap + 1
        XCTAssertThrowsError(try TlsAuthCodec.decode(&edge, cap: cap)) { XCTAssertEqual($0 as? FrameDecodeError, .oversize) }
    }

    func testZeroLengthAndUnknownTypeAreRejected() {
        var zero = Data([0, 0, 0, 0])
        XCTAssertThrowsError(try TlsAuthCodec.decode(&zero, cap: cap)) { XCTAssertEqual($0 as? FrameDecodeError, .malformed) }
        var unknown = Data([0, 0, 0, 1, 0x7F])
        XCTAssertThrowsError(try TlsAuthCodec.decode(&unknown, cap: cap)) { XCTAssertEqual($0 as? FrameDecodeError, .unknownType) }
        var application = Data([0, 0, 0, 5, 0x10, 1, 2, 3, 4])   // an application-looking frame is never a tls.auth frame
        XCTAssertThrowsError(try TlsAuthCodec.decode(&application, cap: cap)) { XCTAssertEqual($0 as? FrameDecodeError, .unknownType) }
    }

    func testOkWithABodyIsMalformed() {
        var buffer = Data([0, 0, 0, 2, 4, 0xFF])
        XCTAssertThrowsError(try TlsAuthCodec.decode(&buffer, cap: cap)) { XCTAssertEqual($0 as? FrameDecodeError, .malformed) }
    }

    func testHelloValidationIsStrict() {
        func decode(_ body: [UInt8]) throws -> TlsAuthFrame? {
            var buffer = Data([0, 0, 0, UInt8(body.count + 1), 1]) + Data(body); return try TlsAuthCodec.decode(&buffer, cap: cap)
        }
        XCTAssertThrowsError(try decode([1, 0, 3, 0x61, 0x62]))                                   // truncated id
        XCTAssertThrowsError(try decode([1, 0, 0, 0, 1, 0x62]))                                    // empty dialer id
        XCTAssertThrowsError(try decode([1, 0, 1, 0x20, 0, 1, 0x62]))                              // space is not allowed in an id
        XCTAssertThrowsError(try decode([1, 0, 1, 0x61, 0, 1, 0x62, 0xFF]))                        // trailing bytes inside the body
        XCTAssertNoThrow(try decode([1, 0, 1, 0x61, 0, 1, 0x62]))
        let long = [UInt8](repeating: 0x61, count: 129)
        XCTAssertThrowsError(try decode([1, 0, 129] + long + [0, 1, 0x62]), "an id longer than the cap")
    }

    func testRandomBuffersNeverCrashAndNeverGrowUnbounded() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            var buffer = Data((0..<Int.random(in: 0...64, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            let before = buffer.count
            _ = try? TlsAuthCodec.decode(&buffer, cap: cap)
            XCTAssertLessThanOrEqual(buffer.count, before)
        }
    }
}
