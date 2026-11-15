import XCTest
@testable import BridgeyMac

/// Tests for the call-domain logic consolidated into Calls.swift.
/// Moved verbatim from NotificationCallTests (pre-extraction) plus new coverage for
/// call-action ordering edge cases.
final class CallsTests: XCTestCase {
    func testAcceptsOnlyKnownCallTypes() {
        XCTAssertEqual(normalizedRemoteCallType("incoming"), "incoming")
        XCTAssertEqual(normalizedRemoteCallType("ongoing"), "ongoing")
        XCTAssertEqual(normalizedRemoteCallType("screening"), "screening")
        XCTAssertEqual(normalizedRemoteCallType("unknown"), "unknown")
        XCTAssertNil(normalizedRemoteCallType("decline"))
        XCTAssertNil(normalizedRemoteCallType(nil))
    }

    func testProvidesSafeCallTitles() {
        XCTAssertEqual(remoteCallStatusTitle("incoming"), "Incoming call")
        XCTAssertEqual(remoteCallStatusTitle("ongoing"), "Call in progress")
        XCTAssertEqual(remoteCallStatusTitle("screening"), "Call screening")
        XCTAssertEqual(remoteCallStatusTitle("unknown"), "Phone call")
    }

    func testRemovesStaleGenericAndroidCallDescriptionAfterStateTransition() {
        XCTAssertEqual(remoteCallDetail("Incoming call", type: "ongoing"), "")
        XCTAssertEqual(remoteCallDetail("Call in progress", type: "ongoing"), "")
        XCTAssertEqual(remoteCallDetail("  Verified caller  ", type: "incoming"), "Verified caller")
    }

    func testCallOverlayReplacesOnlySystemCallNotifications() {
        XCTAssertTrue(shouldUseSystemNotification(callType: nil))
        XCTAssertFalse(shouldUseSystemNotification(callType: "incoming"))
        XCTAssertFalse(shouldUseSystemNotification(callType: "ongoing"))
    }

    func testCallOverlayPlacesAnswerBeforeDecline() {
        let decline = RemoteCallAction(id: "decline", title: "Decline")
        let answer = RemoteCallAction(id: "answer", title: "Answer")
        XCTAssertEqual(orderedCallActions([decline, answer]), [answer, decline])
    }

    func testCallOverlayPlacesUnrecognizedActionsBetweenAnswerAndDecline() {
        let decline = RemoteCallAction(id: "decline", title: "Decline")
        let answer = RemoteCallAction(id: "answer", title: "Answer")
        let hangUp = RemoteCallAction(id: "hangup", title: "Hang Up")
        XCTAssertEqual(orderedCallActions([decline, hangUp, answer]), [answer, hangUp, decline])
    }

    func testCallOverlayOrderingIsStableForActionsOfEqualRank() {
        let first = RemoteCallAction(id: "first", title: "Hang Up")
        let second = RemoteCallAction(id: "second", title: "Mute")
        XCTAssertEqual(orderedCallActions([first, second]), [first, second])
        XCTAssertEqual(orderedCallActions([second, first]), [second, first])
    }

    // MARK: - calls.state / calls.action (v2 Telecom channel)

    func testOnlyTheFourDocumentedCallStatesAreAccepted() {
        XCTAssertTrue(isKnownRemoteCallState("ringing"))
        XCTAssertTrue(isKnownRemoteCallState("active"))
        XCTAssertTrue(isKnownRemoteCallState("ended"))
        XCTAssertTrue(isKnownRemoteCallState("missed"))
        XCTAssertFalse(isKnownRemoteCallState("incoming"))
        XCTAssertFalse(isKnownRemoteCallState(""))
        XCTAssertFalse(isKnownRemoteCallState("Ringing"))
    }

    func testOnlyTheThreeDocumentedCallActionsAreAccepted() {
        XCTAssertTrue(isKnownCallAction("answer"))
        XCTAssertTrue(isKnownCallAction("decline"))
        XCTAssertTrue(isKnownCallAction("hangup"))
        XCTAssertFalse(isKnownCallAction("hang_up"))
        XCTAssertFalse(isKnownCallAction(""))
    }

    func testRingingTelecomCallOffersAnswerAndDeclineInOverlayOrder() {
        let actions = telecomCallActions(for: "ringing")
        XCTAssertEqual(actions.map(\.title), ["Answer", "Decline"])
        XCTAssertEqual(orderedCallActions(actions).map(\.title), ["Answer", "Decline"])
        // Action ids double as the calls.action command Mac sends back.
        XCTAssertEqual(Set(actions.map(\.id)), ["answer", "decline"])
    }

