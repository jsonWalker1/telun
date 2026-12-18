import XCTest

/// M2.4-T4, a SOURCE SCAN (static check run as a test, not a behaviour test): no log or diagnostics statement in
/// the QR pairing code names a secret or a message (rule N10, docs/QR_PAIRING_V1.md). It finds the statements by
/// their call names and looks at the identifiers inside them. It cannot see a secret that reaches a log through a
/// helper, a `description` or an error message; it guards the direct mistake of writing one into a statement.
final class QrLogHygieneTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
    private var sources: URL { root.appendingPathComponent("macos/Sources/BridgeyMac") }

    private let logCall = try! NSRegularExpression(pattern: #"(NSLog\(|diagnostics\.record\(|print\(|os_log\(|Logger\()"#)
    private let forbidden = try! NSRegularExpression(
        pattern: #"\b(ps|pid|uri|secret|payload|binder|keys|sessionKey|session_key|checkCode|check_code|identityKey|privateKey|"#
            + #"handOver|nonce|ephemeral|ephemeralKey|macAuth|phoneAuth|m6|raw|write|reply|message|record|"#
            // L-4 (pair-v1 review): the pair-v1 values a log must never name either.
            + #"exporter|exp|leaf|leafS|leafO|offererLeaf|scannerLeaf|doneKey|bindKey|scannerName|offererName|source)\b"#)

    private func matches(_ regex: NSRegularExpression, _ text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// Every log statement of `source`: the call and its continuation lines until the parentheses close.
    private func statements(_ source: String) -> [String] {
        let lines = source.components(separatedBy: "\n")
        var found: [String] = []
        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || trimmed.hasPrefix("/*") { continue }
            guard !matches(logCall, trimmed).isEmpty else { continue }
            var text = trimmed
            var depth = trimmed.filter { $0 == "(" }.count - trimmed.filter { $0 == ")" }.count
            var next = index + 1
            while depth > 0, next < lines.count, next < index + 8 {
                text += "\n" + lines[next].trimmingCharacters(in: .whitespaces)
                depth += lines[next].filter { $0 == "(" }.count - lines[next].filter { $0 == ")" }.count
                next += 1
            }
            found.append(text)
        }
        return found
    }

    /// The statement without the text of its string literals: only identifiers outside literals and the expressions
    /// interpolated into them (`\(...)`) remain, so the word "message" inside a literal is not data.
    private func code(_ text: String) -> String {
        let s = Array(text)
        var out = ""
        var i = 0
        while i < s.count {
            if s[i] != "\"" { out.append(s[i]); i += 1; continue }
            i += 1
            while i < s.count, s[i] != "\"" {
                if s[i] == "\\", i + 1 < s.count, s[i + 1] == "(" {
                    var depth = 1
                    var j = i + 2
                    while j < s.count, depth > 0 { if s[j] == "(" { depth += 1 } else if s[j] == ")" { depth -= 1 }; j += 1 }
                    out += " " + code(String(s[(i + 2)..<(j - 1)])) + " "
                    i = j
                } else if s[i] == "\\" {
                    i += 2
                } else {
                    i += 1
                }
            }
            i += 1
        }
        return out
    }

    /// The forbidden identifiers in a statement; the name of `diagnostics.record` itself is not an identifier of data.
    private func leaks(_ statement: String) -> [String] {
        matches(forbidden, code(statement).replacingOccurrences(of: "diagnostics.record(", with: "diagnostics.event("))
    }

    private func region(of file: String, from start: String, to end: String) throws -> String {
        let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
        let from = try XCTUnwrap(text.range(of: start), "\(start) not found")
        let to = try XCTUnwrap(text.range(of: end, range: from.upperBound..<text.endIndex), "\(end) not found")
        return String(text[from.lowerBound..<to.lowerBound])
    }

    private func qrFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("QrPairing") && $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func testTheDetectorFindsASecretWrittenIntoALogStatement() {
        XCTAssertEqual(leaks("NSLog(\"offer ps=%@\", ps)").first, "ps")
        XCTAssertTrue(Set(leaks("NSLog(\"uri %@\", payload.uri)")).isSuperset(of: ["payload", "uri"]))
        XCTAssertTrue(leaks("diagnostics.record(category: \"qr\", event: \"x\", outcome: String(describing: write))").contains("write"))
        XCTAssertEqual(statements("let a = 1\nNSLog(\"t\",\n  ps)\nlet b = 2").count, 1)
        XCTAssertTrue(leaks("NSLog(\"t\",\n  ps)").contains("ps"))
        XCTAssertTrue(statements("// NSLog(\"t\", ps)").isEmpty, "a comment is not a statement")
        XCTAssertTrue(leaks("NSLog(\"the ps and the message\")").isEmpty, "words inside a literal are not data")
        XCTAssertTrue(leaks("NSLog(\"x \\(a ? \"closed\" : \"message\")\")").isEmpty, "a nested literal inside an interpolation is not data")
        XCTAssertTrue(leaks("NSLog(\"x \\(a ? ps : 1)\")").contains("ps"), "an interpolated expression is")
        for name in ["exporter", "exp", "leafS", "offererLeaf", "doneKey", "scannerName", "source"] {
            XCTAssertTrue(leaks("NSLog(\"t\", \(name))").contains(name), "pair-v1 value \(name) written into a log statement")
        }
        XCTAssertTrue(leaks("diagnostics.record(category: \"qr\", event: \"offer_created\", outcome: deviceID == nil ? \"new\" : \"repair\")").isEmpty,
                      "an ordinary diagnostics event is clean")
    }

    func testNoLogStatementOfTheQrCodeNamesASecret() throws {
        var all: [(String, String)] = []
        let coordinator = try region(of: "Pairing.swift", from: "func showQrPairingWindow", to: "// MARK: - BLE TRANSPORT")
        all += statements(coordinator).map { ("the coordinator's QR region", $0) }
        // Since TLS step 5 the pairing itself runs in the pair-v1 region.
        let pairV1 = try region(of: "Pairing.swift", from: "// MARK: TLS STEP 4", to: "private static func remoteHostString")
        all += statements(pairV1).map { ("the coordinator's QR region", $0) }
        for url in try qrFiles() {
            let text = try String(contentsOf: url, encoding: .utf8)
            all += statements(text).map { (url.lastPathComponent, $0) }
        }
        let bad = all.filter { !leaks($0.1).isEmpty }
        XCTAssertTrue(bad.isEmpty, "log statements that name a secret or a message:\n"
            + bad.map { "\($0.0): \(leaks($0.1)) in \($0.1.components(separatedBy: "\n")[0])" }.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(all.filter { $0.0 == "the coordinator's QR region" }.count, 4, "the scan must find the coordinator's QR statements")
    }

    /// L-4: the pair-v1 core and the TLS transport are scanned too (they were outside the scan before); today they hold no secret in a log.
    func testThePairV1CoreAndTheTransportLogNothingSecret() throws {
        var all: [(String, String)] = []
        for file in ["PairTls.swift", "TlsControlTransport.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            all += statements(text).map { (file, $0) }
        }
        let bad = all.filter { !leaks($0.1).isEmpty }
        XCTAssertTrue(bad.isEmpty, "log statements that name a pair-v1 value:\n"
            + bad.map { "\($0.0): \(leaks($0.1)) in \($0.1.components(separatedBy: "\n")[0])" }.joined(separator: "\n"))
    }

    func testThePureQrFilesDoNotLogAtAll() throws {
        // The responder, the codec and the completion helpers have no logging today; adding one needs a review.
        let files = try qrFiles()
        XCTAssertFalse(files.isEmpty)
        var withLogs: [String] = []
        for url in files where !statements(try String(contentsOf: url, encoding: .utf8)).isEmpty { withLogs.append(url.lastPathComponent) }
        XCTAssertEqual(withLogs, [], "pure QR files with a log statement")
    }
}
