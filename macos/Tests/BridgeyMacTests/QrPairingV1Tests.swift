import CryptoKit
import XCTest
@testable import BridgeyMac

/// QR Pairing v1 phase 1: every byte against protocol/test-vectors/qr-pairing-v1.json (an independent
/// Python reference), plus the negative cases of docs/QR_PAIRING_V1.md §11.2 that need no network.
final class QrPairingV1Tests: XCTestCase {
    private typealias Q = QrPairingV1

    private struct Vector {
        let inputs: [String: String]
        let expected: [String: Any]
        let invalidPoints: [String: String]
        let reducedTwins: [String: String]

        func input(_ key: String) -> Data { Data(base64Encoded: inputs[key]!)! }
        func data(_ key: String) -> Data { Data(base64Encoded: expected[key] as! String)! }
        func text(_ key: String) -> String { expected[key] as! String }
    }

    private lazy var vector: Vector = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/qr-pairing-v1.json")
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return Vector(inputs: json["inputs"] as! [String: String], expected: json["expected"] as! [String: Any],
                      invalidPoints: json["invalidPoints"] as! [String: String],
                      reducedTwins: json["reducedTwins"] as! [String: String])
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

    func testTheWholeHandshakeMatchesTheIndependentReference() throws {
        let v = vector
        let pid = v.input("pid"), hsid = v.inputs["hsid"]!
        let ikM = v.input("macIdentityKey"), ikP = v.input("phoneIdentityKey")
        let ePrivate = try P256.KeyAgreement.PrivateKey(rawRepresentation: v.input("phoneEphemeralPrivate"))
        let mPrivate = try P256.KeyAgreement.PrivateKey(rawRepresentation: v.input("macEphemeralPrivate"))
        let eP = ePrivate.publicKey.x963Representation, eM = mPrivate.publicKey.x963Representation
        XCTAssertEqual(eP, v.data("phoneEphemeralKey"))
        XCTAssertEqual(eM, v.data("macEphemeralKey"))

        let ctx = Q.context(pid: pid, macID: v.data("mid"), macFingerprint: v.data("mfp"), handshakeID: hsid)
        XCTAssertEqual(ctx, v.data("ctx"))
        let early = Q.EarlySecret(pairingSecret: v.input("ps"))
        XCTAssertEqual(early.es, v.data("es"))
        XCTAssertEqual(early.binderKey, v.data("binderKey"))
        let binder = early.binder(context: ctx, phoneEphemeralKey: eP, phoneNonce: v.input("phoneNonce"))
        XCTAssertEqual(binder, v.data("binder"))
        let t1 = Q.item(0x10, eP) + Q.item(0x11, v.input("phoneNonce")) + Q.item(0x12, binder)
        XCTAssertEqual(t1, v.data("t1"))

        let z = try XCTUnwrap(Q.sharedSecret(mPrivate, peer: eP))
        XCTAssertEqual(z, v.data("z"))
        XCTAssertEqual(Q.sharedSecret(ePrivate, peer: eM), z)
        let t2 = Q.item(0x20, eM) + Q.item(0x21, v.input("macNonce"))
        XCTAssertEqual(t2, v.data("t2"))
        let th2 = Q.transcriptHash(ctx, t1, t2)
        XCTAssertEqual(th2, v.data("th2"))
        let hs = early.handshake(sharedSecret: z, th2: th2)
        XCTAssertEqual(hs.hs, v.data("hs"))
        XCTAssertEqual(hs.macToPhone.secret, v.data("m2pHandshakeSecret"))
        XCTAssertEqual(hs.phoneToMac.secret, v.data("p2mHandshakeSecret"))
        XCTAssertEqual(hs.macToPhone.key, v.data("m2pKey"))
        XCTAssertEqual(hs.macToPhone.iv, v.data("m2pIv"))
        XCTAssertEqual(hs.macToPhone.finishedKey, v.data("m2pFinishedKey"))
        XCTAssertEqual(hs.phoneToMac.key, v.data("p2mKey"))
        XCTAssertEqual(hs.phoneToMac.iv, v.data("p2mIv"))
        XCTAssertEqual(hs.phoneToMac.finishedKey, v.data("p2mFinishedKey"))
        XCTAssertEqual(hs.master, v.data("ms"))

        // M3: the Mac's authentication (signature verified with CryptoKit, made by the reference).
        let idM = Q.item(0x30, Data(v.inputs["macDeviceId"]!.utf8)) + Q.item(0x31, Data(v.inputs["macName"]!.utf8)) + Q.item(0x32, ikM)
        let sigMInput = Q.signatureInput(mac: true, transcriptHash: Q.transcriptHash(ctx, t1, t2, idM))
        XCTAssertEqual(sigMInput, v.data("macSignatureInput"))
        let sigM = v.input("macSignature")
        XCTAssertTrue(try P256.Signing.PublicKey(x963Representation: ikM)
            .isValidSignature(P256.Signing.ECDSASignature(derRepresentation: sigM), for: sigMInput))
        let finM = Q.mac(hs.macToPhone.finishedKey, Q.transcriptHash(ctx, t1, t2, idM, Q.item(0x33, sigM)))
        let t3 = idM + Q.item(0x33, sigM) + Q.item(0x34, finM)
        XCTAssertEqual(t3, v.data("t3"))
        let record3 = try Q.OneShotSealer(keys: hs.macToPhone).seal(t3, aad: Q.macAuthAAD(pid: pid))
        XCTAssertEqual(record3, v.data("macAuthRecord"))
        XCTAssertEqual(Q.open(record3, keys: hs.macToPhone, aad: Q.macAuthAAD(pid: pid)), t3)
        let macAuth = try XCTUnwrap(Q.parseAuthentication(t3, mac: true))
        XCTAssertEqual(macAuth.deviceID, v.inputs["macDeviceId"])
        XCTAssertEqual(macAuth.name, v.inputs["macName"])
        XCTAssertEqual(macAuth.identityKey, ikM)
        XCTAssertEqual(macAuth.identityItems, idM)
        XCTAssertTrue(Q.macEquals(macAuth.finished, finM))

        // M4: the phone's authentication.
        let idP = Q.item(0x40, Data(v.inputs["phoneDeviceId"]!.utf8)) + Q.item(0x41, Data(v.inputs["phoneName"]!.utf8))
            + Q.item(0x42, ikP) + Q.item(0x45, Data("android".utf8))
        let sigPInput = Q.signatureInput(mac: false, transcriptHash: Q.transcriptHash(ctx, t1, t2, t3, idP))
        XCTAssertEqual(sigPInput, v.data("phoneSignatureInput"))
        let sigP = v.input("phoneSignature")
        XCTAssertTrue(try P256.Signing.PublicKey(x963Representation: ikP)
            .isValidSignature(P256.Signing.ECDSASignature(derRepresentation: sigP), for: sigPInput))
        XCTAssertFalse(try P256.Signing.PublicKey(x963Representation: ikP)
            .isValidSignature(P256.Signing.ECDSASignature(derRepresentation: sigP), for: sigMInput), "contexts never cross")
        let finP = Q.mac(hs.phoneToMac.finishedKey, Q.transcriptHash(ctx, t1, t2, t3, idP, Q.item(0x43, sigP)))
        let t4 = idP + Q.item(0x43, sigP) + Q.item(0x44, finP)
        XCTAssertEqual(t4, v.data("t4"))
        XCTAssertEqual(try Q.OneShotSealer(keys: hs.phoneToMac).seal(t4, aad: Q.phoneAuthAAD(pid: pid)), v.data("phoneAuthRecord"))
        let phoneAuth = try XCTUnwrap(Q.parseAuthentication(t4, mac: false))
        XCTAssertEqual(phoneAuth.deviceID, v.inputs["phoneDeviceId"])
        XCTAssertEqual(phoneAuth.identityItems, idP)

        // Done, check code and the hand-over to the v1 session.
        let th4 = Q.transcriptHash(ctx, t1, t2, t3, t4)
        XCTAssertEqual(th4, v.data("th4"))
        let doneM = hs.doneMac(th4: th4)
        XCTAssertEqual(doneM, v.data("doneMac"))
        let th5 = Q.transcriptHash(ctx, t1, t2, t3, t4, Q.item(0x50, doneM))
        XCTAssertEqual(hs.donePhone(th4: th4, th5: th5), v.data("donePhone"))
        XCTAssertEqual(Int(hs.checkCode(th4: th4)), v.expected["checkCode"] as? Int)
        XCTAssertEqual(hs.sessionKey(th4: th4), v.data("sessionKey"))
        XCTAssertEqual(hs.sessionID(th4: th4), v.text("sessionId"))
        XCTAssertTrue(QrPairingMessage.isLowercaseUUID(hs.sessionID(th4: th4)))
    }

