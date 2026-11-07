import Foundation
import XCTest
@testable import BridgeyMac

/// Security v2 P1: Record Layer v2 (protocol/record-layer-v2.md). Shared vectors with
/// RecordLayerV2Test.kt; every negative case must fail closed.
final class RecordLayerV2Tests: XCTestCase {
    private lazy var vector: [String: String] = loadVector()
    private typealias V2 = RecordLayerV2

    // MARK: - Vectors

    func testExpandLabelMatchesRfc8448Trace() {
        let secret = hex("rfc8448.secret")
        XCTAssertEqual(V2.expandLabel(secret, label: "key", context: Data(), length: 16, prefix: "tls13 "), hex("rfc8448.key"))
        XCTAssertEqual(V2.expandLabel(secret, label: "iv", context: Data(), length: 12, prefix: "tls13 "), hex("rfc8448.iv"))
    }

    func testKeyScheduleMatchesSharedVectors() throws {
        let schedule = try RecordKeySchedule(trafficSecret: hex("trafficSecret"))
        XCTAssertEqual(schedule.sessionId, hex("sid"))
        XCTAssertEqual(V2.Instance.control, hex("instance.ctl"))
        XCTAssertEqual(V2.Instance.counter(opener: .initiator, value: 1), hex("instance.input1"))
        XCTAssertEqual(V2.Instance.counter(opener: .initiator, value: 2), hex("instance.input2"))
        XCTAssertEqual(V2.Instance.counter(opener: .responder, value: 1), hex("instance.inputR1"))
        XCTAssertEqual(V2.Instance.bleLink(required("bleLinkId")), hex("instance.ble"))
        let cases: [(String, V2.Channel)] = [("ctl", .control), ("input1", .input), ("input2", .input), ("inputR1", .input), ("ble", .ble)]
        for (name, channel) in cases {
            for direction in [V2.Direction.initiatorToResponder, .responderToInitiator] {
                let keys = schedule.directionKeys(channel: channel, instance: hex("instance.\(name)"), direction: direction)
                XCTAssertEqual(keys.key, hex("key.\(name).\(direction.label)"), "\(name) \(direction.label)")
                XCTAssertEqual(keys.iv, hex("iv.\(name).\(direction.label)"), "\(name) \(direction.label)")
            }
        }
    }

    func testSealedRecordsMatchSharedVectors() throws {
        let schedule = try RecordKeySchedule(trafficSecret: hex("trafficSecret"))
        let control = try schedule.open(channel: .control, instance: V2.Instance.control, role: .initiator)
        XCTAssertEqual(try control.sealer.seal(hex("plaintext.ctl.i2r.0")), hex("record.ctl.i2r.0"))
        XCTAssertEqual(try control.sealer.seal(hex("plaintext.ctl.i2r.1")), hex("record.ctl.i2r.1"))
        let input = try schedule.open(channel: .input, instance: hex("instance.input1"), role: .responder)
        XCTAssertEqual(try input.sealer.seal(hex("plaintext.input1.r2i.0")), hex("record.input1.r2i.0"))
        let ble = try schedule.open(channel: .ble, instance: hex("instance.ble"), role: .initiator)
        XCTAssertEqual(try ble.sealer.seal(hex("plaintext.ble.i2r.0")), hex("record.ble.i2r.0"))
    }

    func testVectorRecordsOpenOnTheReceivingSide() throws {
        let schedule = try RecordKeySchedule(trafficSecret: hex("trafficSecret"))
        let responder = try schedule.open(channel: .control, instance: V2.Instance.control, role: .responder)
        XCTAssertEqual(try responder.opener.open(hex("record.ctl.i2r.0")), hex("plaintext.ctl.i2r.0"))
        XCTAssertEqual(try responder.opener.open(hex("record.ctl.i2r.1")), hex("plaintext.ctl.i2r.1"))
    }

    // MARK: - Round trip and ordering

    func testRoundTripInBothDirections() throws {
        let (initiator, responder) = try pair()
        for i in 0..<5 {
            let message = Data("i2r \(i)".utf8)
            XCTAssertEqual(try responder.opener.open(initiator.sealer.seal(message)), message)
            let reply = Data("r2i \(i)".utf8)
            XCTAssertEqual(try initiator.opener.open(responder.sealer.seal(reply)), reply)
        }
        XCTAssertEqual(initiator.sealer.nextSequence, 5)
    }

