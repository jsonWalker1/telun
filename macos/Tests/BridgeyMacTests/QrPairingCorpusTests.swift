import XCTest
@testable import BridgeyMac

/// M2.4-T3: the shared, hand-authored corpus protocol/test-vectors/qr-pairing-v1-corpus.json. The expectations
/// come from docs/QR_PAIRING_V1.md, not from this implementation; the Android test reads the same file. A case
/// the two platforms disagree on is a finding to report, not an expectation to edit.
final class QrPairingCorpusTests: XCTestCase {
    private struct Corpus {
        let scan: [(name: String, input: String, expect: String)]
        let messages: [(name: String, line: String, expect: String)]
    }

    private lazy var corpus: Corpus = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/qr-pairing-v1-corpus.json")
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let scan = (json["scan"] as! [[String: String]]).map { ($0["name"]!, $0["input"]!, $0["expect"]!) }
        let messages = (json["messages"] as! [[String: String]]).map { ($0["name"]!, $0["line"]!, $0["expect"]!) }
        return Corpus(scan: scan, messages: messages)
    }()

    private func name(of result: QrPairingV1.ScanResult) -> String {
        switch result {
        case .payload: return "payload"
        case .notBridgey: return "notBridgey"
        case .newerVersion: return "newerVersion"
        }
    }

    private func kind(of message: QrPairingMessage?) -> String {
        switch message {
        case .initiate?: return "init"
        case .response?: return "resp"
        case .macAuth?: return "mac_auth"
        case .phoneAuth?: return "phone_auth"
        case .done?: return "done"
        case .reject?: return "reject"
        case nil: return "refused"
        }
    }

    func testTheCorpusIsNotEmptyAndCoversEveryOutcome() {
        XCTAssertGreaterThanOrEqual(corpus.scan.count, 40)
        XCTAssertGreaterThanOrEqual(corpus.messages.count, 80)
        XCTAssertEqual(Set(corpus.scan.map(\.expect)), ["payload", "notBridgey", "newerVersion"])
        XCTAssertEqual(Set(corpus.messages.map(\.expect)), ["init", "resp", "mac_auth", "phone_auth", "done", "reject", "refused"])
    }

    func testEveryScanCaseIsClassifiedAsTheCorpusSays() {
        for item in corpus.scan {
            XCTAssertEqual(name(of: QrPairingV1.scan(item.input)), item.expect, item.name)
        }
    }

    func testEveryMessageLineIsAcceptedOrRefusedAsTheCorpusSays() {
        for item in corpus.messages {
            XCTAssertEqual(kind(of: QrPairingMessage.decode(item.line)), item.expect, item.name)
        }
    }

    func testAByteOrderMarkBeforeAnOtherwiseValidLineIsRefused() {
        // Not in the shared file: Foundation's JSONSerialization drops U+FEFF when it reads the corpus.
        let good = QrPairingMessage.done(handshakeID: "3f2c9e1a-7b4d-4c8e-9a21-5d6e7f8091a2", mac: Data(count: 32)).encoded
        XCTAssertEqual(kind(of: QrPairingMessage.decode(good)), "done")
        XCTAssertEqual(kind(of: QrPairingMessage.decode("\u{FEFF}" + good)), "refused")
    }

    func testAnAcceptedLineEncodesBackToExactlyItself() {
        // The decoder is strict about the form, so a line it accepts in the canonical key order must be what the
        // encoder produces for the same message.
        for item in corpus.messages where item.expect != "refused" && !item.name.contains("another order") && !item.name.contains("a space after") {
            guard let message = QrPairingMessage.decode(item.line) else { return XCTFail(item.name) }
            XCTAssertEqual(message.encoded, item.line, item.name)
        }
    }
}
