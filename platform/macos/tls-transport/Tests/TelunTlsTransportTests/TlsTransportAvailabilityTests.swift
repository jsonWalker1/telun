import Foundation
import XCTest
@testable import TelunTlsTransport

/// C1: the availability gate. The pure decision is tested for every relevant major version; the machine that runs these tests supplies exactly one real data point
/// (its own version). **No Mac with macOS 13 or 14 was available**: the refusal on those systems is tested through the version argument of the pure functions, which is
/// NOT the same as running on such a system.
final class TlsTransportAvailabilityTests: XCTestCase {
    func testMacOS14AndOlderAreRefusedAndMacOS15AndNewerAreAvailable() {
        for major in [10, 11, 12, 13, 14] {
            XCTAssertEqual(TlsTransportAvailability.evaluate(majorVersion: major), .unavailable(minimumMajorVersion: 15, actualMajorVersion: major), "macOS \(major)")
        }
        for major in [15, 16, 26, 27, 40] {
            XCTAssertEqual(TlsTransportAvailability.evaluate(majorVersion: major), .available, "macOS \(major)")
        }
    }

    func testTheCurrentDecisionIsTheDecisionForThisMachinesVersion() {
        XCTAssertEqual(TlsTransportAvailability.current(), TlsTransportAvailability.evaluate(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion))
    }

    func testAMacOS15OrNewerMachinePassesTheGateAndGetsTheEntry() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)), "this Mac is older than macOS 15")
        if case .failure(let error) = TlsTransportGate.enter() { XCTFail("the gate refused a macOS 15+ machine: \(error)") }
    }

    func testTheGateRefusesBeforeProducingAnEntryOnMacOS14AndOlder() {
        for major in [12, 13, 14] {
            switch TlsTransportGate.enter(majorVersion: major) {
            case .success: XCTFail("macOS \(major) must not receive an entry")
            case .failure(let error): XCTAssertEqual(error, TlsTransportUnavailable(minimumMajorVersion: 15, actualMajorVersion: major))
            }
        }
        if case .failure = TlsTransportGate.enter(majorVersion: 15) { XCTFail("macOS 15 must pass") }
    }

    // MARK: structure (static evidence from the sources, not runtime behaviour)

    private func swiftSources() throws -> [(name: String, lines: [String])] {
        let directory = repositoryFile("platform/macos/tls-transport/Sources/TelunTlsTransport")
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".swift") }.sorted().map {
            ($0, try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8).components(separatedBy: "\n"))
        }
    }

    func testEveryPublicDeclarationOutsideTheGateIsMarkedMacOS15() throws {
        let declaration = try NSRegularExpression(pattern: #"^public (final )?(class|struct|enum|protocol|actor)\b|^public (extension)\b|^public (func|var|let)\b"#)
        for (name, lines) in try swiftSources() where name != "TlsTransportAvailability.swift" {
            for (index, line) in lines.enumerated() where declaration.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                let previous = lines[..<index].last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
                XCTAssertTrue(previous.contains("@available(macOS 15.0, *)"), "\(name):\(index + 1) is public without @available(macOS 15.0, *): \(line)")
            }
        }
    }

    func testTheGateFileTouchesNoTlsApiAndNothingElseImportsItsDecision() throws {
        let gate = try XCTUnwrap(try swiftSources().first { $0.name == "TlsTransportAvailability.swift" })
        let imports = gate.lines.filter { $0.hasPrefix("import ") }
        XCTAssertEqual(imports, ["import Foundation"], "the gate must not import Network, Security or CryptoKit: it decides before any TLS API is entered")
        XCTAssertFalse(gate.lines.contains { $0.contains("@available") && $0.contains("public") && !$0.contains("@available(macOS 15.0, *)") })
        XCTAssertEqual(gate.lines.filter { $0.contains("if #available") }.count, 1, "one runtime availability check")
    }

    func testThePackageTargetsMacOS15() throws {
        // D-M1 (2026-12-13): with V1 removed the app has no transport below the TLS minimum, so the whole app requires macOS 15.
        let manifest = try String(contentsOf: repositoryFile("Package.swift"), encoding: .utf8)
        XCTAssertTrue(manifest.contains("platforms: [.macOS(\"15.0\")]"), "the application targets macOS 15")
        for plist in ["macos/Resources/Info.plist", "macos/ShareExtension/Info.plist"] {
            let text = try String(contentsOf: repositoryFile(plist), encoding: .utf8)
            XCTAssertTrue(text.contains("<string>15.0</string>"), "\(plist): LSMinimumSystemVersion 15.0")
        }
    }
}
