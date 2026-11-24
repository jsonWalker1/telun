import AppKit
import Foundation
import UserNotifications

// Dedicated Calls module: consolidates the call-domain types and pure logic that were
// previously split across Pairing.swift, NotificationCall.swift and CallOverlayWindow.swift,
// plus the incoming-call presentation state machine (turning a forwarded Android call
// notification into `remoteCall` and driving the floating call overlay).
//
// The outbound "place a call from Mac" request pipeline (sendCall/sendCallWhenConnected/
// flushPendingCallIfPossible/clearCallStatus/setTransientCallStatus) stays in Pairing.swift:
// it needs direct access to the private transport Session, which is not exposed outside
// that file. Behavior here is unchanged from the pre-extraction implementation.

// MARK: - Call domain types

struct RemoteCallAction: Identifiable, Equatable {
    let id: String
    let title: String
}

/// Distinguishes how a displayed call was surfaced, so performRemoteCallAction knows whether to
/// replay a notification action token (legacy fallback) or send a calls.action command (Telecom
/// v2 path). For .telecom calls, `notificationID` holds the Android-generated stable call ID.
enum RemoteCallSource: Equatable {
    case notification
    case telecom
}

struct RemoteCallStatus: Equatable {
    let notificationID: String
    let deviceID: String
    let applicationName: String
    let caller: String
    let detail: String
    let type: String
    let actions: [RemoteCallAction]
    let source: RemoteCallSource
    // BRIDGEY CALL CONTINUITY: routes Android actually reports as available right now (never
    // hardcoded - see CallsController.availableAudioRoutes on the Android side).
    var availableAudioRoutes: [String] = []
    var bluetoothRouteName: String? = nil
    /// CALL-1: an action was sent from this card; its buttons stay locked until the phone sends the
    /// call's next state (a new card) or `callActionLockSeconds` pass - never a second action on a
    /// stale card (e.g. Decline right after Answer, while the "ongoing" update is still on its way).
    var actionSent = false
    /// The Android app the call comes from (CALLS MVP A: per-app visibility, CallAppSettings).
    var packageName: String = ""
}

struct CallRequestPayload: Codable {
    let number: String
    /// Dual SIM (2026-11-24): the SIM to call from; left out, the phone chooses as before.
    var subId: Int? = nil
}

struct CallStatePayload: Codable {
    let version: Int
    let callId: String
    let state: String
    let callerName: String
    let callerNumber: String
}

struct CallActionPayload: Codable {
    let version: Int
    let callId: String
    let action: String
    let route: String?

    init(version: Int, callId: String, action: String, route: String? = nil) {
        self.version = version
        self.callId = callId
        self.action = action
        self.route = route
    }
}

struct CallActionAckPayload: Codable {
    let version: Int
    let callId: String
    let action: String
    let accepted: Bool
}

// MARK: - Pure call-state helpers

private let supportedRemoteCallTypes: Set<String> = ["incoming", "ongoing", "screening", "unknown"]

func normalizedRemoteCallType(_ value: String?) -> String? {
    guard let value, supportedRemoteCallTypes.contains(value) else { return nil }
    return value
}

func remoteCallStatusTitle(_ type: String?) -> String {
    switch type {
    case "incoming": return "Incoming call"
    case "ongoing": return "Call in progress"
    case "screening": return "Call screening"
    default: return "Phone call"
    }
}

func remoteCallDetail(_ detail: String, type: String?) -> String {
    let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    let genericCallDescriptions: Set<String> = [
        "incoming call", "ongoing call", "call in progress", "call screening", "screening call", "phone call",
    ]
    return genericCallDescriptions.contains(trimmed.lowercased()) ? "" : trimmed
}

func shouldUseSystemNotification(callType: String?) -> Bool {
    callType == nil
}

// MARK: - Call action ordering (moved from CallOverlayWindow.swift)

/// CALL-1: how long a card's buttons stay locked after an action when no new call state arrives.
let callActionLockSeconds: TimeInterval = 4

