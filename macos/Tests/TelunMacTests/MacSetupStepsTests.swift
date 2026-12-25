import XCTest
@testable import TelunMac

final class MacSetupStepsTests: XCTestCase {
    private let none = MacSetupStatus(notifications: false, bluetooth: false, paired: false, accessibility: false, phoneApps: false)

    private func walk(_ s: MacSetupStatus) -> [MacSetupStep] {
        var step = MacSetupStep.welcome
        var seen = [step]
        while step != .done { step = MacSetupSteps.next(after: step, s); seen.append(step) }
        return seen
    }

    func testWithoutAPairedPhoneTheWalkHasNoHandOff() {
        XCTAssertEqual(walk(none), [.welcome, .notifications, .bluetooth, .pair, .accessibility, .notch, .done])
    }

    func testWithAPairedPhoneTheMacHandsOverToItRightAfterPairing() {
        var s = none; s.paired = true; s.pairedPhoneCount = 1
        XCTAssertEqual(walk(s), [.welcome, .notifications, .bluetooth, .phone, .accessibility, .notch, .done])
    }

    func testTheNotchAndTheHandOffAreNeverSkipped() {
        let all = MacSetupStatus(notifications: true, bluetooth: true, paired: true, accessibility: true, phoneApps: true, pairedPhoneCount: 1)
        XCTAssertEqual(walk(all), [.welcome, .phone, .notch, .done])
    }

    func testPositionCountsTheMiddleSteps() {
        XCTAssertNil(MacSetupSteps.position(.welcome))
        XCTAssertNil(MacSetupSteps.position(.done))
        XCTAssertEqual(MacSetupSteps.position(.notifications)?.0, 1)
        XCTAssertEqual(MacSetupSteps.position(.notch)?.0, MacSetupSteps.position(.notch)?.1)
    }

    func testEveryStepExplainsItselfAndAllButDoneHasASecondChoice() {
        var s = none; s.paired = true; s.pairedPhoneCount = 1; s.onlyPhoneName = "Pixel"
        for step in MacSetupStep.allCases {
            let c = MacSetupSteps.copy(step, s)
            XCTAssertFalse(c.title.isEmpty || c.body.isEmpty || c.primary.isEmpty, "\(step)")
            if step == .done { XCTAssertNil(c.secondary) } else { XCTAssertNotNil(c.secondary, "\(step)") }
        }
    }

    func testBluetoothCopyStatesTheRiskAndTheChoice() {
        let body = MacSetupSteps.copy(.bluetooth, none).body
        XCTAssertTrue(body.contains("one more way"))
        XCTAssertTrue(body.contains("your choice"))
        XCTAssertLessThan(body.split(separator: " ").count, 65, "short enough for the narrow panel")
    }

    func testThePairStepBecomesAHandOffToThePhoneOnceTheCodeIsShown() {
        var s = none
        XCTAssertEqual(MacSetupSteps.copy(.pair, s).title, "Pair with your phone")
        s.qrShown = true
        let c = MacSetupSteps.copy(.pair, s)
        XCTAssertEqual(c.title, "Pick up your phone")
        XCTAssertEqual(c.status, "Waiting for your phone to connect\u{2026}")
        s.paired = true
        XCTAssertEqual(MacSetupSteps.copy(.pair, s).status, "Phone paired")
    }

    func testTheHandOffNamesThePhoneAndShowsWhatTheYesFromThePhoneIs() {
        var s = none; s.paired = true; s.pairedPhoneCount = 1; s.onlyPhoneName = "Pixel"
        let c = MacSetupSteps.copy(.phone, s)
        XCTAssertEqual(c.title, "Finish on Pixel")
        XCTAssertEqual(c.status, "Phone & Messages: not allowed yet")
        s.phoneApps = true
        XCTAssertEqual(MacSetupSteps.copy(.phone, s).status, "Phone & Messages: allowed on your phone")
    }

    func testDoneNamesWhatIsStillOff() {
        var s = none; s.notifications = true
        let body = MacSetupSteps.copy(.done, s).body
        XCTAssertTrue(body.contains("Bluetooth") && body.contains("pairing") && body.contains("remote control"))
        XCTAssertFalse(body.contains("notifications"))
    }

