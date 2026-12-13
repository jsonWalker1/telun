import CryptoKit
import XCTest
@testable import BridgeyMac

/// TLS step 4: the pure part of QR pairing over TLS against the shared vectors (docs/architecture/security/tls13/vectors/pair-v1.json,
/// generated with Python and verified with OpenSSL). The file is read from the repository, never copied.
final class PairTlsTests: XCTestCase {
    private func hex(_ s: String) -> Data {
        var d = Data(); var i = s.startIndex
        while i < s.endIndex { let j = s.index(i, offsetBy: 2); d.append(UInt8(s[i..<j], radix: 16)!); i = j }
        return d
    }

    private func document() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/architecture/security/tls13/vectors/pair-v1.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    private func inputs(_ i: [String: String], overrides o: [String: String] = [:]) -> PairTls.Inputs {
        func pick(_ key: String, _ input: String) -> Data { hex(o[key] ?? i[input]!) }
        return PairTls.Inputs(ps: pick("ps", "ps_hex"), pid: pick("pid", "pid_hex"), nonce: pick("nonce", "nonce_hex"),
                              exporter: pick("exp", "exporter_hex"), offererID: o["idO"] ?? i["id_offerer"]!, scannerID: o["idS"] ?? i["id_scanner"]!,
                              offererIdentityKey: pick("ikO", "ik_offerer_pub_hex"), scannerIdentityKey: pick("ikS", "ik_scanner_pub_hex"),
                              offererLeaf: pick("leafO", "leaf_offerer_pub_hex"), scannerLeaf: pick("leafS", "leaf_scanner_pub_hex"))
    }

    func testEveryValueOfTheVectorsIsRebuiltByteForByte() throws {
        let doc = try document()
        let i = doc["inputs"] as! [String: String]
        let e = doc["expected"] as! [String: String]
        let input = inputs(i)
        XCTAssertEqual(PairTls.bindKey(ps: input.ps, pid: input.pid), hex(e["k_bind_hex"]!))
        let binder = PairTls.binder(input)
        XCTAssertEqual(binder, hex(e["binder_hex"]!))
        let t = PairTls.transcript(input, binder: binder)
        XCTAssertEqual(t, hex(e["transcript_hex"]!))
        XCTAssertEqual(PairTls.context(.offerer, transcript: t), hex(e["ctx_offerer_hex"]!))
        XCTAssertEqual(PairTls.context(.scanner, transcript: t), hex(e["ctx_scanner_hex"]!))
        let kDone = PairTls.doneKey(ps: input.ps, exporter: input.exporter)
        XCTAssertEqual(kDone, hex(e["k_done_hex"]!))
        XCTAssertEqual(PairTls.code(doneKey: kDone, transcript: t), e["code"])
        XCTAssertEqual(PairTls.offererMac(doneKey: kDone, transcript: t), hex(e["mac_offerer_hex"]!))
        XCTAssertEqual(PairTls.scannerMac(doneKey: kDone, transcript: t), hex(e["mac_scanner_hex"]!))
        XCTAssertTrue(PairTls.verify(publicKey: input.offererIdentityKey, message: PairTls.context(.offerer, transcript: t), signature: hex(e["sig_offerer_hex"]!)))
        XCTAssertTrue(PairTls.verify(publicKey: input.scannerIdentityKey, message: PairTls.context(.scanner, transcript: t), signature: hex(e["sig_scanner_hex"]!)))
        XCTAssertFalse(PairTls.verify(publicKey: input.offererIdentityKey, message: PairTls.context(.scanner, transcript: t), signature: hex(e["sig_offerer_hex"]!)),
                       "an offerer signature is never a scanner one")
    }

    func testEveryNegativeCaseChangesTheBindingsAndFailsBothSignatures() throws {
        let doc = try document()
        let i = doc["inputs"] as! [String: String]
        let e = doc["expected"] as! [String: String]
        let negatives = doc["negative"] as! [[String: Any]]
        XCTAssertEqual(negatives.count, 10)
        for n in negatives {
            let input = inputs(i, overrides: n["overrides"] as! [String: String])
            let binder = PairTls.binder(input)
            XCTAssertEqual(binder, hex(n["binder_hex"] as! String), "\(n["name"]!)")
            let t = PairTls.transcript(input, binder: binder)
            XCTAssertEqual(t, hex(n["transcript_hex"] as! String), "\(n["name"]!)")
            XCTAssertFalse(PairTls.verify(publicKey: hex(i["ik_offerer_pub_hex"]!), message: PairTls.context(.offerer, transcript: t), signature: hex(e["sig_offerer_hex"]!)))
            XCTAssertFalse(PairTls.verify(publicKey: hex(i["ik_scanner_pub_hex"]!), message: PairTls.context(.scanner, transcript: t), signature: hex(e["sig_scanner_hex"]!)))
            XCTAssertEqual(PairTls.offererMac(doneKey: PairTls.doneKey(ps: input.ps, exporter: input.exporter), transcript: t), hex(n["mac_offerer_hex"] as! String))
        }
    }