func orderedCallActions(_ actions: [RemoteCallAction]) -> [RemoteCallAction] {
    actions.enumerated().sorted { left, right in
        let leftRank = callActionRank(left.element.title)
        let rightRank = callActionRank(right.element.title)
        return leftRank == rightRank ? left.offset < right.offset : leftRank < rightRank
    }.map(\.element)
}

private func callActionRank(_ title: String) -> Int {
    if title.localizedCaseInsensitiveContains("answer") { return 0 }
    if title.localizedCaseInsensitiveContains("decline") { return 2 }
    return 1
}

// MARK: - calls.state / calls.action wire validation

private let knownRemoteCallStates: Set<String> = ["ringing", "active", "ended", "missed"]
private let knownCallActions: Set<String> = ["answer", "decline", "hangup"]

func isKnownRemoteCallState(_ value: String) -> Bool { knownRemoteCallStates.contains(value) }

func isKnownCallAction(_ value: String) -> Bool { knownCallActions.contains(value) }

// BRIDGEY CALL CONTINUITY: audio route selection. `nil` (no route requested) is valid - existing
// clients/sessions that never send a route keep today's default behavior unchanged.
private let knownAudioRoutes: Set<String> = ["EARPIECE", "SPEAKER", "BLUETOOTH"]

func isValidAudioRoute(_ route: String?) -> Bool {
    guard let route else { return true }
    return knownAudioRoutes.contains(route)
}

/// The overlay actions offered for a live (ringing/active) Telecom-sourced call. Titles match
/// the notification-fallback path's systemCallActionTitles exactly, so orderedCallActions and
/// the overlay's answer/decline color-coding need no Telecom-specific handling.
func telecomCallActions(for state: String) -> [RemoteCallAction] {
    switch state {
    case "ringing": return [RemoteCallAction(id: "answer", title: "Answer"), RemoteCallAction(id: "decline", title: "Decline")]
    case "active": return [RemoteCallAction(id: "hangup", title: "Hang Up")]
    default: return []
    }
}

// MARK: - Call lifecycle (CALLS MVP A)

/// How a mirrored call ended: `ended` once it was answered (on either device) or declined / hung
/// up from this Mac; `missed` when it only ever rang. A decline on the phone itself cannot be told
/// apart from the caller hanging up, so it reads as missed - as in the phone's own call log.
enum RemoteCallOutcome: Equatable {
    case ended
    case missed
}

/// CALLS MVP A: what each mirrored call (by overlay identity) has been so far, so the end of its
/// notification can be shown as ended or missed. Survives a disconnect (the card goes, the phase
/// stays), so a call answered before a reconnect still ends as `ended`. Pure and bounded.
struct RemoteCallPhaseTracker: Equatable {
    private(set) var rang: Set<String> = []
    private(set) var answered: Set<String> = []
    private(set) var endedHere: Set<String> = []
    static let limit = 32

    /// [startsCard]: this post brings the card up (no card for this call was showing). A ringing
    /// call that starts a card is a new call - one id per app means the previous call of the same
    /// app (which may have ended while this Mac was disconnected) must not lend it its phase.
    mutating func observe(identity: String, type: String, startsCard: Bool = false) {
        trimIfNeeded()
        if startsCard && type == "incoming" { forget(identity: identity) }
        switch type {
        case "incoming": rang.insert(identity)
        case "ongoing": answered.insert(identity)
        default: break
        }
    }

    /// An action sent from this Mac: the call was handled here, so it never ends as missed. Answer
    /// counts as answered at once (a short call can end before its "ongoing" post reaches the Mac).
    /// Any other title counts too - VoIP apps send their own, localized titles ("Odmítnout").
    mutating func noteAction(identity: String, title: String) {
        trimIfNeeded()
        if title.localizedCaseInsensitiveContains("answer") {
            answered.insert(identity)
        } else {
            endedHere.insert(identity)
        }
    }

    /// The call's notification is gone on the phone: its outcome, and the call is forgotten.
    mutating func finish(identity: String) -> RemoteCallOutcome {
        defer { forget(identity: identity) }
        if answered.contains(identity) || endedHere.contains(identity) { return .ended }
        return rang.contains(identity) ? .missed : .ended
    }