    func testReplayIsRejectedAndClosesTheOpener() throws {
        let (initiator, responder) = try pair()
        let record = try initiator.sealer.seal(Data("find.start".utf8))
        _ = try responder.opener.open(record)
        XCTAssertThrowsError(try responder.opener.open(record)) { XCTAssertEqual($0 as? V2.RecordError, .rejected) }
        // Fail closed: even the next authentic record is refused now.
        let next = try initiator.sealer.seal(Data("next".utf8))
        XCTAssertThrowsError(try responder.opener.open(next)) { XCTAssertEqual($0 as? V2.RecordError, .closed) }
        XCTAssertTrue(responder.opener.isClosed)
    }

    func testDuplicateOldAndSkippedSequencesAreRejected() throws {
        // Old sequence: a record from before the latest one.
        var (initiator, responder) = try pair()
        let first = try initiator.sealer.seal(Data("0".utf8))
        let second = try initiator.sealer.seal(Data("1".utf8))
        _ = try responder.opener.open(first)
        _ = try responder.opener.open(second)
        XCTAssertThrowsError(try responder.opener.open(first))

        // Reorder / gap: a "higher sequence" is never accepted ahead of its turn (F6).
        (initiator, responder) = try pair()
        _ = try initiator.sealer.seal(Data("dropped".utf8))
        let later = try initiator.sealer.seal(Data("later".utf8))
        XCTAssertThrowsError(try responder.opener.open(later)) { XCTAssertEqual($0 as? V2.RecordError, .rejected) }
    }

    // MARK: - Tampering

    func testModifiedCiphertextTagAndHeaderAreRejected() throws {
        let record = try pair().initiator.sealer.seal(Data("clipboard.update".utf8))
        for index in [0, 1, 2, 3, 6, V2.headerBytes, record.count - 1] {
            let (_, responder) = try pair()
            var forged = record
            forged[forged.startIndex + index] ^= 0x01
            XCTAssertThrowsError(try responder.opener.open(forged), "byte \(index)") {
                XCTAssertEqual($0 as? V2.RecordError, .rejected)
            }
        }
    }

    func testForgedHeaderWithConsistentLengthIsRejected() throws {
        // A header rewritten to another channel or direction, length kept consistent.
        let record = try pair().initiator.sealer.seal(Data("input event".utf8))
        for (offset, value) in [(1, V2.Channel.input.rawValue), (2, V2.Direction.responderToInitiator.rawValue), (0, UInt8(1))] {
            let (_, responder) = try pair()
            var forged = record
            forged[forged.startIndex + offset] = value
            XCTAssertThrowsError(try responder.opener.open(forged))
        }
    }

    func testModifiedAssociatedDataIsRejected() throws {
        // Same keys, another sid in the AAD: a record cannot move to another session.
        let secret = Data(repeating: 7, count: 32)
        let sender = try RecordKeySchedule(trafficSecret: secret).open(channel: .control, instance: V2.Instance.control, role: .initiator)
        let record = try sender.sealer.seal(Data("payload".utf8))
        let otherSession = try RecordKeySchedule(trafficSecret: Data(repeating: 8, count: 32))
            .open(channel: .control, instance: V2.Instance.control, role: .responder)
        XCTAssertThrowsError(try otherSession.opener.open(record))
        // Truncated and extended records (length no longer matches).
        for forged in [record.dropLast(), record + Data([0]), record.prefix(V2.headerBytes + V2.tagBytes - 1)] {
            let receiver = try RecordKeySchedule(trafficSecret: secret).open(channel: .control, instance: V2.Instance.control, role: .responder)
            XCTAssertThrowsError(try receiver.opener.open(Data(forged)))
        }
    }

    // MARK: - Direction and key separation

    func testReflectedRecordIsRejected() throws {
        // F4: the initiator must not accept its own record as coming from the responder.
        let (initiator, _) = try pair()
        let record = try initiator.sealer.seal(Data("clipboard.update".utf8))
        XCTAssertThrowsError(try initiator.opener.open(record))
    }

    func testReflectedRecordWithRewrittenDirectionIsRejected() throws {
        let (initiator, _) = try pair()
        var record = try initiator.sealer.seal(Data("clipboard.update".utf8))
        record[record.startIndex + 2] = V2.Direction.responderToInitiator.rawValue
        XCTAssertThrowsError(try initiator.opener.open(record))
    }

