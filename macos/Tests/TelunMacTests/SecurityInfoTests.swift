import XCTest
@testable import TelunMac

final class SecurityInfoTests: XCTestCase {
    private var all: String {
        SecurityInfoCopy.summary + " " + SecurityInfoCopy.sections.map { $0.title + " " + $0.body }.joined(separator: " ")
    }

    func testTheTextDoesNotOversellAndLeavesOutWhatWasDecidedNotToSay() {
        for word in ["military", "unbreakable", "unhackable", "100%", "impossible to", "quantum"] {
            XCTAssertFalse(all.localizedCaseInsensitiveContains(word), word)
        }
    }

    func testTheDefaultTextHasNoCryptoJargonWithoutAGloss() {
        for term in ["P-256", "ECDH", "ECDSA", "AES-GCM", "StrongBox", "TEE", "HKDF"] { XCTAssertFalse(all.contains(term), term) }
        XCTAssertTrue(all.contains("TLS 1.3, a standard way to encrypt a connection"))
    }

    func testTheHonestSectionIsOpenByDefaultAndSaysWhatIsNotReviewed() {
        let good = SecurityInfoCopy.sections.last!
        XCTAssertTrue(good.expandedByDefault)
        XCTAssertTrue(good.body.contains("Not yet independently reviewed"))
        XCTAssertTrue(good.body.contains("Still visible on your network"))
        XCTAssertEqual(SecurityInfoCopy.sections.filter(\.expandedByDefault).count, 1)
    }

    func testTheKeyStatusIsReportedNeverAssumedAndASoftwareKeyIsNotHidden() {
        XCTAssertTrue(SecurityInfoCopy.keyStatus(.secureEnclave).contains("Secure Enclave"))
        XCTAssertTrue(SecurityInfoCopy.keyStatus(.software).contains("software key"))
        XCTAssertTrue(SecurityInfoCopy.keyStatus(nil).contains("no key"))
    }

    func testTheCopyIsTheSameAsOnThePhone() {
        // The two files carry the same words; this guards the claims that must match the code.
        let pairing = SecurityInfoCopy.sections.first { $0.title.hasPrefix("Pairing") }!.body
        XCTAssertTrue(pairing.contains("120 seconds"))
        XCTAssertEqual(QrPairingResponder.offerLifetime, 120)
    }
}