    mutating func forget(identity: String) {
        rang.remove(identity)
        answered.remove(identity)
        endedHere.remove(identity)
    }

    private mutating func trimIfNeeded() {
        if rang.count + answered.count + endedHere.count > Self.limit { self = RemoteCallPhaseTracker() }
    }
}

/// The short terminal card shown after a call ends (never a lasting "active call" UI).
struct FinishedRemoteCall: Equatable {
    let identity: String
    let caller: String
    let applicationName: String
    let outcome: RemoteCallOutcome
}

func finishedRemoteCallTitle(_ outcome: RemoteCallOutcome) -> String {
    switch outcome {
    case .ended: return "Call ended"
    case .missed: return "Missed call"
    }
}

/// How long the ended/missed card stays before the overlay hides itself.
let finishedRemoteCallDisplaySeconds: TimeInterval = 4

/// A removed call is finished only after this long: Android can replace a ringing notification
/// by its "ongoing" one (a new key, posted up to 450 ms later) - that is the same call, not an end.
let remoteCallFinishSettleSeconds: TimeInterval = 1

/// The overlay is compact (one line + one action) for a call in progress unless the user expanded
/// it, and always for the ended/missed card; ringing calls get the full card.
func callOverlayIsCompact(callType: String?, hasFinishedCall: Bool, expanded: Bool) -> Bool {
    if let callType { return callType == "ongoing" && !expanded }
    return hasFinishedCall
}

// MARK: - Incoming-call presentation lifecycle (moved from Pairing.swift)

extension PairingCoordinator {
    func performRemoteCallAction(_ action: RemoteCallAction, route: String? = nil) {
        guard let call = remoteCall, !call.actionSent else { return }
        remoteCall?.actionSent = true
        DispatchQueue.main.asyncAfter(deadline: .now() + callActionLockSeconds) { [weak self] in
            // Only this card: a newer card from the phone already replaced it (and its lock).
            guard let self, var current = self.remoteCall, current.actionSent,
                  current.notificationID == call.notificationID, current.deviceID == call.deviceID,
                  current.actions == call.actions else { return }
            current.actionSent = false
            self.remoteCall = current
        }
        callPhases.noteAction(identity: callOverlayIdentity(call.notificationID, deviceID: call.deviceID), title: action.title)
        switch call.source {
        case .notification:
            performAndroidNotificationAction(
                call.notificationID,
                deviceID: call.deviceID,
                actionToken: action.id,
                replyText: nil,
                route: route
            )
        case .telecom:
            sendCallControl(callID: call.notificationID, action: action.id, deviceID: call.deviceID, route: route)
        }
    }

    func hideCallOverlay() {
        if let call = remoteCall {
            hiddenCallOverlayIdentity = callOverlayIdentity(call.notificationID, deviceID: call.deviceID)
        }
        dismissFinishedRemoteCall()
        callOverlayWindow.hide()
    }

