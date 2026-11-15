import CryptoKit
import XCTest
@testable import BridgeyMac

final class MediaRemoteControllerTests: XCTestCase {

    // MARK: - Ordering guard (newer state wins, older state cannot overwrite it)

    func testOrderingGuardAdvancesThroughIncreasingSequenceAndRejectsAReplay() {
        var guardValue = MediaRemoteOrderingGuard()
        XCTAssertTrue(guardValue.accept(generation: 1, sequence: 5))
        XCTAssertTrue(guardValue.accept(generation: 1, sequence: 6))
        XCTAssertFalse(guardValue.accept(generation: 1, sequence: 5))
    }

    func testOrderingGuardRejectsANonIncreasingSequenceWithinTheSameGeneration() {
        var guardValue = MediaRemoteOrderingGuard()
        XCTAssertTrue(guardValue.accept(generation: 1, sequence: 3))
        XCTAssertFalse(guardValue.accept(generation: 1, sequence: 3))
        XCTAssertFalse(guardValue.accept(generation: 1, sequence: 2))
    }

    func testOrderingGuardAcceptsAHigherGenerationEvenWithALowerSequence() {
        var guardValue = MediaRemoteOrderingGuard()
        XCTAssertTrue(guardValue.accept(generation: 5, sequence: 100))
        XCTAssertTrue(guardValue.accept(generation: 6, sequence: 1))
        XCTAssertFalse(guardValue.accept(generation: 6, sequence: 1))
    }

    func testOrderingGuardRejectsAStaleGeneration() {
        var guardValue = MediaRemoteOrderingGuard()
        XCTAssertTrue(guardValue.accept(generation: 6, sequence: 1))
        XCTAssertFalse(guardValue.accept(generation: 5, sequence: 999))
    }

    func testResetForgetsTheLastAcceptedStateSoAnyNextStateIsAcceptedAgain() {
        var guardValue = MediaRemoteOrderingGuard()
        XCTAssertTrue(guardValue.accept(generation: 9, sequence: 9))
        guardValue.reset()
        // Same (generation, sequence) as before the reset would normally be rejected as stale;
        // after a disconnect/reconnect this must not block Android's next real state.
        XCTAssertTrue(guardValue.accept(generation: 9, sequence: 9))
    }

    // MARK: - Position extrapolation

    func testExtrapolatedPositionHoldsStillWhenNotPlaying() {
        let state = MediaRemoteState(playing: false, position: 5_000, duration: 60_000, playbackSpeed: 1, positionTimestamp: 1_000)
        XCTAssertEqual(extrapolatedPosition(state, nowMs: 10_000), 5_000)
    }

    func testExtrapolatedPositionAdvancesWhilePlaying() {
        let state = MediaRemoteState(playing: true, position: 5_000, duration: 60_000, playbackSpeed: 1, positionTimestamp: 1_000)
        XCTAssertEqual(extrapolatedPosition(state, nowMs: 4_000), 8_000)
    }

    func testExtrapolatedPositionClampsToKnownDuration() {
        let state = MediaRemoteState(playing: true, position: 59_000, duration: 60_000, playbackSpeed: 1, positionTimestamp: 0)
        XCTAssertEqual(extrapolatedPosition(state, nowMs: 60_000), 60_000)
    }

    // MARK: - MediaRemoteController integration (state ordering + artwork dedup + reconnect)

    @MainActor
    private func makeController(allowed: Bool = true) -> MediaRemoteController {
        let controller = MediaRemoteController()
        controller.allowed = { allowed }
        return controller
    }

