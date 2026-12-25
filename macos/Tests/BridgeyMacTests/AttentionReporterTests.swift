import XCTest
@testable import BridgeyMac

/// Phase 2 attention, the Mac as a sensor (AttentionReporter.swift; spec 6.1, 4.2, OD-1, OD-28).
@MainActor
final class AttentionReporterTests: XCTestCase {
    private struct Sent { let device: String; let json: [String: Any] }

    private var clock = 1_000.0
    private var idle = 1_000_000.0
    private var phones = ["phone-a"]
    private var sent: [Sent] = []
    private var diagnostics: [String] = []

    private func makeReporter(flags: AttentionSystemFlags = AttentionSystemFlags()) -> AttentionReporter {
        let reporter = AttentionReporter(flags: flags, epoch: "00000000000000a1")
        reporter.now = { [unowned self] in clock }
        reporter.idleSeconds = { [unowned self] in idle }
        reporter.connectedPhones = { [unowned self] in phones }
        reporter.send = { [unowned self] device, data in
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            sent.append(Sent(device: device, json: json))
            return true
        }
        reporter.diagnostics = { [unowned self] event, outcome in diagnostics.append("\(event):\(outcome)") }
        return reporter
    }

    private func state(here: Bool = false, ch: String? = nil) -> AttentionStatePayload {
        AttentionStatePayload(v: 1, k: "attention.state", here: here, r: nil, auto: true, ch: ch)
    }

    private func advance(_ seconds: Double) { clock += seconds }

    // State from the system signals (OD-3, OD-17)

    func testALockIsLockedAndNeverAway() {
        var flags = AttentionSystemFlags()
        XCTAssertEqual(flags.state, .unlocked)
        flags.screenLocked = true
        XCTAssertEqual(flags.state, .locked)
    }

    func testSleepAllScreensAsleepAndAnotherUsersSessionAreAway() {
        for change: (inout AttentionSystemFlags) -> Void in [{ $0.systemAsleep = true }, { $0.screensAsleep = true }, { $0.sessionInactive = true }] {
            var flags = AttentionSystemFlags()
            change(&flags)
            XCTAssertEqual(flags.state, .away)
            flags.screenLocked = true
            XCTAssertEqual(flags.state, .away, "away wins over a lock")
        }
    }

    // Reports (R-E1, R-E2)

    func testASnapshotCarriesTheEpochAFreshSequenceAndNoClaim() throws {
        let reporter = makeReporter()
        reporter.peerReachable("phone-a")
        let report = try XCTUnwrap(sent.last?.json)
        XCTAssertEqual(report["v"] as? Int, 1)
        XCTAssertEqual(report["k"] as? String, "attention.report")
        XCTAssertEqual(report["e"] as? String, "00000000000000a1")
        XCTAssertEqual(report["n"] as? Int, 1)
        XCTAssertEqual(report["st"] as? String, "unlocked")
        XCTAssertNil(report["c"])
        XCTAssertNil(report["t"], "no time field since OD-1")
    }

    func testTheSequenceOnlyGrowsAcrossEveryReport() {
        let reporter = makeReporter()
        reporter.peerReachable("phone-a")
        reporter.update { $0.screenLocked = true }
        reporter.peerReachable("phone-a")
        XCTAssertEqual(sent.compactMap { $0.json["n"] as? Int }, [1, 2, 3])
    }