    func updateRemoteCall(_ payload: RemoteNotificationPayload, deviceID: String) {
        guard let callType = normalizedRemoteCallType(payload.callType) else { return }
        callApps.observe(androidPackage: payload.packageName, displayName: payload.applicationName)
        // CALLS MVP A: an app turned off in Settings → Calls gets no card, no beep (its own Mac app rings).
        guard callApps.shows(payload.packageName) else { return }
        let identity = callOverlayIdentity(payload.notificationId, deviceID: deviceID)
        if let existing = remoteCall,
           existing.notificationID != payload.notificationId || existing.deviceID != deviceID {
            clearRemoteCall()
        }
        // The same call came back within the settle window: it did not end.
        let resumesPendingFinish = pendingCallFinish?.identity == identity
        cancelPendingCallFinish()
        let startsCard = remoteCall == nil && !resumesPendingFinish
        clearCallStatus()
        let actions = (payload.actions ?? []).filter { !$0.allowsReply }.prefix(4).map {
            RemoteCallAction(id: $0.actionToken, title: $0.title)
        }
        remoteCall = RemoteCallStatus(
            notificationID: payload.notificationId,
            deviceID: deviceID,
            applicationName: payload.applicationName,
            caller: payload.title,
            detail: remoteCallDetail(payload.text, type: callType),
            type: callType,
            actions: actions,
            source: .notification,
            availableAudioRoutes: callType == "incoming" ? (payload.availableAudioRoutes ?? []) : [],
            bluetoothRouteName: payload.bluetoothRouteName,
            packageName: payload.packageName
        )
        callPhases.observe(identity: identity, type: callType, startsCard: startsCard)
        NSLog("PLUGIN call card type=%@ starts=%@ resync=%@ actions=%d", callType, String(startsCard),
              String(payload.resync == true), actions.count)
        dismissFinishedRemoteCall()
        if callType != "ongoing" { callOverlayExpanded = false }
        mediaController.callChanged(active: ["incoming", "ongoing"].contains(callType))
        if hiddenCallOverlayIdentity != identity {
            showCallOverlay()
        }
        // A resync (reconnect) of a ringing call replaces the card silently - and counts as heard,
        // so its next ordinary update does not beep mid-ring either.
        if callType == "incoming", audibleCallIdentity != identity {
            if payload.resync != true { NSSound.beep() }
            audibleCallIdentity = identity
        }
    }