    func testActiveTelecomCallOffersOnlyHangUp() {
        let actions = telecomCallActions(for: "active")
        XCTAssertEqual(actions.map(\.title), ["Hang Up"])
        XCTAssertEqual(actions.map(\.id), ["hangup"])
    }

    func testTerminalTelecomStatesOfferNoActions() {
        XCTAssertTrue(telecomCallActions(for: "ended").isEmpty)
        XCTAssertTrue(telecomCallActions(for: "missed").isEmpty)
    }

    func testRemoteCallStatusDistinguishesSourceForActionDispatch() {
        let telecomCall = RemoteCallStatus(
            notificationID: "call-id", deviceID: "device", applicationName: "Phone",
            caller: "+15550100", detail: "", type: "incoming",
            actions: telecomCallActions(for: "ringing"), source: .telecom
        )
        let notificationCall = RemoteCallStatus(
            notificationID: "call-id", deviceID: "device", applicationName: "Phone",
            caller: "+15550100", detail: "", type: "incoming",
            actions: telecomCallActions(for: "ringing"), source: .notification
        )
        XCTAssertNotEqual(telecomCall, notificationCall)
        XCTAssertEqual(telecomCall.source, .telecom)
        XCTAssertEqual(notificationCall.source, .notification)
    }

    // MARK: - Call Continuity: audio route selection

    func testNilRouteIsValidMeaningNoRouteChangeRequested() {
        XCTAssertTrue(isValidAudioRoute(nil))
    }

    func testKnownRoutesAreValid() {
        XCTAssertTrue(isValidAudioRoute("EARPIECE"))
        XCTAssertTrue(isValidAudioRoute("SPEAKER"))
        XCTAssertTrue(isValidAudioRoute("BLUETOOTH"))
    }

    func testUnknownOrMalformedRouteIsRejected() {
        XCTAssertFalse(isValidAudioRoute("earpiece"))
        XCTAssertFalse(isValidAudioRoute("GALAXY_BUDS"))
        XCTAssertFalse(isValidAudioRoute(""))
    }

    func testAudioRouteLabelsUseAGenericBluetoothLabelWhenNoDeviceNameIsReported() {
        XCTAssertEqual(audioRouteLabel("EARPIECE", bluetoothName: nil), "📱 Phone")
        XCTAssertEqual(audioRouteLabel("SPEAKER", bluetoothName: nil), "🔊 Speaker")
        XCTAssertEqual(audioRouteLabel("BLUETOOTH", bluetoothName: nil), "🎧 Bluetooth")
    }

    func testAudioRouteLabelUsesTheReportedBluetoothDeviceNameWhenAvailable() {
        XCTAssertEqual(audioRouteLabel("BLUETOOTH", bluetoothName: "Galaxy Buds"), "🎧 Galaxy Buds")
    }

    func testRemoteCallStatusDefaultsToNoAudioRoutesForBackwardCompatibility() {
        let call = RemoteCallStatus(
            notificationID: "call-id", deviceID: "device", applicationName: "Phone",
            caller: "+15550100", detail: "", type: "incoming",
            actions: telecomCallActions(for: "ringing"), source: .telecom
        )
        XCTAssertEqual(call.availableAudioRoutes, [])
        XCTAssertNil(call.bluetoothRouteName)
    }

    // MARK: - CALLS MVP A: call lifecycle

    private let call = "phone\u{0}call-id"