    func testKeysAreSeparatedByDirectionChannelInstanceAndSecret() throws {
        let schedule = try RecordKeySchedule(trafficSecret: Data(repeating: 1, count: 32))
        var seen = Set<Data>()
        for channel in V2.Channel.allCases {
            for instance in [V2.Instance.control, V2.Instance.counter(opener: .initiator, value: 1),
                             V2.Instance.counter(opener: .responder, value: 1), V2.Instance.counter(opener: .initiator, value: 2)] {
                for direction in [V2.Direction.initiatorToResponder, .responderToInitiator] {
                    let keys = schedule.directionKeys(channel: channel, instance: instance, direction: direction)
                    XCTAssertTrue(seen.insert(keys.key).inserted, "key reused for \(channel) \(direction)")
                    XCTAssertTrue(seen.insert(keys.iv).inserted, "iv reused for \(channel) \(direction)")
                }
            }
        }
        let other = try RecordKeySchedule(trafficSecret: Data(repeating: 2, count: 32))
        XCTAssertFalse(seen.contains(other.directionKeys(channel: .control, instance: V2.Instance.control, direction: .initiatorToResponder).key))
        XCTAssertNotEqual(other.sessionId, schedule.sessionId)
    }

    func testRecordSealedForAnotherChannelIsRejected() throws {
        let schedule = try RecordKeySchedule(trafficSecret: Data(repeating: 3, count: 32))
        let receiverSchedule = try RecordKeySchedule(trafficSecret: Data(repeating: 3, count: 32))
        let video = try schedule.open(channel: .video, instance: V2.Instance.counter(opener: .initiator, value: 1), role: .initiator)
        let input = try receiverSchedule.open(channel: .input, instance: V2.Instance.counter(opener: .initiator, value: 1), role: .responder)
        XCTAssertThrowsError(try input.opener.open(video.sealer.seal(Data("frame".utf8))))
    }

    // MARK: - Channel instance (nonce reuse on reopen)

    func testReopenedChannelGetsAFreshNonceSpace() throws {
        // The serious review finding: stop and reopen the input channel in the same session. The
        // first record of the new instance must not share (key, nonce) with the old one, and an old
        // instance's record must not open on the new one.
        let secret = Data(repeating: 4, count: 32)
        let mac = try RecordKeySchedule(trafficSecret: secret)
        let phone = try RecordKeySchedule(trafficSecret: secret)
        let first = try mac.open(channel: .input, instance: V2.Instance.counter(opener: .initiator, value: 1), role: .initiator)
        let firstReceiver = try phone.open(channel: .input, instance: V2.Instance.counter(opener: .initiator, value: 1), role: .responder)
        let tap = Data("tap 100,200".utf8)
        let oldRecord = try first.sealer.seal(tap)
        XCTAssertEqual(try firstReceiver.opener.open(oldRecord), tap)

        let second = try mac.open(channel: .input, instance: V2.Instance.counter(opener: .initiator, value: 2), role: .initiator)
        let secondReceiver = try phone.open(channel: .input, instance: V2.Instance.counter(opener: .initiator, value: 2), role: .responder)
        let newRecord = try second.sealer.seal(tap)
        XCTAssertNotEqual(newRecord, oldRecord, "same plaintext at sequence 0 must not repeat the ciphertext")
        XCTAssertThrowsError(try secondReceiver.opener.open(oldRecord), "an old instance's record replayed on the new instance")
        let a = mac.directionKeys(channel: .input, instance: V2.Instance.counter(opener: .initiator, value: 1), direction: .initiatorToResponder)
        let b = mac.directionKeys(channel: .input, instance: V2.Instance.counter(opener: .initiator, value: 2), direction: .initiatorToResponder)
        XCTAssertNotEqual(a.key, b.key)
        XCTAssertNotEqual(a.iv, b.iv)
    }

    func testChannelInstanceCollisionIsRefused() throws {
        let schedule = try RecordKeySchedule(trafficSecret: Data(repeating: 5, count: 32))
        let instance = V2.Instance.counter(opener: .initiator, value: 1)
        _ = try schedule.open(channel: .input, instance: instance, role: .initiator)
        // Reopening with the same instance - in either role - would restart the sequence at 0 under
        // the same key: refused.
        for role in [V2.Role.initiator, .responder] {
            XCTAssertThrowsError(try schedule.open(channel: .input, instance: instance, role: role)) {
                XCTAssertEqual($0 as? V2.RecordError, .instanceReused)
            }
        }
        // The same instance bytes on another channel are a different key space.
        XCTAssertNoThrow(try schedule.open(channel: .video, instance: instance, role: .initiator))
        // The opener byte keeps both peers' counters apart.
        XCTAssertNoThrow(try schedule.open(channel: .input, instance: V2.Instance.counter(opener: .responder, value: 1), role: .initiator))
    }

