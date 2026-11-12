import XCTest
@testable import BridgeyMac

/// QR window copy and buttons per phase (docs/QR_PAIRING_V1.md §10.3, §10.6).
final class QrPairingCopyTests: XCTestCase {
    private func prompt(_ kind: QrPairingResponder.Prompt.Kind) -> QrPairingResponder.Phase {
        .confirm(.init(kind: kind, name: "My Pixel", checkCode: 82_913))
    }

    func testTheCheckCodeIsShownGroupedAndSpokenDigitByDigit() {
        XCTAssertEqual(QrPairingCopy.shownCode(82_913), "082 913")
        XCTAssertEqual(QrPairingCopy.spokenCode(482_913), "Check code 4 8 2, 9 1 3")
    }

    func testEveryPromptShowsTheCodeAndOffersDeclineAndAccept() {
        for kind in [QrPairingResponder.Prompt.Kind.newPairing, .refreshExisting, .refreshRepair, .replace] {
            let copy = QrPairingCopy.make(prompt(kind), target: nil)
            XCTAssertTrue(copy.showsCode)
            XCTAssertEqual(copy.primary, "Accept")
            XCTAssertEqual(copy.secondary, "Decline")
        }
    }

    func testOnlyAReplacementSaysSettingsStartFresh() {
        XCTAssertTrue(QrPairingCopy.make(prompt(.replace), target: nil).detail!.contains("start fresh"))
        XCTAssertTrue(QrPairingCopy.make(prompt(.replace), target: nil).title.hasPrefix("Re-pair"))
        for kind in [QrPairingResponder.Prompt.Kind.newPairing, .refreshExisting, .refreshRepair] {
            XCTAssertFalse(QrPairingCopy.make(prompt(kind), target: nil).detail!.contains("start fresh"), "\(kind)")
        }
        XCTAssertTrue(QrPairingCopy.make(prompt(.refreshRepair), target: nil).detail!.contains("nothing is replaced"))
    }

    func testTheCodeScreenNamesTheRepairTarget() {
        XCTAssertEqual(QrPairingCopy.make(.showing(uri: "x", expiresAt: 0), target: nil).title, "Scan this code with your phone")
        XCTAssertEqual(QrPairingCopy.make(.showing(uri: "x", expiresAt: 0), target: "My Pixel").title, "Scan this code with My Pixel")
    }

    func testAlreadyPairedPointsToReRepairOnlyWhenItExists() {
        let repairable = QrPairingCopy.make(.ended(.alreadyPaired(name: "P", repairable: true)), target: nil)
        XCTAssertTrue(repairable.detail!.contains("Re-pair P…"))
        let legacy = QrPairingCopy.make(.ended(.alreadyPaired(name: "P", repairable: false)), target: nil)
        XCTAssertFalse(legacy.detail!.contains("Re-pair"))
        XCTAssertTrue(legacy.detail!.contains("forget it in Settings"))
        XCTAssertNil(legacy.primary, "no New Code: a new code would fail the same way")
    }

    func testPromptsPointAtThePhoneScreenInsteadOfComparingDigits() {
        for kind in [QrPairingResponder.Prompt.Kind.newPairing, .refreshExisting, .refreshRepair, .replace] {
            let detail = QrPairingCopy.make(prompt(kind), target: nil).detail!
            XCTAssertTrue(detail.contains("asking you to click Accept"), "\(kind)")
            XCTAssertFalse(detail.contains("same code"), "\(kind)")
        }
    }

    func testAfterAStoppedAttemptThePromptAsksToCompareTheCode() {
        // Review 7 R7-1: a phone can still show an old "Click Accept" screen.
        let copy = QrPairingCopy.make(prompt(.newPairing), target: nil, compareCode: true)
        XCTAssertTrue(copy.detail!.contains("check code 082 913"))
        XCTAssertEqual(copy.primary, "Accept")
        XCTAssertFalse(QrPairingCopy.make(prompt(.newPairing), target: nil).detail!.contains("check code"))
    }

    func testBannersNeverCarryTheCode() {
        let banner = QrPairingCopy.notification(prompt(.newPairing), target: nil)
        XCTAssertEqual(banner?.title, "Pair with “My Pixel”?")
        XCTAssertFalse(banner!.title.contains("913") || banner!.body.contains("913"))
        XCTAssertEqual(QrPairingCopy.notification(.paired(name: "P"), target: nil)?.title, "P is paired")
        XCTAssertNil(QrPairingCopy.notification(.showing(uri: "bridgey://pair?v=1", expiresAt: 0), target: nil), "never the URI")
        XCTAssertNil(QrPairingCopy.notification(.ended(.cancelled), target: nil))
    }

    func testTerminalPhasesSayNothingWasSaved() {
        for outcome in [QrPairingResponder.Outcome.declined, .failed, .timedOut, .tooManyAttempts, .otherPhone(targetName: "T")] {
            XCTAssertTrue(QrPairingCopy.make(.ended(outcome), target: nil).detail!.contains("Nothing was saved"), "\(outcome)")
        }
        XCTAssertEqual(QrPairingCopy.make(.paired(name: "P"), target: nil).primary, "Done")
    }
}
