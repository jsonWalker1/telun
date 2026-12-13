import CryptoKit
import XCTest
@testable import BridgeyMac

/// The QR payload (docs/QR_PAIRING_V1.md §3.2) against protocol/test-vectors/qr-pairing-v1.json (an independent Python reference)
/// and its negative cases. The rest of that file pinned the QR v1 handshake, gone since TLS step 5.
final class QrPairingV1Tests: XCTestCase {
    private typealias Q = QrPairingV1

    private struct Vector {
        let inputs: [String: String]
        let expected: [String: Any]

        func input(_ key: String) -> Data { Data(base64Encoded: inputs[key]!)! }
        func data(_ key: String) -> Data { Data(base64Encoded: expected[key] as! String)! }
        func text(_ key: String) -> String { expected[key] as! String }
    }

    private lazy var vector: Vector = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/qr-pairing-v1.json")
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return Vector(inputs: json["inputs"] as! [String: String], expected: json["expected"] as! [String: Any])
    }()

    // MARK: - Payload

    func testTheQrPayloadMatchesTheVectorBothWays() throws {
        let v = vector
        guard case let .payload(payload) = Q.scan(v.text("uri")) else { return XCTFail("vector URI rejected") }
        XCTAssertEqual(payload.pid, v.input("pid"))
        XCTAssertEqual(payload.secret, v.input("ps"))
        XCTAssertEqual(payload.macID, v.data("mid"))
        XCTAssertEqual(payload.macID, Q.uuidBytes(v.inputs["macDeviceId"]!))
        XCTAssertEqual(payload.macFingerprint, Data(SHA256.hash(data: v.input("macIdentityKey"))))
        XCTAssertEqual(payload.uri, v.text("uri"))
        XCTAssertLessThanOrEqual(payload.uri.utf8.count, 200)
    }

    func testOnlyTheExactGrammarIsAPairingCode() {
        let uri = vector.text("uri")
        let bad = [
            "", "bridgey://pair", "https://example.com/?v=1", uri + "&x=1", uri + " ", " " + uri,
            uri.replacingOccurrences(of: "&s=", with: "&S="),
            uri.replacingOccurrences(of: "?v=1&p=", with: "?v=1&s="),                 // key order
            uri.replacingOccurrences(of: "bridgey://", with: "BRIDGEY://"),
            String(uri.dropLast()),                                                     // short field
            uri + "A",                                                                  // long field
            uri.replacingOccurrences(of: "_", with: "%5F"),                             // percent-encoding
            uri.replacingOccurrences(of: "_", with: "/"),                               // standard base64
        ]
        for text in bad { XCTAssertEqual(Q.scan(text), .notBridgey, text) }
        XCTAssertEqual(Q.scan(uri.replacingOccurrences(of: "?v=1&", with: "?v=2&")), .newerVersion)
        XCTAssertEqual(Q.scan(uri.replacingOccurrences(of: "?v=1&", with: "?v=12&")), .newerVersion)
    }

    /// The four `key=value` fields of the vector URI, in order: p, s, m, f.
    private func fields() -> [String] {
        vector.text("uri").replacingOccurrences(of: "bridgey://pair?v=1&", with: "").components(separatedBy: "&")
    }

    func testEveryVersionFormIsClassifiedAsTheSpecificationSays() {
        // §3.2: `v` is the single ASCII digit 1; any other `v` with an otherwise valid prefix is "update Bridgey".
        let body = vector.text("uri").replacingOccurrences(of: "bridgey://pair?v=1&", with: "")
        func scan(_ v: String) -> Q.ScanResult { Q.scan("bridgey://pair?v=\(v)&\(body)") }
        guard case .payload = scan("1") else { return XCTFail("the valid code must scan") }
        for v in ["0", "2", "01", "10", "007", "99999999999999999999"] {
            XCTAssertEqual(scan(v), .newerVersion, "v=\(v)")
        }
        // Not digits only, or not ASCII digits: not a Bridgey code at all.
        for v in ["", "1x", "x", "-1", "+1", "%31", "\u{FF11}", "\u{0661}", " 1", "1 ", "1.0", "1e0", "0x1", "1,", "1\u{0301}"] {
            XCTAssertEqual(scan(v), .notBridgey, "v=\(v)")
        }
        XCTAssertEqual(Q.scan("bridgey://pair?v=2"), .notBridgey)
        XCTAssertEqual(Q.scan("bridgey://pair?v="), .notBridgey)
        XCTAssertEqual(Q.scan("bridgey://pair?v=&"), .notBridgey)
        XCTAssertEqual(Q.scan("bridgey://pair?v=2&"), .newerVersion)
        XCTAssertEqual(Q.scan("bridgey://pair?v=2&anything=else"), .newerVersion, "a newer shape is not parsed")
    }

    func testEveryMalformedShapeOfAVersionOneCodeIsNotAPairingCode() {
        let parts = fields()
        let (p, s, m, f) = (parts[0], parts[1], parts[2], parts[3])
        let pv = String(p.dropFirst(2))
        let head = "bridgey://pair?v=1"
        let bad = [
            "\(head)&\(p)&\(s)&\(m)",                          // a field missing
            "\(head)&\(p)&\(s)&\(m)&\(f)&\(f)",                // one too many
            "\(head)&\(p)&\(s)&\(m)&\(f)&",                     // trailing separator
            "\(head)&&\(p)&\(s)&\(m)&\(f)",                     // leading empty field
            "\(head)&\(p)&&\(s)&\(m)&\(f)",                     // empty field between
            "\(head)&p=&\(s)&\(m)&\(f)", "\(head)&\(p)&\(s)&\(m)&f=",
            "\(head)&\(p)&\(p)&\(m)&\(f)",                      // duplicate key
            "\(head)&\(s)&\(p)&\(m)&\(f)",                      // another order
            "\(head)&p=\(pv)=&\(s)&\(m)&\(f)",                  // padding
            "\(head)&p=+\(pv.dropFirst())&\(s)&\(m)&\(f)",       // standard base64 alphabet
            "\(head)&p=/\(pv.dropFirst())&\(s)&\(m)&\(f)",
            "\(head)&p=\(pv.prefix(5)) \(pv.dropFirst(6))&\(s)&\(m)&\(f)",   // a space inside
            "\(head)&p=\(pv.prefix(5))\t\(pv.dropFirst(6))&\(s)&\(m)&\(f)", // a tab inside
            "\(head)&p=\(pv.prefix(5))\n\(pv.dropFirst(6))&\(s)&\(m)&\(f)", // a newline inside
            "\(head)&\(p)&\(s)&\(m)&\(f)\u{0}", "\(head)&\(p)&\(s)&\(m)&\(f)\n", "\(head)&\(p)&\(s)&\(m)&\(f)\r\n",
            "\(head)&p=\u{0410}\(pv.dropFirst())&\(s)&\(m)&\(f)", // Cyrillic look-alike of 'A'
            "\(head)&\(p)&\(s)&\(m)&\(f)\u{0301}",              // a combining mark after the last character
            "\(head)&\(p)&\(s)&\(m)&\(f)#x", "\(head)&\(p)&\(s)&\(m)&\(f)?", "\(head)&\(p)%26\(s)&\(m)&\(f)",
            "\(head)&P=\(pv)&\(s)&\(m)&\(f)", "bridgey://pair?V=1&\(p)&\(s)&\(m)&\(f)",
            "bridgey://pair/?v=1&\(p)&\(s)&\(m)&\(f)", "bridgey:/pair?v=1&\(p)&\(s)&\(m)&\(f)", "bridgey://pair?v=1\(p)&\(s)&\(m)&\(f)",
        ]
        for text in bad { XCTAssertEqual(Q.scan(text), .notBridgey, text) }
        guard case .payload = Q.scan("\(head)&\(p)&\(s)&\(m)&\(f)") else { return XCTFail("the unmodified code still scans") }
    }

    func testHugeInputsAreRejectedQuicklyAndWithoutFailing() {
        let parts = fields()
        let (p, s, m, f) = (parts[0], parts[1], parts[2], parts[3])
        let big = 1_000_000
        let head = "bridgey://pair?v=1"
        let started = Date()
        XCTAssertEqual(Q.scan("\(head)&\(p)&\(s)&\(m)&\(f)" + String(repeating: "A", count: big)), .notBridgey)
        XCTAssertEqual(Q.scan("\(head)&p=" + String(repeating: "A", count: big)), .notBridgey)
        XCTAssertEqual(Q.scan("\(head)&\(p)&\(s)&\(m)&\(f)" + String(repeating: "&", count: big)), .notBridgey)
        XCTAssertEqual(Q.scan(head + String(repeating: "&", count: big)), .notBridgey)
        XCTAssertEqual(Q.scan("bridgey://pair?v=" + String(repeating: "9", count: big)), .notBridgey)
        XCTAssertEqual(Q.scan("bridgey://pair?v=" + String(repeating: "9", count: big) + "&x"), .newerVersion)
        XCTAssertEqual(Q.scan(String(repeating: "x", count: big)), .notBridgey)
        XCTAssertEqual(Q.scan("bridgey://pair?v=1&" + String(repeating: "p=A&", count: big / 4)), .notBridgey)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "huge inputs must not take long")
    }

    func testANonCanonicalBase64URLFieldIsRejected() {
        // 22 characters carry 132 bits for 128: the last character must have its spare bits zero.
        let uri = vector.text("uri")
        let pid = Q.base64URL(vector.input("pid"))
        var chars = Array(pid)
        chars[21] = chars[21] == "w" ? "x" : "w"
        XCTAssertEqual(Q.scan(uri.replacingOccurrences(of: pid, with: String(chars))), .notBridgey)
    }

    // MARK: - Whole transcript against the independent reference
}