    func testASourceThatKeepsSendingWrongBindersIsRefusedForTheRestOfTheOffer() {
        var limit = PairTls.SourceLimit()
        for _ in 0..<(PairTls.SourceLimit.maxBadBinders - 1) { limit.recordBadBinder(from: "192.168.0.50") }
        XCTAssertTrue(limit.allows("192.168.0.50"), "below the limit")
        limit.recordBadBinder(from: "192.168.0.50")
        XCTAssertFalse(limit.allows("192.168.0.50"))
        XCTAssertTrue(limit.allows("192.168.0.72"), "another source is not affected")
        limit.reset()
        XCTAssertTrue(limit.allows("192.168.0.50"), "a new offer starts clean")
    }

    /// PV1-3: idle pair-v1 connections are bounded in time, in number and per source, and do not outlive the offer.
    func testIdlePairingConnectionsAreBoundedAndExpire() {
        typealias Idle = PairTls.IdleChannels<NSObject>
        var idle = Idle()
        let a = (0..<Idle.maxPerSource).map { _ in NSObject() }
        for channel in a { XCTAssertNil(idle.admit(channel, source: "10.0.0.5", now: 0)) }
        let fifth = NSObject()
        XCTAssertTrue(idle.admit(fifth, source: "10.0.0.5", now: 1) === a[0], "the source's oldest makes room")
        XCTAssertEqual(idle.entries.count, Idle.maxPerSource)

        var others: [NSObject] = []
        while idle.entries.count < Idle.maxTotal {
            let channel = NSObject()
            others.append(channel)
            XCTAssertNil(idle.admit(channel, source: "10.0.1.\(others.count)", now: 2))
        }
        XCTAssertTrue(idle.admit(NSObject(), source: "10.0.2.1", now: 3) === a[1], "full: the oldest of the busiest source goes")
        XCTAssertEqual(idle.entries.count, Idle.maxTotal)

        XCTAssertTrue(idle.remove(others[0]), "pair.bind arrived")
        XCTAssertFalse(idle.remove(others[0]), "only once")
        XCTAssertTrue(idle.expired(now: Idle.bindTimeout - 0.1).isEmpty)
        let expired = idle.expired(now: Idle.bindTimeout + 1)
        XCTAssertEqual(expired.count, 3, "the three still from t=0..1 of 10.0.0.5")
        XCTAssertTrue(expired.contains { $0 === fifth })
        XCTAssertEqual(idle.removeAll().count, Idle.maxTotal - 1 - 3, "the offer ended: every other idle connection")
        XCTAssertTrue(idle.entries.isEmpty)
    }

    func testTheCodecRoundTripsAndRefusesMalformedLines() {
        let bind = PairTls.Message.bind(pid: Data(repeating: 1, count: 16), nonce: Data(repeating: 2, count: 32), scannerID: "id",
                                        scannerKey: Data(repeating: 4, count: 65), scannerName: "Phone", platform: "android", binder: Data(repeating: 3, count: 32))
        for message in [bind, .offerer(offererID: "m", offererKey: Data(repeating: 4, count: 65), offererName: "Mac", signature: Data([1, 2])),
                        .scanner(signature: Data([9])), .accept(mac: Data(repeating: 5, count: 32)), .done(mac: Data(repeating: 6, count: 32)),
                        .reject(reason: "declined")] {
            let line = PairTls.encode(message)
            XCTAssertEqual(line.last, 0x0A)
            XCTAssertEqual(PairTls.decode(line.dropLast()), message)
        }
        XCTAssertNil(PairTls.decode(Data(#"{"v":2,"kind":"pair.done","mac":"AAAA"}"#.utf8)), "another version")
        XCTAssertNil(PairTls.decode(Data(#"{"v":1,"kind":"pair.accept","mac":"AAAA"}"#.utf8)), "a short MAC")
        XCTAssertNil(PairTls.decode(Data(#"{"v":1,"kind":"qrpair.init"}"#.utf8)), "an unknown kind")
        XCTAssertNil(PairTls.decode(Data(repeating: 0x20, count: PairTls.maxLineBytes + 1)), "oversized")
    }
}
