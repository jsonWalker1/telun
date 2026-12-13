import CryptoKit
import XCTest
@testable import TelunTlsAuth

/// The shared vectors (docs/architecture/security/tls13/vectors/tls-auth-v3.json) are read from the repository, never copied.
final class ContextVectorTests: XCTestCase {
    private func hex(_ s: String) -> Data {
        var d = Data(); var i = s.startIndex
        while i < s.endIndex { let j = s.index(i, offsetBy: 2); d.append(UInt8(s[i..<j], radix: 16)!); i = j }
        return d
    }

    private func document() throws -> [String: Any] {
        let url = repositoryFile("docs/architecture/security/tls13/vectors/tls-auth-v3.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    func testEveryVectorRebuildsTheExactContextAndVerifiesAsExpected() throws {
        let doc = try document()
        XCTAssertEqual(doc["version"] as? Int, 3)
        let inputs = doc["inputs"] as! [String: String]
        var checked = 0
        for group in ["positive", "negative"] {
            for c in doc[group] as! [[String: Any]] {
                let name = c["name"] as! String
                let signer = c["signer_role"] as! String
                let checkedRole = (c["checked_role"] as? String) ?? signer
                var o = (c["overrides"] as? [String: String]) ?? [:]
                let version = UInt8(o.removeValue(forKey: "version") ?? "1")!
                let purpose = UInt8(o.removeValue(forKey: "purpose") ?? "1")!
                let dialerID = o.removeValue(forKey: "dialer_id") ?? inputs["dialer_id"]!
                let acceptorID = o.removeValue(forKey: "acceptor_id") ?? inputs["acceptor_id"]!
                func pick(_ key: String, _ input: String) -> Data { hex(o[key] ?? inputs[input]!) }
                let ctx = TlsAuthContext.bytes(role: Role(rawValue: checkedRole)!, version: version, purpose: purpose, dialerID: dialerID, acceptorID: acceptorID,
                                               dialerLeaf: pick("leaf_d", "leaf_dialer_pub_hex"), acceptorLeaf: pick("leaf_a", "leaf_acceptor_pub_hex"),
                                               dialerIdentity: pick("ik_d", "ik_dialer_pub_hex"), acceptorIdentity: pick("ik_a", "ik_acceptor_pub_hex"),
                                               exporter: pick("exporter", "exporter_hex"))
                XCTAssertEqual(ctx, hex(c["ctx_hex"] as! String), "context bytes differ for \(name)")
                let signerKey = signer == "acceptor" ? inputs["ik_acceptor_pub_hex"]! : inputs["ik_dialer_pub_hex"]!
                let valid = P256Verifier.verify(publicKey: hex(signerKey), message: ctx, derSignature: hex(c["signature_hex"] as! String))
                XCTAssertEqual(valid, c["expected_valid"] as! Bool, "signature verdict differs for \(name)")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 22, "the vector file is expected to hold 2 positive and 20 negative cases")
    }

    func testVectorFramesDecodeToTheDocumentedMessages() throws {
        let doc = try document()
        let frames = doc["frames"] as! [String: String]
        let inputs = doc["inputs"] as! [String: String]
        var buffer = hex(frames["hello_hex"]!)
        XCTAssertEqual(try TlsAuthCodec.decode(&buffer, cap: 1024), .hello(Hello(version: 1, dialerID: inputs["dialer_id"]!, acceptorID: inputs["acceptor_id"]!)))
        XCTAssertTrue(buffer.isEmpty)
        buffer = hex(frames["ok_hex"]!)
        XCTAssertEqual(try TlsAuthCodec.decode(&buffer, cap: 1024), .ok)
        buffer = hex(frames["auth_acceptor_hex"]!)
        if case .authAcceptor(let sig)? = try TlsAuthCodec.decode(&buffer, cap: 1024) { XCTAssertFalse(sig.isEmpty) } else { XCTFail("auth_acceptor") }
        buffer = hex(frames["auth_dialer_hex"]!)
        if case .authDialer(let sig)? = try TlsAuthCodec.decode(&buffer, cap: 1024) { XCTAssertFalse(sig.isEmpty) } else { XCTFail("auth_dialer") }
    }

    func testEncodingMatchesTheVectorFrames() throws {
        let doc = try document()
        let inputs = doc["inputs"] as! [String: String]
        let frames = doc["frames"] as! [String: String]
        XCTAssertEqual(TlsAuthCodec.encode(.hello(Hello(version: 1, dialerID: inputs["dialer_id"]!, acceptorID: inputs["acceptor_id"]!))), hex(frames["hello_hex"]!))
        XCTAssertEqual(TlsAuthCodec.encode(.ok), hex(frames["ok_hex"]!))
    }
}
