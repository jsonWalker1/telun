import CryptoKit
import Foundation
import XCTest
@testable import BridgeyMac

/// `ProtocolCrypto` against `protocol/test-vectors/crypto-v1.properties`, the file Android checks too: the BLE link handshake only
/// works while both sides derive the same bytes from it.
final class ProtocolCryptoIntegrationTests: XCTestCase {
    private struct Vector {
        let properties: [String: String]

        init() throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../protocol/test-vectors/crypto-v1.properties").standardizedFileURL
            var parsed: [String: String] = [:]
            for line in try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                parsed[String(parts[0])] = String(parts[1])
            }
            properties = parsed
        }

        func text(_ name: String) -> String { properties[name] ?? "" }
        func bytes(_ name: String) -> Data { Data(base64Encoded: text(name)) ?? Data() }
        func privateKey(_ name: String) throws -> P256.KeyAgreement.PrivateKey {
            try P256.KeyAgreement.PrivateKey(rawRepresentation: bytes(name))
        }
    }

    private func vector() throws -> Vector {
        let vector = try Vector()
        XCTAssertFalse(vector.text("expectedKey").isEmpty, "the vector file did not load")
        return vector
    }

    func testBothSidesDeriveTheVectorKeyAndCode() throws {
        let v = try vector()
        let session = v.text("sessionId")
        let fromA = try ProtocolCrypto.material(privateKey: v.privateKey("privateKeyA"), remoteKey: v.text("publicKeyB"), sessionID: session)
        let fromB = try ProtocolCrypto.material(privateKey: v.privateKey("privateKeyB"), remoteKey: v.text("publicKeyA"), sessionID: session)
        for material in [fromA, fromB] {
            XCTAssertEqual(material.key, v.bytes("expectedKey"))
            XCTAssertEqual(material.code, v.text("expectedCode"))
        }
    }

    func testAnotherSessionDerivesAnotherKey() throws {
        let v = try vector()
        let other = try ProtocolCrypto.material(privateKey: v.privateKey("privateKeyA"), remoteKey: v.text("publicKeyB"), sessionID: "elsewhere")
        XCTAssertNotEqual(other.key, v.bytes("expectedKey"))
    }

    func testAPeerKeyThatIsNotAPointIsRefused() throws {
        let v = try vector()
        let key = try v.privateKey("privateKeyA")
        XCTAssertThrowsError(try ProtocolCrypto.material(privateKey: key, remoteKey: "not base64!", sessionID: "s"))
        XCTAssertThrowsError(try ProtocolCrypto.material(privateKey: key, remoteKey: Data(repeating: 4, count: 65).base64EncodedString(), sessionID: "s"))
        XCTAssertThrowsError(try ProtocolCrypto.material(privateKey: key, remoteKey: Data(v.bytes("publicKeyB").prefix(40)).base64EncodedString(), sessionID: "s"))
    }

    func testTheCodeIsSixDigitsWithLeadingZeros() {
        XCTAssertEqual(ProtocolCrypto.shortCode(of: Data([0, 0, 0, 7, 9, 9])), "000007")
        XCTAssertEqual(ProtocolCrypto.shortCode(of: Data([0xff, 0xff, 0xff, 0xff])), String(format: "%06d", UInt32.max % 1_000_000))
    }

    func testTheProofMatchesTheVector() throws {
        let v = try vector()
        let proof = ProtocolCrypto.proof(key: v.bytes("expectedKey"), sessionID: v.text("sessionId"), deviceID: v.text("deviceId"), identityKey: v.text("identityKey"))
        XCTAssertEqual(proof, v.text("expectedConfirmationProof"))
    }

    func testAProofHoldsOnlyForTheInputsItWasMadeFrom() throws {
        let v = try vector()
        let key = v.bytes("expectedKey")
        let (session, device, identity) = (v.text("sessionId"), v.text("deviceId"), v.text("identityKey"))
        let proof = v.text("expectedConfirmationProof")
        XCTAssertTrue(ProtocolCrypto.isValid(proof: proof, key: key, sessionID: session, deviceID: device, identityKey: identity))
        XCTAssertFalse(ProtocolCrypto.isValid(proof: proof, key: key, sessionID: session + "x", deviceID: device, identityKey: identity))
        XCTAssertFalse(ProtocolCrypto.isValid(proof: proof, key: key, sessionID: session, deviceID: device + "x", identityKey: identity))
        XCTAssertFalse(ProtocolCrypto.isValid(proof: proof, key: key, sessionID: session, deviceID: device, identityKey: identity + "x"))
        XCTAssertFalse(ProtocolCrypto.isValid(proof: proof, key: Data(key.reversed()), sessionID: session, deviceID: device, identityKey: identity))
    }

    func testTheIdentifiersCannotBeShiftedAcrossTheirSeparators() throws {
        let v = try vector()
        let key = v.bytes("expectedKey")
        let proof = ProtocolCrypto.proof(key: key, sessionID: "a", deviceID: "b", identityKey: "c")
        XCTAssertFalse(ProtocolCrypto.isValid(proof: proof, key: key, sessionID: "a\0b", deviceID: "", identityKey: "c"))
    }

    func testAProofThatIsNotBase64NeverMatches() throws {
        let v = try vector()
        XCTAssertFalse(ProtocolCrypto.isValid(proof: "***", key: v.bytes("expectedKey"), sessionID: "s", deviceID: "d", identityKey: "i"))
    }
}
