import XCTest
@testable import BridgeyMac

/// M2.4-T3: the shared, hand-authored corpus protocol/test-vectors/qr-pairing-v1-corpus.json. The expectations
/// come from docs/QR_PAIRING_V1.md, not from this implementation; the Android test reads the same file. A case
/// the two platforms disagree on is a finding to report, not an expectation to edit. Only the `scan` part is
/// still used: the qrpair.* messages went with the QR v1 handshake (TLS step 5).
final class QrPairingCorpusTests: XCTestCase {
    private struct Corpus {
        let scan: [(name: String, input: String, expect: String)]
    }

    private lazy var corpus: Corpus = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/qr-pairing-v1-corpus.json")
        let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let scan = (json["scan"] as! [[String: String]]).map { ($0["name"]!, $0["input"]!, $0["expect"]!) }
        return Corpus(scan: scan)
    }()

    private func name(of result: QrPairingV1.ScanResult) -> String {
        switch result {
        case .payload: return "payload"
        case .notBridgey: return "notBridgey"
        case .newerVersion: return "newerVersion"
        }
    }

    func testTheScanCorpusIsNotEmptyAndCoversEveryOutcome() {
        XCTAssertGreaterThanOrEqual(corpus.scan.count, 40)
        XCTAssertEqual(Set(corpus.scan.map(\.expect)), ["payload", "notBridgey", "newerVersion"])
    }

    func testEveryScanCaseIsClassifiedAsTheCorpusSays() {
        for item in corpus.scan {
            XCTAssertEqual(name(of: QrPairingV1.scan(item.input)), item.expect, item.name)
        }
    }
}