    // MARK: - Negative cases (§11.2 without network)

    func testEveryInvalidEphemeralKeyIsRejected() throws {
        let private1 = P256.KeyAgreement.PrivateKey()
        for (name, raw) in vector.invalidPoints {
            let data = try XCTUnwrap(Data(base64Encoded: raw))
            XCTAssertNil(Q.ephemeralKey(data), name)
            XCTAssertNil(Q.identityKey(data), name)
            XCTAssertNil(Q.sharedSecret(private1, peer: data), name)
        }
    }

    /// B-1: a coordinate sent as c + p is refused by the explicit range check itself, not only by
    /// CryptoKit; the reduced twin of the same point is accepted.
    func testUnreducedCoordinatesAreRejectedByTheExplicitCheck() throws {
        for (name, twin) in vector.reducedTwins {
            let unreduced = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(vector.invalidPoints[name])))
            let reduced = try XCTUnwrap(Data(base64Encoded: twin))
            XCTAssertFalse(Q.hasValidPointEncoding(unreduced), name)
            XCTAssertTrue(Q.hasValidPointEncoding(reduced), name)
            XCTAssertNotNil(Q.ephemeralKey(reduced), name)
            XCTAssertNotNil(Q.identityKey(reduced), name)
        }
        XCTAssertEqual(Set(vector.reducedTwins.keys), ["xPlusP", "yPlusP"])
        XCTAssertFalse(Q.hasValidPointEncoding(Data([0x04]) + Data(repeating: 0xFF, count: 64)))
    }

    /// B-1: an identity key that fails point validation makes the whole auth payload invalid.
    func testAnInvalidIdentityKeyInTheAuthPayloadIsRejected() throws {
        let v = vector
        let plaintext = try XCTUnwrap(Q.open(v.data("phoneAuthRecord"), keys: Q.EarlySecret(pairingSecret: v.input("ps"))
            .handshake(sharedSecret: v.data("z"), th2: v.data("th2")).phoneToMac, aad: Q.phoneAuthAAD(pid: v.input("pid"))))
        XCTAssertNotNil(Q.parseAuthentication(plaintext, mac: false))
        let key = v.input("phoneIdentityKey")
        let range = try XCTUnwrap(plaintext.range(of: key))
        for (name, raw) in vector.invalidPoints {
            let bad = try XCTUnwrap(Data(base64Encoded: raw))
            guard bad.count == 65 else { continue }
            var tampered = plaintext
            tampered.replaceSubrange(range, with: bad)
            XCTAssertNil(Q.parseAuthentication(tampered, mac: false), name)
        }
    }

    func testATamperedRecordOrWrongContextNeverOpens() throws {
        let v = vector
        let early = Q.EarlySecret(pairingSecret: v.input("ps"))
        let keys = early.handshake(sharedSecret: v.data("z"), th2: v.data("th2")).macToPhone
        let record = v.data("macAuthRecord"), pid = v.input("pid")
        XCTAssertNotNil(Q.open(record, keys: keys, aad: Q.macAuthAAD(pid: pid)))
        for index in [0, record.count / 2, record.count - 1] {
            var tampered = record
            tampered[index] ^= 0x01
            XCTAssertNil(Q.open(tampered, keys: keys, aad: Q.macAuthAAD(pid: pid)), "byte \(index)")
        }
        XCTAssertNil(Q.open(record, keys: keys, aad: Q.phoneAuthAAD(pid: pid)), "other direction's AAD")
        XCTAssertNil(Q.open(record, keys: keys, aad: Q.macAuthAAD(pid: Data(count: 16))), "other pid")
        let otherDirection = early.handshake(sharedSecret: v.data("z"), th2: v.data("th2")).phoneToMac
        XCTAssertNil(Q.open(record, keys: otherDirection, aad: Q.macAuthAAD(pid: pid)), "reflection")
        XCTAssertNil(Q.open(Data(count: 600), keys: keys, aad: Q.macAuthAAD(pid: pid)), "oversized")
    }

    func testAWrongSecretGivesAnotherBinder() {
        let v = vector
        let right = Q.EarlySecret(pairingSecret: v.input("ps"))
        let wrong = Q.EarlySecret(pairingSecret: Data(count: 32))
        let args = (v.data("ctx"), v.data("phoneEphemeralKey"), v.input("phoneNonce"))
        XCTAssertTrue(Q.macEquals(right.binder(context: args.0, phoneEphemeralKey: args.1, phoneNonce: args.2), v.data("binder")))
        XCTAssertFalse(Q.macEquals(wrong.binder(context: args.0, phoneEphemeralKey: args.1, phoneNonce: args.2), v.data("binder")))
    }

    func testAuthenticationPayloadsMustBeExact() {
        let t3 = vector.data("t3"), t4 = vector.data("t4")
        XCTAssertNotNil(Q.parseAuthentication(t3, mac: true))
        XCTAssertNil(Q.parseAuthentication(t3, mac: false), "a Mac payload is not a phone payload")
        XCTAssertNil(Q.parseAuthentication(t4, mac: true))
        XCTAssertNil(Q.parseAuthentication(t3 + Q.item(0x35, Data([1])), mac: true), "extra item")
        XCTAssertNil(Q.parseAuthentication(t3.dropLast(), mac: true), "truncated")
        let upper = Data(String(decoding: t4, as: UTF8.self).uppercased().utf8)
        XCTAssertNil(Q.parseAuthentication(upper, mac: false))
        // Phone deviceId in upper case (N6) and another platform (decision A).
        let v = vector
        let base = Q.item(0x41, Data("P".utf8)) + Q.item(0x42, v.input("phoneIdentityKey"))
        let tail = Q.item(0x43, Data(repeating: 1, count: 70)) + Q.item(0x44, Data(count: 32))
        let upperID = Q.item(0x40, Data(v.inputs["phoneDeviceId"]!.uppercased().utf8)) + base + Q.item(0x45, Data("android".utf8)) + tail
        XCTAssertNil(Q.parseAuthentication(upperID, mac: false))
        let macOS = Q.item(0x40, Data(v.inputs["phoneDeviceId"]!.utf8)) + base + Q.item(0x45, Data("macos".utf8)) + tail
        XCTAssertNil(Q.parseAuthentication(macOS, mac: false))
        let ok = Q.item(0x40, Data(v.inputs["phoneDeviceId"]!.utf8)) + base + Q.item(0x45, Data("android".utf8)) + tail
        XCTAssertNotNil(Q.parseAuthentication(ok, mac: false))
    }

    // MARK: - Strict messages (N5)

    private let id = "3f2c9e1a-7b4d-4c8e-9a21-5d6e7f809a1b"

    func testEveryMessageRoundTrips() {
        let messages: [QrPairingMessage] = [
            .initiate(handshakeID: id, pid: Data(count: 16), ephemeralKey: vector.data("phoneEphemeralKey"), nonce: Data(count: 32), binder: Data(count: 32)),
            .response(handshakeID: id, ephemeralKey: vector.data("macEphemeralKey"), nonce: Data(count: 32)),
            .macAuth(handshakeID: id, record: vector.data("macAuthRecord")),
            .phoneAuth(handshakeID: id, record: vector.data("phoneAuthRecord")),
            .done(handshakeID: id, mac: Data(count: 32)),
        ] + QrPairingMessage.RejectReason.allCases.map { .reject(handshakeID: id, reason: $0) }
        for message in messages { XCTAssertEqual(QrPairingMessage.decode(message.encoded), message, message.encoded) }
    }

    func testAnythingNotExactlyTheSchemaIsRejected() {
        let good = QrPairingMessage.done(handshakeID: id, mac: Data(count: 32)).encoded
        let mac = Data(count: 32).base64EncodedString()
        let bad = [
            good.replacingOccurrences(of: "}", with: ",\"extra\":\"x\"}"),                        // unknown key
            good.replacingOccurrences(of: "}", with: ",\"mac\":\"\(mac)\"}"),                      // duplicate key
            good.replacingOccurrences(of: id, with: id.uppercased()),                             // upper-case id
            good.replacingOccurrences(of: mac, with: Data(count: 31).base64EncodedString()),     // wrong size
            good.replacingOccurrences(of: "\"\(mac)\"", with: "\"\(mac.dropLast())\""),           // no padding
            good + "x", "[" + good + "]", "", "{}",
            good.replacingOccurrences(of: "qrpair.done", with: "qrpair.unknown"),
            good.replacingOccurrences(of: "qrpair.done", with: "pairing.confirm"),
            "{\"kind\":\"qrpair.reject\",\"sessionId\":\"\(id)\",\"reason\":\"nope\"}",
            "{\"kind\":\"qrpair.done\",\"sessionId\":\"\(id)\",\"mac\":\"\\u0041\(mac.dropFirst())\"}",  // escape
            "{\"kind\":\"qrpair.done\",\"sessionId\":\"\(id)\",\"mac\":{\"x\":1}}",                   // nested
        ]
        for line in bad { XCTAssertNil(QrPairingMessage.decode(line), line) }
        let initiate = QrPairingMessage.initiate(handshakeID: id, pid: Data(count: 16), ephemeralKey: vector.data("phoneEphemeralKey"),
                                                 nonce: Data(count: 32), binder: Data(count: 32)).encoded
        for version in ["true", "\"1\"", "2", "1.0", "01", "-1", "1e0"] {
            XCTAssertNil(QrPairingMessage.decode(initiate.replacingOccurrences(of: "\"v\":1", with: "\"v\":\(version)")), version)
        }
    }

    /// B-2: the line is printable ASCII (0x20-0x7E) on the raw bytes; no Unicode equivalence, no control
    /// characters, not even JSON whitespace other than the space.
    func testOnlyPrintableAsciiLinesAreDecoded() {
        let good = QrPairingMessage.response(handshakeID: id, ephemeralKey: vector.data("phoneEphemeralKey"),
                                             nonce: Data(count: 32)).encoded
        XCTAssertNotNil(QrPairingMessage.decode(good))
        XCTAssertNotNil(QrPairingMessage.decode(good.replacingOccurrences(of: ",", with: " , ")), "space stays allowed")
        let kelvin = good.replacingOccurrences(of: "ephemeralKey", with: "ephemeral\u{212A}ey")
        XCTAssertTrue("ephemeral\u{212A}ey" == "ephemeralKey", "Swift equates them, which is why the check is on bytes")
        let bad = [
            kelvin,                                                                          // KELVIN SIGN spoofing "K"
            good.replacingOccurrences(of: "\"nonce\"", with: "\"n\u{043E}nce\""),            // Cyrillic o
            good.replacingOccurrences(of: "\"kind\"", with: "\"kind\u{0301}\""),             // combining mark
            good.replacingOccurrences(of: ",", with: "\u{00A0},"),                            // no-break space
            good.replacingOccurrences(of: ",", with: "\t,"), good.replacingOccurrences(of: ",", with: "\n,"),
            good.replacingOccurrences(of: ",", with: "\r,"), good + "\n",                      // control characters
            good.replacingOccurrences(of: "}", with: "\u{0000}}"), good.replacingOccurrences(of: "}", with: "\u{007F}}"),
            "\u{FEFF}" + good,                                                                 // byte-order mark
        ]
        for line in bad {
            XCTAssertNil(QrPairingMessage.decode(line), line.debugDescription)
            XCTAssertNil(StrictJSON.object(line), line.debugDescription)
        }
    }

    /// B-4: a direction key seals one record; the second attempt fails. The first call consumes the sealer
    /// even if AES-GCM threw, which valid `DirectionKeys` (32-byte key, 12-byte IV) never make it do.
    func testASealerSealsExactlyOnce() throws {
        let v = vector
        let keys = Q.EarlySecret(pairingSecret: v.input("ps")).handshake(sharedSecret: v.data("z"), th2: v.data("th2")).macToPhone
        let aad = Q.macAuthAAD(pid: v.input("pid"))
        let sealer = Q.OneShotSealer(keys: keys)
        XCTAssertEqual(try sealer.seal(v.data("t3"), aad: aad), v.data("macAuthRecord"))
        XCTAssertThrowsError(try sealer.seal(v.data("t3"), aad: aad)) { XCTAssertEqual($0 as? Q.OneShotSealer.Failure, .alreadyUsed) }
        XCTAssertThrowsError(try sealer.seal(Data("other".utf8), aad: aad), "another plaintext under the same nonce")
        XCTAssertThrowsError(try sealer.seal(v.data("t3"), aad: Q.phoneAuthAAD(pid: v.input("pid"))), "another AAD")
    }

    /// B-4: `pid` compares in constant time and only as 16 bytes.
    func testPidComparison() {
        let pid = vector.input("pid")
        XCTAssertTrue(Q.pidEquals(pid, Data(pid)))
        var other = pid
        other[other.startIndex + 15] ^= 0x01
        XCTAssertFalse(Q.pidEquals(pid, other))
        XCTAssertFalse(Q.pidEquals(pid, Data(count: 16)))
        XCTAssertFalse(Q.pidEquals(pid, pid.prefix(15)))
        XCTAssertFalse(Q.pidEquals(pid + Data([0]), pid + Data([0])), "17 bytes never match")
        XCTAssertFalse(Q.pidEquals(Data(), Data()))
    }

    func testRandomMutationsNeverCrash() {
        var generator = SystemRandomNumberGenerator()
        let seeds = [vector.text("uri"), QrPairingMessage.macAuth(handshakeID: id, record: vector.data("macAuthRecord")).encoded]
        for seed in seeds {
            for _ in 0..<2_000 {
                var scalars = Array(seed.unicodeScalars)
                for _ in 0..<Int.random(in: 1...4, using: &generator) {
                    let index = Int.random(in: 0..<scalars.count, using: &generator)
                    switch Int.random(in: 0..<3, using: &generator) {
                    case 0: scalars[index] = Unicode.Scalar(UInt8.random(in: 0x20...0x7E, using: &generator))
                    case 1: scalars.remove(at: index)
                    default: scalars.insert(Unicode.Scalar(UInt8.random(in: 0...0xFF, using: &generator)), at: index)
                    }
                    if scalars.isEmpty { break }
                }
                var text = String.UnicodeScalarView()
                text.append(contentsOf: scalars)
                _ = Q.scan(String(text))
                _ = QrPairingMessage.decode(String(text))
            }
        }
        for _ in 0..<2_000 {
            let bytes = Data((0..<Int.random(in: 0...200, using: &generator)).map { _ in UInt8.random(in: 0...0xFF, using: &generator) })
            _ = Q.parseAuthentication(bytes, mac: Bool.random(using: &generator))
        }
    }
}