    func testRingingThenEndedOnThePhoneWithoutAnswerIsMissed() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "incoming")
        XCTAssertEqual(phases.finish(identity: call), .missed)
    }

    func testRingingActiveEndedIsEnded() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "incoming")
        phases.observe(identity: call, type: "ongoing")
        XCTAssertEqual(phases.finish(identity: call), .ended)
    }

    func testAShortCallAnsweredFromTheMacEndsAsEndedEvenWithoutAnOngoingUpdate() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "incoming")
        phases.noteAction(identity: call, title: "Answer")
        XCTAssertEqual(phases.finish(identity: call), .ended)
    }

    func testDeclineOrHangUpFromTheMacIsEndedNotMissed() {
        for title in ["Decline", "Hang Up", "Odmítnout", "Zavěsit"] {
            var phases = RemoteCallPhaseTracker()
            phases.observe(identity: call, type: "incoming")
            phases.noteAction(identity: call, title: title)
            XCTAssertEqual(phases.finish(identity: call), .ended, title)
        }
    }

    func testAPhaseSurvivesAReconnectAndItsResyncSoTheRealEndIsStillEnded() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "incoming")
        phases.observe(identity: call, type: "ongoing")
        // Disconnect clears only the card (clearRemoteCall); the resync re-posts the same call.
        phases.observe(identity: call, type: "ongoing")
        XCTAssertEqual(phases.finish(identity: call), .ended)
    }

    func testAnAnsweredCallThatEndedWhileDisconnectedDoesNotMakeTheNextCallOfTheAppEnded() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "ongoing")
        // Disconnect: card cleared without finish; the call ends meanwhile; sync removes nothing shown.
        phases.observe(identity: call, type: "incoming", startsCard: true)
        XCTAssertEqual(phases.finish(identity: call), .missed)
    }

    func testAResyncOfAStillRingingCallKeepsItRinging() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "incoming", startsCard: true)
        phases.observe(identity: call, type: "incoming", startsCard: true) // after reconnect
        XCTAssertEqual(phases.finish(identity: call), .missed)
    }

    func testAnOngoingCallStartingACardKeepsItsAnsweredPhase() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "incoming", startsCard: true)
        phases.observe(identity: call, type: "ongoing", startsCard: true) // reconnect mid-call
        XCTAssertEqual(phases.finish(identity: call), .ended)
    }

    func testTheFinishSettleWindowCoversAndroidsDelayedOngoingPost() {
        XCTAssertGreaterThan(remoteCallFinishSettleSeconds, 0.45)
        XCTAssertLessThan(remoteCallFinishSettleSeconds, finishedRemoteCallDisplaySeconds)
    }

    func testFinishForgetsTheCallSoTheSameIdentityStartsFresh() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: call, type: "ongoing")
        _ = phases.finish(identity: call)
        XCTAssertEqual(phases, RemoteCallPhaseTracker())
        phases.observe(identity: call, type: "incoming")
        XCTAssertEqual(phases.finish(identity: call), .missed)
    }

    func testRepeatedUpdatesOfOneCallAreOneCall() {
        var phases = RemoteCallPhaseTracker()
        for _ in 0..<5 { phases.observe(identity: call, type: "incoming") }
        XCTAssertEqual(phases.rang.count, 1)
        XCTAssertEqual(phases.finish(identity: call), .missed)
    }

    func testCallsOfDifferentPhonesOrAppsStayApart() {
        var phases = RemoteCallPhaseTracker()
        phases.observe(identity: "a\u{0}x", type: "ongoing")
        phases.observe(identity: "b\u{0}x", type: "incoming")
        XCTAssertEqual(phases.finish(identity: "b\u{0}x"), .missed)
        XCTAssertEqual(phases.finish(identity: "a\u{0}x"), .ended)
    }

    func testThePhaseTrackerStaysBounded() {
        var phases = RemoteCallPhaseTracker()
        for index in 0..<200 { phases.observe(identity: "c\(index)", type: "incoming") }
        XCTAssertLessThanOrEqual(phases.rang.count, RemoteCallPhaseTracker.limit + 1)
    }

    func testFinishedCallTitles() {
        XCTAssertEqual(finishedRemoteCallTitle(.ended), "Call ended")
        XCTAssertEqual(finishedRemoteCallTitle(.missed), "Missed call")
    }

    func testOverlayIsCompactForACallInProgressAndForTheFinishedCardOnly() {
        XCTAssertFalse(callOverlayIsCompact(callType: "incoming", hasFinishedCall: false, expanded: false))
        XCTAssertTrue(callOverlayIsCompact(callType: "ongoing", hasFinishedCall: false, expanded: false))
        XCTAssertFalse(callOverlayIsCompact(callType: "ongoing", hasFinishedCall: false, expanded: true))
        XCTAssertFalse(callOverlayIsCompact(callType: "screening", hasFinishedCall: false, expanded: false))
        XCTAssertTrue(callOverlayIsCompact(callType: nil, hasFinishedCall: true, expanded: false))
        XCTAssertFalse(callOverlayIsCompact(callType: nil, hasFinishedCall: false, expanded: false))
    }
}