    /// The phone removed the call's notification: finish it after [remoteCallFinishSettleSeconds]
    /// unless a post of the same call arrives first (updateRemoteCall cancels this).
    func scheduleRemoteCallFinish(_ call: RemoteCallStatus) {
        let identity = callOverlayIdentity(call.notificationID, deviceID: call.deviceID)
        cancelPendingCallFinish()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingCallFinish?.identity == identity else { return }
            self.pendingCallFinish = nil
            if let current = self.remoteCall,
               self.callOverlayIdentity(current.notificationID, deviceID: current.deviceID) == identity {
                self.finishRemoteCall(current)
            }
        }
        pendingCallFinish = (identity, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + remoteCallFinishSettleSeconds, execute: work)
    }

    func cancelPendingCallFinish() {
        pendingCallFinish?.work.cancel()
        pendingCallFinish = nil
    }

    /// CALLS MVP A: the phone removed the call's notification (call over, or Android's snapshot no
    /// longer has it). Shows "Call ended" / "Missed call" briefly - only if the user had not hidden
    /// the card - and never leaves an active-call UI behind.
    func finishRemoteCall(_ call: RemoteCallStatus) {
        let identity = callOverlayIdentity(call.notificationID, deviceID: call.deviceID)
        let outcome = callPhases.finish(identity: identity)
        NSLog("PLUGIN call finished outcome=%@ hidden=%@", String(describing: outcome), String(hiddenCallOverlayIdentity == identity))
        let wasHidden = hiddenCallOverlayIdentity == identity
        mediaController.callChanged(active: false)
        remoteCall = nil
        hiddenCallOverlayIdentity = nil
        audibleCallIdentity = nil
        callOverlayExpanded = false
        let who = call.caller.isEmpty ? call.applicationName : call.caller
        if outcome == .missed { setTransientCallStatus("Missed call from \(who)") }
        guard !wasHidden else {
            callOverlayWindow.hide()
            return
        }
        finishedRemoteCall = FinishedRemoteCall(identity: identity, caller: call.caller,
                                                applicationName: call.applicationName, outcome: outcome)
        showCallOverlay()
        finishedCallWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.remoteCall == nil else { return }
            self.dismissFinishedRemoteCall()
            self.callOverlayWindow.hide()
        }
        finishedCallWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + finishedRemoteCallDisplaySeconds, execute: work)
    }

    /// The call card's "Don't show calls from <app> on this Mac" (same switch as Settings → Calls).
    func hideCalls(fromPackage androidPackage: String) {
        guard !androidPackage.isEmpty else { return }
        callApps.setShows(false, androidPackage: androidPackage)
        applyCallAppVisibility()
    }

    /// Settings → Calls changed: a card of an app that is now hidden goes at once, without an outcome.
    func applyCallAppVisibility() {
        guard let call = remoteCall, !call.packageName.isEmpty, !callApps.shows(call.packageName) else { return }
        clearRemoteCall()
    }

    func dismissFinishedRemoteCall() {
        finishedCallWorkItem?.cancel()
        finishedCallWorkItem = nil
        finishedRemoteCall = nil
    }

    func toggleCallOverlayExpanded() {
        callOverlayExpanded.toggle()
        showCallOverlay()
    }

    /// Reskin N3 (R1): the notch appeared, went away or changed Space: show or hide the overlay for
    /// the call on screen now, so a call is never shown by neither (or by both).
    func refreshCallSurface() {
        guard remoteCall != nil || finishedRemoteCall != nil else { return }
        if let call = remoteCall, hiddenCallOverlayIdentity == callOverlayIdentity(call.notificationID, deviceID: call.deviceID) { return }
        showCallOverlay()
    }

    func showCallOverlay() {
        // Reskin N3: the notch island shows the call on its screen instead of the overlay.
        if callOverlayDeferredToNotch?() == true {
            callOverlayWindow.hide()
            return
        }
        callOverlayWindow.show(compact: callOverlayIsCompact(
            callType: remoteCall?.type, hasFinishedCall: finishedRemoteCall != nil, expanded: callOverlayExpanded
        ))
    }

    /// Primary incoming-call path: driven by Android's Telecom-sourced `calls.state` messages
    /// rather than the notification-scraping fallback above. Reuses the same `remoteCall`
    /// state and floating overlay, so CallOverlayWindow.swift needs no changes.
    func updateRemoteCallFromTelecom(_ payload: CallStatePayload, deviceID: String) {
        switch payload.state {
        case "ringing", "active":
            let type = payload.state == "ringing" ? "incoming" : "ongoing"
            let identity = callOverlayIdentity(payload.callId, deviceID: deviceID)
            if let existing = remoteCall,
               existing.notificationID != payload.callId || existing.deviceID != deviceID {
                clearRemoteCall()
            }
            clearCallStatus()
            let caller = payload.callerName.isEmpty ? payload.callerNumber : payload.callerName
            let detail = payload.callerName.isEmpty ? "" : payload.callerNumber
            remoteCall = RemoteCallStatus(
                notificationID: payload.callId,
                deviceID: deviceID,
                applicationName: "Phone",
                caller: caller,
                detail: detail,
                type: type,
                actions: telecomCallActions(for: payload.state),
                source: .telecom
            )
            mediaController.callChanged(active: true)
            if hiddenCallOverlayIdentity != identity {
                showCallOverlay()
            }
            if type == "incoming", audibleCallIdentity != identity {
                NSSound.beep()
                audibleCallIdentity = identity
            }
        case "missed":
            let isCurrentCall = remoteCall?.notificationID == payload.callId && remoteCall?.deviceID == deviceID
            if isCurrentCall { clearRemoteCall() }
            let who = payload.callerName.isEmpty ? payload.callerNumber : payload.callerName
            setTransientCallStatus(who.isEmpty ? "Missed call" : "Missed call from \(who)")
        case "ended":
            if remoteCall?.notificationID == payload.callId && remoteCall?.deviceID == deviceID {
                clearRemoteCall()
            }
        default:
            break
        }
    }

    /// Without an outcome (disconnect, feature off, routing): the card goes, the call's phase stays
    /// in `callPhases` so its real end after a reconnect is still reported correctly.
    func clearRemoteCall() {
        mediaController.callChanged(active: false)
        cancelPendingCallFinish()
        guard let call = remoteCall else { return }
        remoteCall = nil
        callOverlayExpanded = false
        callOverlayWindow.hide()
        hiddenCallOverlayIdentity = nil
        audibleCallIdentity = nil
        let identifier = remoteNotificationRequestIdentifier(
            deviceID: call.deviceID,
            notificationID: call.notificationID
        )
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    func callOverlayIdentity(_ notificationID: String, deviceID: String) -> String {
        "\(deviceID)\u{0}\(notificationID)"
    }
}
