import XCTest
@testable import TelunMac

/// The offer the real responder makes from the fixed randomness of protocol/test-vectors/qr-pairing-v1.json (an independent Python
/// reference) is the reference's URI, and production builds the responder with its secure defaults (AGENTS.md, "Standing review
/// requirement: QR pairing call sites"). The QR v1 handshake replay went with that handshake (TLS step 5); pair-v1 bytes are pinned
/// by PairTlsTests against protocol/test-vectors/tls13/pair-v1.json.
final class QrPairingVectorReplayTests: XCTestCase {
    private lazy var vector: (inputs: [String: String], expected: [String: Any]) = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/qr-pairing-v1.json")
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return (json["inputs"] as! [String: String], json["expected"] as! [String: Any])
    }()

    private func input(_ key: String) -> Data { Data(base64Encoded: vector.inputs[key]!)! }
    private func expected(_ key: String) -> Data { Data(base64Encoded: vector.expected[key] as! String)! }

    func testTheOfferTheResponderMakesFromTheVectorsRandomnessIsTheVectorsUri() throws {
        // The randomness is consumed in the order the responder asks for it (pid, then ps); another size or order returns nil.
        var queue = [(16, input("pid")), (32, input("ps"))]
        let mac = QrPairingResponder(
            localDeviceID: vector.inputs["macDeviceId"]!, localName: { "Mac" }, identityKey: { [unowned self] in input("macIdentityKey") },
            sign: { _ in nil }, pinnedDevice: { _ in nil }, isRepairable: { _ in false }, now: { 1_000 },
            random: { count in
                guard let next = queue.first, next.0 == count else { return nil }
                queue.removeFirst()
                return next.1
            })
        let uri = try XCTUnwrap(mac.start(mode: .new))
        XCTAssertEqual(uri, vector.expected["uri"] as? String)
        XCTAssertEqual(QrPairingV1.scan(uri), .payload(QrPairingV1.Payload(pid: input("pid"), secret: input("ps"), macID: expected("mid"),
                                                                          macFingerprint: expected("mfp"))))
    }

    func testTheCoordinatorBuildsTheResponderWithItsSecureDefaults() throws {
        // A supplementary static check (a source scan run as a test): no fixed randomness, clock or key reaches production.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
        let text = try String(contentsOf: root.appendingPathComponent("macos/Sources/TelunMac/Pairing.swift"), encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "QrPairingResponder("))
        var depth = 0
        var end = start.lowerBound
        for index in text[start.lowerBound...].indices {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" { depth -= 1; if depth == 0 { end = index; break } }
        }
        let call = text[start.lowerBound...end]
        for parameter in ["random:", "now:", "ephemeralKey"] {
            XCTAssertFalse(call.contains(parameter), "the coordinator passes no \(parameter)")
        }
    }
}