    @MainActor
    func testStaleStateDoesNotOverwriteTheCurrentlyDisplayedTrack() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 5, hasSession: true, title: "Track A"))
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 6, hasSession: true, title: "Track B"))
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 5, hasSession: true, title: "Track A (stale replay)"))
        XCTAssertEqual(controller.state.title, "Track B")
    }

    @MainActor
    func testNoSessionIsRepresentedWithoutStaleMetadataLingering() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A", artist: "Artist"))
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 2, sequence: 1, hasSession: false))
        XCTAssertFalse(controller.state.hasSession)
        XCTAssertNil(controller.state.title)
        XCTAssertNil(controller.state.artist)
    }

    @MainActor
    func testDisallowedFeatureIgnoresIncomingState() {
        let controller = makeController(allowed: false)
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A"))
        XCTAssertFalse(controller.state.hasSession)
    }

    @MainActor
    func testResetClearsStateAndAllowsAFreshStateAfterReconnectEvenAtTheSameSequence() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 3, sequence: 10, hasSession: true, title: "Track A"))
        controller.reset()
        XCTAssertFalse(controller.state.hasSession)
        // Android's counters do not reset on reconnect, so the "fresh" post-reconnect push can
        // legitimately carry the same (generation, sequence) as the last state before disconnect.
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 3, sequence: 10, hasSession: true, title: "Track A"))
        XCTAssertEqual(controller.state.title, "Track A")
    }

    /// A tiny but genuinely decodable PNG, built via AppKit rather than hand-rolled bytes, so
    /// NSImage(data:) actually succeeds and the artwork-cache tests exercise real behavior.
    private func decodableArtworkPNG() -> Data {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 2, height: 2).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            XCTFail("could not synthesize test artwork")
            return Data()
        }
        return png
    }

    @MainActor
    func testIdenticalArtworkBytesAreNotDecodedASecondTime() {
        let controller = makeController()
        let pixel = decodableArtworkPNG()
        let hash = SHA256.hash(data: pixel).map { String(format: "%02x", $0) }.joined()
        controller.receive(MediaRemoteStatePayload(
            version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A",
            artworkHash: hash, artwork: pixel.base64EncodedString()
        ))
        let firstArtwork = controller.state.artwork
        XCTAssertNotNil(firstArtwork)
        controller.receive(MediaRemoteStatePayload(
            version: 1, generation: 1, sequence: 2, hasSession: true, title: "Track A still playing",
            artworkHash: hash, artwork: nil // Android omits bytes on unchanged artwork; hash alone must still resolve
        ))
        XCTAssertTrue(firstArtwork === controller.state.artwork)
    }

    @MainActor
    func testArtworkBytesThatDoNotMatchTheClaimedHashAreIgnored() {
        let controller = makeController()
        let pixel = decodableArtworkPNG()
        controller.receive(MediaRemoteStatePayload(
            version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A",
            artworkHash: "not-the-real-hash", artwork: pixel.base64EncodedString()
        ))
        XCTAssertNil(controller.state.artwork)
    }

    @MainActor
    func testCommandSendsTheCurrentlyKnownGenerationSoAndroidCanDetectStaleness() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 7, sequence: 1, hasSession: true, title: "Track A"))
        var sent: (action: String, value: Int64?, generation: Int64)?
        controller.sendAction = { action, value, generation, _ in sent = (action, value, generation); return "r" }
        controller.command("pause")
        XCTAssertEqual(sent?.action, "pause")
        XCTAssertEqual(sent?.generation, 7)
    }

    @MainActor
    func testCommandDoesNothingWithoutAnActiveSession() {
        let controller = makeController()
        var called = false
        controller.sendAction = { _, _, _, _ in called = true; return "r" }
        controller.command("pause")
        XCTAssertFalse(called)
    }

    // MARK: - Volume (capability-aware)

    @MainActor
    func testVolumeIsCarriedThroughWhenTheStatePayloadReportsIt() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(
            version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A",
            capabilities: ["play", "pause", "volume"], volume: 42
        ))
        XCTAssertEqual(controller.state.volume, 42)
        XCTAssertTrue(controller.state.capabilities.contains("volume"))
    }

    @MainActor
    func testVolumeIsNilWhenTheSourceSessionDoesNotSupportIt() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(
            version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A", capabilities: ["play", "pause"]
        ))
        XCTAssertNil(controller.state.volume)
        XCTAssertFalse(controller.state.capabilities.contains("volume"))
    }

    @MainActor
    func testActionAckSurfacesARejectionReasonAndClearsOnTheNextAcceptedAck() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A"))
        controller.receiveAck(MediaRemoteActionAckPayload(version: 1, requestId: "r1", accepted: false, reason: "stale_generation"))
        XCTAssertEqual(controller.lastActionRejectedReason, "stale_generation")
        controller.receiveAck(MediaRemoteActionAckPayload(version: 1, requestId: "r2", accepted: true))
        XCTAssertNil(controller.lastActionRejectedReason)
    }

    // MARK: - Command result (sent is not done; an ack is not done either)

    @MainActor
    private func controllerWithResultChecks(sent: Bool) -> (MediaRemoteController, () -> Void) {
        let controller = MediaRemoteController()
        controller.allowed = { true }
        controller.sendAction = { _, _, _, _ in sent ? "r" : nil }
        var due: (() -> Void)?
        controller.scheduleResultCheck = { _, check in due = check }
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "T", playing: true),
                           from: "25b15cab")
        return (controller, { due?() })
    }

    @MainActor
    func testACommandWithNoRouteIsReportedNotSentAndChangesNothing() {
        // Test 11: never shown as done because a key was pressed.
        let (controller, _) = controllerWithResultChecks(sent: false)
        controller.command("toggle")
        XCTAssertNil(controller.pending)
        XCTAssertEqual(controller.lastActionRejectedReason, "unreachable")
        XCTAssertTrue(controller.displayPlaying, "still playing as last reported")
    }

    @MainActor
    func testPausePendingUntilThePhonesStateConfirmsIt() {
        // Test 8: the panel shows the expected result only while it is pending; the phone's state decides.
        let (controller, _) = controllerWithResultChecks(sent: true)
        controller.command("toggle")
        XCTAssertEqual(controller.pending?.expectedPlaying, false)
        XCTAssertFalse(controller.displayPlaying)
        controller.receiveAck(MediaRemoteActionAckPayload(version: 1, requestId: "r", accepted: true))
        XCTAssertNotNil(controller.pending, "an ack only says the phone got it")
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 2, hasSession: true, title: "T", playing: false))
        XCTAssertNil(controller.pending, "confirmed by the state")
        XCTAssertFalse(controller.displayPlaying)
        XCTAssertNil(controller.lastActionRejectedReason)
    }

    @MainActor
    func testAckedButUnchangedIsNotAppliedAndNoAckIsNoResponse() {
        let (acked, ackedDue) = controllerWithResultChecks(sent: true)
        acked.command("toggle")
        acked.receiveAck(MediaRemoteActionAckPayload(version: 1, requestId: "r", accepted: true))
        ackedDue()
        XCTAssertNil(acked.pending)
        XCTAssertEqual(acked.lastActionRejectedReason, "not_applied")
        XCTAssertTrue(acked.displayPlaying, "back to what the phone reported - music still playing")

        let (silent, silentDue) = controllerWithResultChecks(sent: true)
        silent.command("toggle")
        silentDue()
        XCTAssertEqual(silent.lastActionRejectedReason, "no_response")
        XCTAssertTrue(silent.displayPlaying)
    }

    @MainActor
    func testARejectedAckEndsThePendingCommandAndAnOldCheckDoesNotTouchANewerOne() {
        let (controller, firstDue) = controllerWithResultChecks(sent: true)
        controller.command("toggle")
        controller.receiveAck(MediaRemoteActionAckPayload(version: 1, requestId: "r", accepted: false, reason: "stale_generation"))
        XCTAssertNil(controller.pending)
        XCTAssertEqual(controller.lastActionRejectedReason, "stale_generation")
        controller.command("next")
        firstDue() // the check of the next command (the scheduler keeps the latest one)
        XCTAssertEqual(controller.lastActionRejectedReason, "no_response")
    }

    @MainActor
    func testALateAckOfAnEarlierCommandDoesNotCountForThePendingOne() {
        let (controller, due) = controllerWithResultChecks(sent: true) // every command gets requestId "r"
        controller.command("toggle")
        controller.receiveAck(MediaRemoteActionAckPayload(version: 1, requestId: "older", accepted: false, reason: "stale_generation"))
        XCTAssertNotNil(controller.pending, "not this command's ack")
        XCTAssertNil(controller.lastActionRejectedReason)
        due()
        XCTAssertEqual(controller.lastActionRejectedReason, "no_response")
    }

    @MainActor
    func testASecondToggleWhilePendingAimsAtTheOppositeOfWhatIsShown() {
        let (controller, _) = controllerWithResultChecks(sent: true)
        controller.command("toggle")
        XCTAssertFalse(controller.displayPlaying)
        controller.command("toggle")
        XCTAssertEqual(controller.pending?.expectedPlaying, true)
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 2, hasSession: true, title: "T", playing: true))
        XCTAssertNil(controller.pending, "the final state confirms the second toggle")
        XCTAssertNil(controller.lastActionRejectedReason)
    }

    @MainActor
    func testUnreachableClearsOnceThePhoneAnswersAndAnotherPhonesStateEndsThePending() {
        let (controller, _) = controllerWithResultChecks(sent: false)
        controller.command("toggle")
        XCTAssertEqual(controller.lastActionRejectedReason, "unreachable")
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 2, hasSession: true, title: "T", playing: true))
        XCTAssertNil(controller.lastActionRejectedReason)

        let (other, _) = controllerWithResultChecks(sent: true)
        other.command("toggle")
        other.receive(MediaRemoteStatePayload(version: 1, generation: 7, sequence: 1, hasSession: true, title: "B", playing: false),
                      from: "ff185f1a")
        XCTAssertNil(other.pending, "phone B's state says nothing about a command sent to phone A")
    }

    @MainActor
    func testResetClearsAPendingCommand() {
        let (controller, due) = controllerWithResultChecks(sent: true)
        controller.command("toggle")
        controller.reset()
        XCTAssertNil(controller.pending)
        due()
        XCTAssertNil(controller.lastActionRejectedReason, "a check after reset changes nothing")
    }

    // MARK: - Global media shortcuts: Mac-native vs. Android precedence

    func testPlayingSourceTakesPrecedenceOverAMerelyLoadedOne() {
        XCTAssertTrue(preferMacNativeMediaSource(macPlaying: true, macHasSession: true, androidPlaying: false, androidHasSession: true))
        XCTAssertFalse(preferMacNativeMediaSource(macPlaying: false, macHasSession: true, androidPlaying: true, androidHasSession: true))
    }

    func testMacNativeBreaksTiesWhenBothSourcesArePlaying() {
        XCTAssertTrue(preferMacNativeMediaSource(macPlaying: true, macHasSession: true, androidPlaying: true, androidHasSession: true))
    }

    func testFallsBackToWhicheverHasASessionWhenNeitherIsPlaying() {
        XCTAssertTrue(preferMacNativeMediaSource(macPlaying: false, macHasSession: true, androidPlaying: false, androidHasSession: false))
        XCTAssertFalse(preferMacNativeMediaSource(macPlaying: false, macHasSession: false, androidPlaying: false, androidHasSession: true))
    }

    func testAPausedPhoneSessionWinsOverAPausedMacPlayer() {
        // Music opened (e.g. by the media key itself) must not take the keys away from the phone.
        XCTAssertFalse(preferMacNativeMediaSource(macPlaying: false, macHasSession: true, androidPlaying: false, androidHasSession: true,
                                                  pausedPhoneFirst: true))
    }

    func testWithoutTheActiveTapAPausedMacPlayerKeepsPrecedence() {
        // The passive monitor cannot keep the key from macOS: sending it to the phone too would start both.
        XCTAssertTrue(preferMacNativeMediaSource(macPlaying: false, macHasSession: true, androidPlaying: false, androidHasSession: true))
    }

    // MARK: - Media-key tap (which key events are consumed)

    func testAMediaKeyGoesToThePhoneOnlyWithAnEligibleRemoteTarget() {
        XCTAssertEqual(mediaKeyRoute(isMediaKey: true, remoteTarget: true, remoteAllowed: true, preferMacNative: false), .remote)
    }

    func testWithoutAnEligibleRemoteTargetMacOSKeepsTheKey() {
        XCTAssertEqual(mediaKeyRoute(isMediaKey: true, remoteTarget: false, remoteAllowed: true, preferMacNative: false), .passThrough,
                       "no valid remote target (no player shown: gone, released, nothing held)")
        XCTAssertEqual(mediaKeyRoute(isMediaKey: true, remoteTarget: true, remoteAllowed: false, preferMacNative: false), .passThrough,
                       "Media turned off here")
        XCTAssertEqual(mediaKeyRoute(isMediaKey: true, remoteTarget: true, remoteAllowed: true, preferMacNative: true), .passThrough,
                       "the Mac is playing: native control")
        XCTAssertEqual(mediaKeyRoute(isMediaKey: false, remoteTarget: true, remoteAllowed: true, preferMacNative: false), .passThrough,
                       "not a media key")
    }

    func testMediaKeyEventsAreDecodedAndOtherSystemEventsIgnored() {
        let playDown = (16 << 16) | (0x0A << 8)
        XCTAssertEqual(mediaKeyEvent(subtype: 8, data1: playDown)?.keyCode, 16)
        XCTAssertEqual(mediaKeyEvent(subtype: 8, data1: playDown)?.down, true)
        XCTAssertEqual(mediaKeyEvent(subtype: 8, data1: playDown)?.isRepeat, false)
        XCTAssertEqual(mediaKeyEvent(subtype: 8, data1: playDown | 1)?.isRepeat, true)
        XCTAssertEqual(mediaKeyEvent(subtype: 8, data1: (17 << 16) | (0x0B << 8))?.down, false, "key up")
        XCTAssertNil(mediaKeyEvent(subtype: 8, data1: (0 << 16) | (0x0A << 8)), "sound-up key: macOS keeps it")
        XCTAssertNil(mediaKeyEvent(subtype: 8, data1: (7 << 16) | (0x0A << 8)), "mute key: macOS keeps it")
        XCTAssertNil(mediaKeyEvent(subtype: 7, data1: playDown), "another systemDefined subtype")
    }

    func testMacNativeIsTheHarmlessDefaultWhenNeitherSourceHasAnything() {
        XCTAssertTrue(preferMacNativeMediaSource(macPlaying: false, macHasSession: false, androidPlaying: false, androidHasSession: false))
    }

    // MARK: - Source label (never a raw package name)

    func testSourceLabelUsesTheResolvedAppName() {
        XCTAssertEqual(mediaSourceLabel(appLabel: "YouTube"), "YouTube · Android")
        XCTAssertEqual(mediaSourceLabel(appLabel: "Spotify"), "Spotify · Android")
    }

    func testSourceLabelFallsBackToAndroidAloneWhenNoNameWasResolved() {
        XCTAssertEqual(mediaSourceLabel(appLabel: nil), "Android")
        XCTAssertEqual(mediaSourceLabel(appLabel: ""), "Android")
    }

    // MARK: - Volume state sync (state is authoritative, no client-side hold)

    @MainActor
    func testVolumeReflectsWhateverTheLatestAuthoritativeStateReports() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(
            version: 1, generation: 1, sequence: 1, hasSession: true, title: "Track A",
            capabilities: ["volume"], volume: 30
        ))
        XCTAssertEqual(controller.state.volume, 30)
        // Android's authoritative republish after applying a volume change (not a client-held echo)
        // is what the Mac UI must reflect - simulated here as the next state update.
        controller.receive(MediaRemoteStatePayload(
            version: 1, generation: 1, sequence: 2, hasSession: true, title: "Track A",
            capabilities: ["volume"], volume: 70
        ))
        XCTAssertEqual(controller.state.volume, 70, "the UI must show the new authoritative value, not revert to the previous one")
    }

    // MARK: - MD-10: one phone's player

    @MainActor
    func testCommandsGoBackToThePhoneThatSuppliedTheShownState() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 3, sequence: 1, hasSession: true, title: "Track A"), from: "phone-1")
        var target: String?
        controller.sendAction = { _, _, _, deviceID in target = deviceID; return "r" }
        controller.command("toggle")
        XCTAssertEqual(controller.deviceID, "phone-1")
        XCTAssertEqual(target, "phone-1")
    }

    @MainActor
    func testANewPhoneIsNotComparedAgainstThePreviousPhonesCounters() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 9, sequence: 50, hasSession: true, title: "A"), from: "phone-1")
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "B"), from: "phone-2")
        XCTAssertEqual(controller.state.title, "B")
        XCTAssertEqual(controller.deviceID, "phone-2")
    }

    @MainActor
    func testANoSessionStateFromAnotherPhoneDoesNotReplaceTheShownPlayer() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "A"), from: "phone-1")
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 5, sequence: 9, hasSession: false), from: "phone-2")
        XCTAssertTrue(controller.state.hasSession)
        XCTAssertEqual(controller.state.title, "A")
        XCTAssertEqual(controller.deviceID, "phone-1")
    }

    @MainActor
    func testResetForADeviceClearsOnlyItsOwnPlayer() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "A"), from: "phone-1")
        controller.reset(deviceID: "mac-2")
        XCTAssertTrue(controller.state.hasSession)
        controller.reset(deviceID: "phone-1")
        XCTAssertFalse(controller.state.hasSession)
        XCTAssertNil(controller.deviceID)
    }

    @MainActor
    func testANoSessionStateFromTheTargetHidesThePlayer() {
        let controller = makeController()
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 1, hasSession: true, title: "A"), from: "phone-1")
        controller.receive(MediaRemoteStatePayload(version: 1, generation: 1, sequence: 2, hasSession: false), from: "phone-1")
        XCTAssertFalse(controller.state.hasSession)
        XCTAssertNil(controller.state.title)
    }

    func testPlayerSurvivesUnrelatedFeatureUpdates() {
        XCTAssertFalse(mediaRemoteClearedByFeatureUpdate(capabilities: ["media": true, "files": false], peer: "phone-1", shownFrom: "phone-1"))
        XCTAssertFalse(mediaRemoteClearedByFeatureUpdate(capabilities: ["media": false], peer: "mac-2", shownFrom: "phone-1"))
        XCTAssertTrue(mediaRemoteClearedByFeatureUpdate(capabilities: ["media": false], peer: "phone-1", shownFrom: "phone-1"))
        XCTAssertFalse(mediaRemoteClearedByFeatureUpdate(capabilities: ["media": false], peer: "phone-1", shownFrom: nil))
    }

    // MARK: - One validation of received payloads, shared by the TCP and the BLE path

    private func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    func testAStatePayloadIsAcceptedOnlyAsVersionOneWithinTheLimit() {
        func state(version: Int = 1, artwork: String? = nil) -> Data {
            try! JSONEncoder().encode(MediaRemoteStatePayload(version: version, generation: 2, sequence: 3, hasSession: true,
                                                              title: "T", artwork: artwork))
        }
        XCTAssertEqual(MediaRemoteStatePayload.parse(state())?.title, "T")
        XCTAssertNil(MediaRemoteStatePayload.parse(state(version: 2)))
        XCTAssertNil(MediaRemoteStatePayload.parse(Data("not json".utf8)))
        XCTAssertNil(MediaRemoteStatePayload.parse(json(["version": 1])), "required fields missing")
        let big = state(artwork: String(repeating: "A", count: MediaRemoteStatePayload.maxBytes))
        XCTAssertGreaterThan(big.count, MediaRemoteStatePayload.maxBytes)
        XCTAssertNil(MediaRemoteStatePayload.parse(big))
    }

    func testAnAckPayloadIsAcceptedOnlyAsVersionOneWithinTheLimit() {
        let ack: [String: Any] = ["version": 1, "requestId": "6f1c2a8e-3b7d-4c1e-9a2f-0d4b5e6f7a8b", "accepted": true]
        XCTAssertEqual(MediaRemoteActionAckPayload.parse(json(ack))?.accepted, true)
        XCTAssertNil(MediaRemoteActionAckPayload.parse(json(ack.merging(["version": 0]) { $1 })))
        XCTAssertNil(MediaRemoteActionAckPayload.parse(json(["version": 1, "accepted": true])), "no requestId")
        let big = json(ack.merging(["reason": String(repeating: "x", count: MediaRemoteActionAckPayload.maxBytes)]) { $1 })
        XCTAssertNil(MediaRemoteActionAckPayload.parse(big))
    }

    func testAnAckOfExactlyTheLimitIsAcceptedAndOneByteMoreIsNot() {
        func ack(size: Int) -> Data {
            let base = json(["version": 1, "requestId": "6f1c2a8e-3b7d-4c1e-9a2f-0d4b5e6f7a8b", "accepted": false, "reason": ""])
            let padded = json(["version": 1, "requestId": "6f1c2a8e-3b7d-4c1e-9a2f-0d4b5e6f7a8b", "accepted": false,
                               "reason": String(repeating: "x", count: size - base.count)])
            XCTAssertEqual(padded.count, size)
            return padded
        }
        XCTAssertNotNil(MediaRemoteActionAckPayload.parse(ack(size: MediaRemoteActionAckPayload.maxBytes)))
        XCTAssertNil(MediaRemoteActionAckPayload.parse(ack(size: MediaRemoteActionAckPayload.maxBytes + 1)))
    }

    func testOneKindsPayloadIsNeverAcceptedAsTheOther() {
        let ack = json(["version": 1, "requestId": "6f1c2a8e-3b7d-4c1e-9a2f-0d4b5e6f7a8b", "accepted": true])
        let state = try! JSONEncoder().encode(MediaRemoteStatePayload(version: 1, generation: 2, sequence: 3, hasSession: true, title: "T"))
        XCTAssertNotNil(MediaRemoteActionAckPayload.parse(ack))
        XCTAssertNotNil(MediaRemoteStatePayload.parse(state))
        XCTAssertNil(MediaRemoteStatePayload.parse(ack), "an ack is not a state")
        XCTAssertNil(MediaRemoteActionAckPayload.parse(state), "a state is not an ack")
    }
}