    func testAccessibilityStepIsANumberedHowToAndDoesNotOverclaim() {
        let c = MacSetupSteps.copy(.accessibility, none)
        XCTAssertEqual(c.instructions.count, 4)
        XCTAssertTrue(c.instructions[1].contains("already"), "says it is usually listed already")
        XCTAssertTrue(c.note?.contains("Music or Spotify") == true, "names the per-app question that follows")
        XCTAssertTrue(c.instructions[1].contains("Click + at the bottom"), "says what to do when the app is not listed")
        XCTAssertTrue(c.instructions[3].contains("Quit & Reopen"), "says what to do when macOS offers a restart")
        XCTAssertFalse(c.body.contains("only for the features"))
        XCTAssertEqual(c.status, "Waiting for you to switch Telun on\u{2026}")
        var granted = none; granted.accessibility = true
        XCTAssertEqual(MacSetupSteps.copy(.accessibility, granted).status, "Accessibility is on")
    }

    func testBluetoothIsOffByDefaultOnAFreshInstall() {
        let suite = "telun.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(TelunSettings.bleTransportEnabled(in: defaults))
        defaults.set(true, forKey: TelunSettings.bleTransportKey)
        XCTAssertTrue(TelunSettings.bleTransportEnabled(in: defaults))
    }

    // MARK: - A second Mac (the phone is already set up)

    func testTheWelcomeScreenAsksWhetherThisIsTheFirstMac() {
        let c = MacSetupSteps.copy(.welcome, none)
        XCTAssertTrue(c.body.contains("Is this your first Mac with Telun?"))
        XCTAssertEqual(c.primary, "Yes, set up Telun")
        XCTAssertEqual(c.secondary, "No, I already use Telun on my phone")
    }

    func testASecondMacTakesTheShortPathWithoutBluetoothAndTheFirstHandOff() {
        var s = none; s.secondMac = true; s.paired = true; s.pairedPhoneCount = 1; s.onlyPhoneName = "Pixel"
        XCTAssertEqual(walk(s), [.welcome, .notifications, .phone, .accessibility, .notch, .done])
        var unpaired = none; unpaired.secondMac = true
        XCTAssertEqual(walk(unpaired), [.welcome, .notifications, .pair, .accessibility, .notch, .done])
    }

    func testTheSecondMacHandOffAsksThePhoneOnceAndMovesOnWhenItSaysYes() {
        var s = none; s.secondMac = true; s.paired = true; s.pairedPhoneCount = 1; s.onlyPhoneName = "Pixel"
        var c = MacSetupSteps.copy(.phone, s)
        XCTAssertEqual(c.title, "Your phone is ready")
        XCTAssertEqual(c.primary, "Ask Pixel")
        XCTAssertEqual(c.status, "Not asked yet")
        XCTAssertFalse(MacSetupSteps.isSatisfied(.phone, s))
        s.waitingOnPhone = "Pixel"
        c = MacSetupSteps.copy(.phone, s)
        XCTAssertEqual(c.primary, "Ask again")
        XCTAssertTrue(c.status?.contains("Waiting for Pixel") == true)
        s.phoneApps = true
        XCTAssertTrue(MacSetupSteps.isSatisfied(.phone, s), "a second Mac moves on by itself when the phone says yes")
        XCTAssertEqual(MacSetupSteps.copy(.phone, s).status, "Connected")
    }

    func testAFirstMacStillWaitsForItsOwnTapAtTheHandOff() {
        var s = none; s.paired = true; s.pairedPhoneCount = 1; s.phoneApps = true
        XCTAssertFalse(MacSetupSteps.isSatisfied(.phone, s))
    }

    func testTheDoneScreenOfASecondMacMentionsBothMacs() {
        var s = none; s.secondMac = true
        XCTAssertTrue(MacSetupSteps.copy(.done, s).body.contains("may appear on both of your Macs"))
        XCTAssertFalse(MacSetupSteps.copy(.done, none).body.contains("both of your Macs"))
    }
}