    func testInvalidInputsAreRefused() {
        XCTAssertThrowsError(try RecordKeySchedule(trafficSecret: Data(repeating: 0, count: 16)))
        let schedule = try? RecordKeySchedule(trafficSecret: Data(repeating: 6, count: 32))
        XCTAssertThrowsError(try schedule?.open(channel: .input, instance: Data(), role: .initiator))
        XCTAssertThrowsError(try schedule?.open(channel: .input, instance: Data(repeating: 1, count: 33), role: .initiator))
        // Limits outside the profile are refused instead of crashing (Swift) or wrapping (Kotlin).
        XCTAssertThrowsError(try schedule?.open(channel: .video, instance: V2.Instance.control, role: .initiator, maxPlaintext: -1))
        XCTAssertThrowsError(try schedule?.open(channel: .video, instance: V2.Instance.control, role: .initiator, maxPlaintext: Int.max))
        XCTAssertThrowsError(try schedule?.open(channel: .video, instance: V2.Instance.control, role: .initiator, recordLimit: 0))
        XCTAssertThrowsError(try schedule?.open(channel: .video, instance: V2.Instance.control, role: .initiator, recordLimit: .max))
    }

    // MARK: - Limits

    func testSequenceLimitClosesBothSides() throws {
        let (initiator, responder) = try pair(recordLimit: 3)
        for i in 0..<3 { _ = try responder.opener.open(initiator.sealer.seal(Data([UInt8(i)]))) }
        XCTAssertThrowsError(try initiator.sealer.seal(Data([3]))) { XCTAssertEqual($0 as? V2.RecordError, .limitReached) }
        XCTAssertEqual(initiator.sealer.nextSequence, 3, "a refused record uses no sequence")
        // A peer that ignores its limit cannot make the receiver go past it.
        let (unlimited, limited) = try pair(senderLimit: 10, receiverLimit: 2)
        for i in 0..<2 { _ = try limited.opener.open(unlimited.sealer.seal(Data([UInt8(i)]))) }
        XCTAssertThrowsError(try limited.opener.open(unlimited.sealer.seal(Data([2])))) {
            XCTAssertEqual($0 as? V2.RecordError, .limitReached)
        }
        XCTAssertTrue(limited.opener.isClosed)
    }

    func testDefaultLimitIsTwoToThe24() {
        XCTAssertEqual(V2.defaultRecordLimit, 16_777_216)
    }

    func testOversizedPlaintextIsRefusedWithoutUsingASequence() throws {
        let (initiator, responder) = try pair(maxPlaintext: 8)
        XCTAssertThrowsError(try initiator.sealer.seal(Data(count: 9))) { XCTAssertEqual($0 as? V2.RecordError, .tooLarge) }
        XCTAssertEqual(try responder.opener.open(initiator.sealer.seal(Data(count: 8))), Data(count: 8))
    }

    func testEmptyPlaintextRoundTrips() throws {
        let (initiator, responder) = try pair()
        XCTAssertEqual(try responder.opener.open(initiator.sealer.seal(Data())), Data())
    }

    // MARK: - Helpers

    private typealias Side = (sealer: RecordSealer, opener: RecordOpener)

    private func pair(maxPlaintext: Int = V2.defaultMaxPlaintext, recordLimit: UInt64 = V2.defaultRecordLimit) throws -> (initiator: Side, responder: Side) {
        try pair(senderLimit: recordLimit, receiverLimit: recordLimit, maxPlaintext: maxPlaintext)
    }

    private func pair(senderLimit: UInt64, receiverLimit: UInt64, maxPlaintext: Int = V2.defaultMaxPlaintext) throws -> (initiator: Side, responder: Side) {
        let secret = Data(repeating: 9, count: 32)
        let initiator = try RecordKeySchedule(trafficSecret: secret)
            .open(channel: .control, instance: V2.Instance.control, role: .initiator, maxPlaintext: maxPlaintext, recordLimit: senderLimit)
        let responder = try RecordKeySchedule(trafficSecret: secret)
            .open(channel: .control, instance: V2.Instance.control, role: .responder, maxPlaintext: maxPlaintext, recordLimit: receiverLimit)
        return (initiator, responder)
    }

    private func loadVector() -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/record-v2.properties")
            .standardizedFileURL
        let content = try! String(contentsOf: url, encoding: .utf8)
        return Dictionary(uniqueKeysWithValues: content.split(whereSeparator: { $0.isNewline })
            .filter { !$0.hasPrefix("#") }
            .map { line in
                let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                return (String(pair[0]), String(pair[1]))
            })
    }

    private func required(_ key: String) -> String {
        guard let value = vector[key] else { XCTFail("Missing test vector property: \(key)"); return "" }
        return value
    }

    private func hex(_ key: String) -> Data {
        let value = Array(required(key).utf8)
        var data = Data()
        var index = 0
        while index + 1 < value.count {
            guard let byte = UInt8(String(decoding: value[index...index + 1], as: UTF8.self), radix: 16) else {
                XCTFail("Invalid hex test vector property: \(key)")
                return Data()
            }
            data.append(byte)
            index += 2
        }
        return data
    }
}
