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

    func testWithoutAPairedPhoneTheWalkSkipsPhoneAndMessages() {
        XCTAssertEqual(walk(none), [.welcome, .notifications, .bluetooth, .pair, .notch, .accessibility, .done])
    }

    func testWithAPairedPhoneAskedPhoneAndMessagesFollowsPairing() {
        var s = none; s.paired = true; s.pairedPhoneCount = 1
        XCTAssertEqual(walk(s), [.welcome, .notifications, .bluetooth, .phoneApps, .notch, .accessibility, .done])
    }

    func testTheNotchIsAlwaysAChoiceNeverSkipped() {
        let all = MacSetupStatus(notifications: true, bluetooth: true, paired: true, accessibility: true, phoneApps: true, pairedPhoneCount: 1)
        XCTAssertEqual(walk(all), [.welcome, .notch, .done])
    }

    func testPositionCountsTheMiddleSteps() {
        XCTAssertNil(MacSetupSteps.position(.welcome))
        XCTAssertNil(MacSetupSteps.position(.done))
        XCTAssertEqual(MacSetupSteps.position(.notifications)?.0, 1)
        XCTAssertEqual(MacSetupSteps.position(.accessibility)?.0, MacSetupSteps.position(.accessibility)?.1, "the highest-privilege step comes last")
    }

    func testEveryStepExplainsItselfAndAllButWelcomeAndDoneCanBeSkipped() {
        var s = none; s.paired = true; s.pairedPhoneCount = 1; s.onlyPhoneName = "Pixel"
        for step in MacSetupStep.allCases {
            let c = MacSetupSteps.copy(step, s)
            XCTAssertFalse(c.title.isEmpty || c.body.isEmpty || c.primary.isEmpty, "\(step)")
            if step == .welcome || step == .done { XCTAssertNil(c.secondary) } else { XCTAssertNotNil(c.secondary, "\(step)") }
        }
    }

    func testBluetoothCopyStatesTheRiskAndTheChoice() {
        let body = MacSetupSteps.copy(.bluetooth, none).body
        XCTAssertTrue(body.contains("one more way"))
        XCTAssertTrue(body.contains("your choice"))
        XCTAssertLessThan(body.split(separator: " ").count, 65, "short enough for the narrow panel")
    }

    func testPhoneAndMessagesNamesThePhoneAndSaysThePhoneDecides() {
        var s = none; s.paired = true; s.pairedPhoneCount = 1; s.onlyPhoneName = "Pixel"
        let c = MacSetupSteps.copy(.phoneApps, s)
        XCTAssertTrue(c.title.contains("Pixel"))
        XCTAssertTrue(c.body.contains("Your phone decides"))
        s.waitingOnPhone = "Pixel"
        XCTAssertTrue(MacSetupSteps.copy(.phoneApps, s).title.contains("Waiting for Pixel"))
    }

    func testDoneNamesWhatIsStillOff() {
        var s = none; s.notifications = true
        let body = MacSetupSteps.copy(.done, s).body
        XCTAssertTrue(body.contains("Bluetooth") && body.contains("pairing") && body.contains("remote control"))
        XCTAssertFalse(body.contains("notifications"))
    }

    func testAccessibilityStepSaysHowToComeBackAndDoesNotOverclaim() {
        let body = MacSetupSteps.copy(.accessibility, none).body
        XCTAssertTrue(body.contains("menu bar"))
        XCTAssertFalse(body.contains("only for the features"))
    }

    func testBluetoothIsOffByDefaultOnAFreshInstall() {
        let suite = "telun.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(TelunSettings.bleTransportEnabled(in: defaults))
        defaults.set(true, forKey: TelunSettings.bleTransportKey)
        XCTAssertTrue(TelunSettings.bleTransportEnabled(in: defaults))
    }
}