    func testTheEpochIsSixteenLowerCaseHexAndDiffersPerInstance() {
        let a = AttentionReporter.newEpoch(), b = AttentionReporter.newEpoch()
        XCTAssertEqual(a.count, 16)
        XCTAssertTrue(a.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertNotEqual(a, b)
    }

    func testAChangeOfStateGoesToEveryReachablePhoneButANoChangeSendsNothing() {
        phones = ["phone-a", "phone-b"]
        let reporter = makeReporter()
        reporter.update { $0.screenLocked = true }
        XCTAssertEqual(sent.map(\.device), ["phone-a", "phone-b"])
        XCTAssertEqual(sent.first?.json["st"] as? String, "locked")
        sent.removeAll()
        reporter.update { $0.screenLocked = true }
        XCTAssertTrue(sent.isEmpty)
    }

    func testAChangeThatDoesNotChangeTheStateIsNotReported() {
        let reporter = makeReporter()
        reporter.update { $0.screenLocked = true }
        sent.removeAll()
        reporter.update { $0.screensAsleep = false } // already false: nothing
        reporter.update { $0.sessionInactive = false }
        XCTAssertTrue(sent.isEmpty)
    }

    // Claims through a challenge (OD-1, OD-28)

    func testAUserActionSendsAnIntentWithoutAChallenge() throws {
        let reporter = makeReporter()
        reporter.userActed()
        let intent = try XCTUnwrap(sent.last?.json)
        XCTAssertEqual(intent["c"] as? String, "strong")
        XCTAssertNil(intent["ch"])
    }

    func testTheChallengeIsAnsweredWithTheClaimWhileTheActionIsFresh() throws {
        let reporter = makeReporter()
        reporter.userActed()
        advance(0.2)
        reporter.receive(state(ch: "00000000000000ff"), from: "phone-a")
        let claim = try XCTUnwrap(sent.last?.json)
        XCTAssertEqual(claim["c"] as? String, "strong")
        XCTAssertEqual(claim["ch"] as? String, "00000000000000ff")
        XCTAssertEqual(claim["n"] as? Int, 2)
    }

    func testAChallengeWithoutAClaimIsIgnoredAndOnlyAnswersOnce() {
        let reporter = makeReporter()
        reporter.receive(state(ch: "00000000000000ff"), from: "phone-a")
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(diagnostics.contains("challenge_ignored:no_claim"))
        reporter.userActed()
        reporter.receive(state(ch: "00000000000000aa"), from: "phone-a")
        let answered = sent.count
        reporter.receive(state(ch: "00000000000000bb"), from: "phone-a")
        XCTAssertEqual(sent.count, answered, "one intent, one answer")
    }

    func testAChallengeIsNotAnsweredWhenTheConditionIsGone() { // F3
        let reporter = makeReporter()
        reporter.userActed()
        advance(AttentionReporter.actionFreshness + 1)
        reporter.receive(state(ch: "00000000000000ff"), from: "phone-a")
        XCTAssertEqual(sent.count, 1, "only the intent")
        XCTAssertTrue(diagnostics.contains("challenge_ignored:condition_gone"))
    }

    func testALockedMacNeverMakesAClaim() {
        let reporter = makeReporter(flags: AttentionSystemFlags(screenLocked: true))
        reporter.userActed()
        XCTAssertTrue(sent.isEmpty)
    }

    func testLockingWhileAClaimWaitsCancelsIt() {
        let reporter = makeReporter()
        reporter.userActed()
        reporter.update { $0.screenLocked = true }
        sent.removeAll()
        reporter.update { $0.screenLocked = false }
        sent.removeAll()
        reporter.receive(state(ch: "00000000000000ff"), from: "phone-a")
        XCTAssertTrue(sent.isEmpty, "the old intent died with the lock")
    }

    func testAStrongIntentIsRepeatedEverySecondAtMostThreeTimes() {
        let reporter = makeReporter()
        reporter.userActed()
        for _ in 0..<5 { advance(1.05); reporter.tick() }
        let intents = sent.filter { $0.json["c"] as? String == "strong" }
        XCTAssertEqual(intents.count, AttentionReporter.strongTries)
    }

    func testAnIntentThatGetsNoChallengeExpires() {
        let reporter = makeReporter()
        reporter.userActed()
        advance(AttentionReporter.challengeWait + 0.5)
        reporter.tick()
        sent.removeAll()
        reporter.receive(state(ch: "00000000000000ff"), from: "phone-a")
        XCTAssertTrue(sent.isEmpty)
    }

    // Input detection (R-4, T7, T8)

    func testSustainedInputAfterQuietIsAnInputClaim() {
        var detector = AttentionInputDetector()
        var fired = false
        for _ in 0..<3 { fired = fired || detector.tick(idleSeconds: 20) }
        XCTAssertFalse(fired)
        var count = 0
        for _ in 0..<6 { if detector.tick(idleSeconds: 0.3) { count += 1 } }
        XCTAssertEqual(count, 1, "once, on the edge")
        XCTAssertTrue(detector.held)
    }

    func testAFewKeystrokesAreNotAnInputClaim() {
        var detector = AttentionInputDetector()
        for _ in 0..<3 { _ = detector.tick(idleSeconds: 20) }
        var fired = false
        for second in 0..<6 { fired = fired || detector.tick(idleSeconds: second % 3 == 0 ? 0.2 : 4) }
        XCTAssertFalse(fired)
    }

    func testInputWithoutPriorQuietIsNoClaim() {
        var detector = AttentionInputDetector()
        _ = detector.tick(idleSeconds: 20)
        for _ in 0..<6 { _ = detector.tick(idleSeconds: 0.2) } // the first claim fires
        var again = false
        for _ in 0..<12 { again = again || detector.tick(idleSeconds: 0.2) } // no quiet in between
        XCTAssertFalse(again)
    }

    func testTheFirstInputSoonAfterUnlockIsAStrongClaimOnce() throws {
        let reporter = makeReporter(flags: AttentionSystemFlags(screenLocked: true))
        reporter.update { $0.screenLocked = false } // unlocked
        sent.removeAll()
        advance(5); idle = 0.4; reporter.tick()
        let intent = try XCTUnwrap(sent.last?.json)
        XCTAssertEqual(intent["c"] as? String, "strong")
        reporter.receive(state(ch: "00000000000000ff"), from: "phone-a") // answered: the claim is made
        sent.removeAll()
        advance(1); reporter.tick()
        XCTAssertTrue(sent.filter { $0.json["c"] as? String == "strong" }.isEmpty, "no second strong claim for the same unlock")
    }

    func testInputAfterTheUnlockWindowIsNotStrong() {
        let reporter = makeReporter(flags: AttentionSystemFlags(screenLocked: true))
        reporter.update { $0.screenLocked = false }
        sent.removeAll()
        advance(AttentionReporter.strongWindow + 1)
        idle = 0.4
        reporter.tick()
        XCTAssertTrue(sent.filter { $0.json["c"] as? String == "strong" }.isEmpty)
    }

    func testAnInputClaimIsRepeatedEveryFifteenSecondsWhileAlertsAreNotHere() {
        let reporter = makeReporter()
        reporter.update { _ in } // nothing
        idle = 30; for _ in 0..<3 { advance(1); reporter.tick() }
        idle = 0.3
        for _ in 0..<6 { advance(1); reporter.tick() }
        let first = sent.filter { $0.json["c"] as? String == "input" }.count
        XCTAssertGreaterThanOrEqual(first, 1)
        reporter.receive(state(here: false), from: "phone-a")
        for _ in 0..<16 { advance(1); reporter.tick() }
        XCTAssertGreaterThan(sent.filter { $0.json["c"] as? String == "input" }.count, first, "repeated while input goes on")
    }

    func testNoInputClaimIsRepeatedOnceAlertsAreHere() {
        let reporter = makeReporter()
        idle = 30; for _ in 0..<3 { advance(1); reporter.tick() }
        idle = 0.3
        for _ in 0..<6 { advance(1); reporter.tick() }
        reporter.receive(state(here: true), from: "phone-a")
        sent.removeAll()
        for _ in 0..<20 { advance(1); reporter.tick() }
        XCTAssertTrue(sent.filter { $0.json["c"] as? String == "input" }.isEmpty)
    }

    // Forget

    func testForgetDropsThePendingClaimAndWhatThePhoneSaid() {
        let reporter = makeReporter()
        reporter.userActed()
        reporter.receive(state(here: true), from: "phone-a")
        XCTAssertNotNil(reporter.phoneState["phone-a"])
        reporter.forget("phone-a")
        XCTAssertNil(reporter.phoneState["phone-a"], "what the phone said is gone")
        sent.removeAll()
        reporter.receive(state(ch: "00000000000000ff"), from: "phone-a")
        XCTAssertTrue(sent.isEmpty, "the pending claim died with the Forget")
    }

    // The phone's message (A4)

    func testTheStateMessageIsParsedStrictly() {
        func parse(_ json: String) -> AttentionStatePayload? { AttentionStatePayload.parse(Data(json.utf8)) }
        XCTAssertNotNil(parse(#"{"v":1,"k":"attention.state","here":true,"r":"using","auto":true}"#))
        XCTAssertNotNil(parse(#"{"v":1,"k":"attention.state","here":false,"ch":"00000000000000ff"}"#))
        XCTAssertNil(parse(#"{"v":2,"k":"attention.state","here":true}"#))
        XCTAssertNil(parse(#"{"v":1,"k":"attention.report","here":true}"#))
        XCTAssertNil(parse(#"{"v":1,"k":"attention.state","here":true,"r":"boss"}"#))
        XCTAssertNil(parse(#"{"v":1,"k":"attention.state","here":true,"ch":"XYZ"}"#))
        XCTAssertNil(parse(#"{"v":1,"k":"attention.state"}"#))
    }

    func testTheTableCarriesTheKindsInTheirOwnDirectionOnly() {
        XCTAssertTrue(PeerDelivery.bleKindsMacToPhone.contains("attention.report"))
        XCTAssertFalse(PeerDelivery.bleKindsPhoneToMac.contains("attention.report"))
        XCTAssertTrue(PeerDelivery.bleKindsPhoneToMac.contains("attention.state"))
        XCTAssertFalse(PeerDelivery.bleKindsMacToPhone.contains("attention.state"))
    }

    // Requests to the phone (OD-29, R-SET1)

    private func settingReporter() -> (AttentionReporter, () -> [[String: Any]]) {
        let reporter = makeReporter()
        var requests: [[String: Any]] = []
        reporter.sendSetting = { _, data in
            requests.append((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
            return true
        }
        return (reporter, { requests })
    }

    private func state(auto: Bool, here: Bool = false) -> AttentionStatePayload {
        AttentionStatePayload(v: 1, k: "attention.state", here: here, r: nil, auto: auto, ch: nil)
    }

    func testARequestCarriesTheEpochAndAFreshSequenceAndExactlyOneSetting() throws {
        let (reporter, requests) = settingReporter()
        reporter.peerReachable("phone-a")
        let reportN = try XCTUnwrap(sent.last?.json["n"] as? Int)
        XCTAssertTrue(reporter.requestAutoSwitching(false, of: "phone-a"))
        XCTAssertTrue(reporter.requestAlertsHere(of: "phone-a"))
        let first = try XCTUnwrap(requests().first)
        XCTAssertEqual(first["k"] as? String, "attention.setting")
        XCTAssertEqual(first["e"] as? String, "00000000000000a1")
        XCTAssertEqual(first["n"] as? Int, reportN + 1, "the sequence is shared with the reports")
        XCTAssertEqual(first["auto"] as? Bool, false)
        XCTAssertNil(first["use"])
        let second = try XCTUnwrap(requests().last)
        XCTAssertEqual(second["n"] as? Int, reportN + 2)
        XCTAssertEqual(second["use"] as? Bool, true)
        XCTAssertNil(second["auto"])
        XCTAssertEqual(Set(first.keys), ["v", "k", "e", "n", "auto"])
    }

    func testTheMacChangesNothingItselfAndWaitsForThePhonesAnswer() {
        let (reporter, _) = settingReporter()
        reporter.requestAutoSwitching(false, of: "phone-a")
        XCTAssertEqual(reporter.requestStatus(for: "phone-a"), .waiting)
        reporter.receive(state(auto: true), from: "phone-a")
        XCTAssertEqual(reporter.requestStatus(for: "phone-a"), .waiting, "the phone still has it on")
        reporter.receive(state(auto: false), from: "phone-a")
        XCTAssertNil(reporter.requestStatus(for: "phone-a"), "taken")
    }

    func testARequestThatIsNotTakenEndsAsKeptWithoutSayingWhy() {
        let (reporter, _) = settingReporter()
        reporter.requestAutoSwitching(false, of: "phone-a")
        advance(AttentionReporter.settingWait - 1)
        reporter.tick()
        XCTAssertEqual(reporter.requestStatus(for: "phone-a"), .waiting)
        advance(1)
        reporter.tick()
        XCTAssertEqual(reporter.requestStatus(for: "phone-a"), .kept)
        reporter.requestAutoSwitching(false, of: "phone-a")
        XCTAssertEqual(reporter.requestStatus(for: "phone-a"), .waiting, "a new request starts over")
    }

    func testSendAlertsHereIsDoneWhenTheAlertsAreHereOrKeptAfterAShortWait() {
        let (reporter, _) = settingReporter()
        reporter.requestAlertsHere(of: "phone-a")
        reporter.receive(state(auto: true, here: true), from: "phone-a")
        XCTAssertNil(reporter.requestStatus(for: "phone-a"))
        reporter.requestAlertsHere(of: "phone-a")
        advance(AttentionReporter.useWait)
        reporter.tick()
        XCTAssertEqual(reporter.requestStatus(for: "phone-a"), .kept)
    }

    func testAForgottenPhoneKeepsNoRequest() {
        let (reporter, _) = settingReporter()
        reporter.requestAutoSwitching(false, of: "phone-a")
        reporter.forget("phone-a")
        XCTAssertNil(reporter.requestStatus(for: "phone-a"))
    }

    func testAnUnsentRequestIsNotWaiting() {
        let reporter = makeReporter()
        XCTAssertFalse(reporter.requestAutoSwitching(true, of: "phone-a"), "no sender wired: nothing leaves")
        XCTAssertNil(reporter.requestStatus(for: "phone-a"))
    }

    func testSettingTravelsMacToPhoneOnly() {
        XCTAssertTrue(PeerDelivery.bleKindsMacToPhone.contains("attention.setting"))
        XCTAssertFalse(PeerDelivery.bleKindsPhoneToMac.contains("attention.setting"))
    }

    func testTheUIIsToldWhenAPhoneSpeaksOrARequestChanges() {
        let (reporter, _) = settingReporter()
        var changes = 0
        reporter.changed = { changes += 1 }
        reporter.receive(state(auto: true), from: "phone-a")
        XCTAssertEqual(changes, 1)
        reporter.receive(state(auto: true), from: "phone-a")
        XCTAssertEqual(changes, 1, "the same state again is nothing new")
        reporter.requestAutoSwitching(false, of: "phone-a")
        XCTAssertEqual(changes, 2)
        advance(AttentionReporter.settingWait)
        reporter.tick()
        XCTAssertEqual(changes, 3, "the wait ended")
    }

    func testTheWordsDoNotSayWhyARequestWasNotTaken() {
        XCTAssertEqual(PhoneAlertsText.status(.kept), "Your phone kept this setting.")
        XCTAssertEqual(PhoneAlertsText.status(.waiting), "Waiting for your phone to confirm.")
        XCTAssertNil(PhoneAlertsText.status(nil))
        XCTAssertEqual(PhoneAlertsText.elsewhere, "Phone alerts are on another Mac.")
        XCTAssertTrue(PhoneAlertsText.here(reason: "call").contains("On a call"))
        for text in [PhoneAlertsText.elsewhere, PhoneAlertsText.autoCaption, PhoneAlertsText.here(reason: nil)] {
            XCTAssertFalse(text.lowercased().contains("attention"))
            XCTAssertFalse(text.lowercased().contains("primary"))
        }
    }
}
