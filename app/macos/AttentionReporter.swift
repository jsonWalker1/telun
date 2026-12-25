import Foundation

// MULTI-MAC ATTENTION, PHASE 2: THIS MAC AS A SENSOR (spec 2.1, 4.2, 6.1, OD-1)
//
// The Mac never decides which Mac phone alerts go to. It reports its own state (`attention.report`:
// unlocked, locked or away) and, when the user acts on it, a claim; the phone decides and answers with
// `attention.state`. A claim is a three message exchange (OD-1): the intent (a report with `c` and no
// `ch`), the phone's one-time challenge in `attention.state`, and the claim with that challenge.
//
// The epoch (16 random hex) lives as long as this app instance, the sequence number only grows within it
// (R-E1, R-E2). Neither is authentication; the transport authenticates the phone. Nothing here persists
// and no input content is ever read: only whether input happened in a second (R-S1, A7).

enum AttentionMacState: String, Equatable {
    case unlocked, locked, away
}

enum AttentionClaim: String, Equatable {
    case strong, input
}

/// The system signals that make up the state (OD-3): asleep, every display asleep, another user's session
/// on the console, or the screen locked. A lock alone is `locked`, never `away`.
struct AttentionSystemFlags: Equatable {
    var systemAsleep = false
    var screensAsleep = false
    var sessionInactive = false
    var screenLocked = false

    var state: AttentionMacState {
        if systemAsleep || screensAsleep || sessionInactive { return .away }
        return screenLocked ? .locked : .unlocked
    }
}

/// The input claim rule (R-4, T8): after at least 10 s without input, input in 4 of 6 consecutive 1 s ticks.
/// [held] stays while input goes on and ends after 3 s of quiet. Only "was there input" is looked at.
struct AttentionInputDetector {
    static let quietSeconds = 10.0
    static let windowTicks = 6
    static let neededTicks = 4
    static let endsAfterQuiet = 3.0
    static let inputWithin = 1.5

    private var window: [Bool] = []
    private var armed = true
    private(set) var held = false

    /// One tick per second with the seconds since the last input. True exactly when the claim condition becomes true.
    mutating func tick(idleSeconds: Double) -> Bool {
        let input = idleSeconds < Self.inputWithin
        if idleSeconds >= Self.quietSeconds {
            armed = true
            window.removeAll()
        }
        if idleSeconds >= Self.endsAfterQuiet { held = false }
        window.append(input)
        if window.count > Self.windowTicks { window.removeFirst() }
        if armed, window.filter({ $0 }).count >= Self.neededTicks {
            armed = false
            held = true
            return true
        }
        return false
    }
}

/// The wire form of `attention.report` (Mac to phone). `t` and `a` are gone since OD-1.
private struct AttentionReportPayload: Encodable {
    let v = 1
    let k = "attention.report"
    let e: String
    let n: Int
    let st: String
    let c: String?
    let ch: String?
}

/// The wire form of `attention.setting` (Mac to phone, R-SET1, OD-29): exactly one of `auto` and `use`.
private struct AttentionSettingPayload: Encodable {
    let v = 1
    let k = "attention.setting"
    let e: String
    let n: Int
    let auto: Bool?
    let use: Bool?
}

/// What a request to a phone came to: waiting for its answer, or not taken (declined or expired; the Mac cannot tell which).
enum AttentionRequestStatus: Equatable {
    case waiting
    case kept
}

/// The phone's `attention.state` (phone to Mac): whether alerts are here, why, the setting, a challenge.
struct AttentionStatePayload: Decodable, Equatable {
    let v: Int
    let k: String
    let here: Bool
    let r: String?
    let auto: Bool?
    let ch: String?

    static func parse(_ data: Data) -> AttentionStatePayload? {
        guard let state = try? JSONDecoder().decode(AttentionStatePayload.self, from: data),
              state.v == 1, state.k == "attention.state" else { return nil }
        if let r = state.r, !["using", "fallback", "call"].contains(r) { return nil }
        if let ch = state.ch, ch.count != 16 || !ch.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) { return nil }
        return state
    }
}

@MainActor
final class AttentionReporter {
    /// T7: a first input this soon after the screen unlocks is a strong claim.
    static let strongWindow = 30.0
    /// R-C2: an input claim is repeated this often while its condition lasts and alerts are not here.
    static let repeatInterval = 15.0
    /// How long a claim intent waits for its challenge, and how often a strong one is sent again (max 3 tries).
    static let challengeWait = 5.0
    static let strongRetryInterval = 1.0
    static let strongTries = 3
    /// F3: the answer to a challenge is sent only if the user acted this recently.
    static let actionFreshness = 5.0

    /// Delivers one report to one phone (a session, else its BLE link). False when it could not be sent.
    var send: (_ deviceID: String, _ payload: Data) -> Bool = { _, _ in false }
    /// Delivers one `attention.setting` request to one phone. False when it could not be sent.
    var sendSetting: (_ deviceID: String, _ payload: Data) -> Bool = { _, _ in false }
    /// How long a request to turn automatic switching off waits for the user (R-SET1: 60 s on the phone), and a "send alerts here" one.
    static let settingWait = 60.0
    static let useWait = 5.0
    /// The phones that can be reached now (a session or a link).
    var connectedPhones: () -> [String] = { [] }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Seconds since the last keyboard, mouse or scroll event (S-1); a large number when unknown.
    var idleSeconds: () -> Double = { 1_000_000 }
    var diagnostics: (_ event: String, _ outcome: String) -> Void = { _, _ in }
    /// What the settings UI shows changed: a phone's state, or the status of a request.
    var changed: () -> Void = {}

    let epoch: String
    private var sequence = 0
    private(set) var flags: AttentionSystemFlags
    private var detector = AttentionInputDetector()
    private var strongUntil: TimeInterval = 0
    private var strongSentForThisUnlock = true
    private var nextInputRepeat: TimeInterval = 0
    private var lastActionAt: TimeInterval = -1_000

    private struct Pending {
        var claim: AttentionClaim
        var sentAt: TimeInterval
        var tries: Int
    }

    private var pending: [String: Pending] = [:]

    private struct SettingRequest {
        var auto: Bool?
        var sentAt: TimeInterval
    }

    private var settingRequests: [String: SettingRequest] = [:]
    /// A request that was not taken, until the next request or until the phone's state shows what is true (memory only).
    private var keptRequests: Set<String> = []
    /// What each phone last said (memory only, A7).
    private(set) var phoneState: [String: AttentionStatePayload] = [:]

    init(flags: AttentionSystemFlags, epoch: String = AttentionReporter.newEpoch()) {
        self.flags = flags
        self.epoch = epoch
    }

    nonisolated static func newEpoch() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return String(format: "%016llx", UInt64.random(in: 0...UInt64.max))
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    var state: AttentionMacState { flags.state }

    // MARK: System signals

    /// A system signal changed: the new state goes to every reachable phone (a change, no claim).
    func update(_ change: (inout AttentionSystemFlags) -> Void) {
        let before = flags
        change(&flags)
        guard flags != before else { return }
        if flags.state == .unlocked, before.state != .unlocked {
            // The screen is in use again: a first input soon is a strong claim (T7).
            strongUntil = now() + Self.strongWindow
            strongSentForThisUnlock = false
        }
        if flags.state != before.state {
            if flags.state != .unlocked { pending.removeAll() } // a claim of a Mac that is not unlocked is a contradiction
            for phone in connectedPhones() { sendReport(to: phone, claim: nil, challenge: nil) }
        }
    }

    /// A new session or link to [deviceID]: the snapshot, never a claim (I-3).
    func peerReachable(_ deviceID: String) {
        sendReport(to: deviceID, claim: nil, challenge: nil)
    }

    func forget(_ deviceID: String) {
        pending[deviceID] = nil
        settingRequests[deviceID] = nil
        keptRequests.remove(deviceID)
        phoneState[deviceID] = nil
        changed()
    }

    // MARK: Claims

    /// The user acted on this Mac in a way that already reaches the phone (clipboard sent, Find, Ping): a strong claim (OD-28).
    func userActed() {
        lastActionAt = now()
        requestClaim(.strong)
    }

    /// One tick per second: input detection, the unlock window, repeats and expiry.
    func tick() {
        let time = now()
        expireRequests(at: time)
        let idle = idleSeconds()
        let fired = detector.tick(idleSeconds: idle)
        let inputNow = idle < AttentionInputDetector.inputWithin
        if inputNow { lastActionAt = time }
        if inputNow, !strongSentForThisUnlock, time <= strongUntil, state == .unlocked {
            strongSentForThisUnlock = true
            requestClaim(.strong)
        } else if state == .unlocked {
            if fired {
                nextInputRepeat = time + Self.repeatInterval
                requestClaim(.input)
            } else if detector.held, time >= nextInputRepeat, !alertsAreHere {
                nextInputRepeat = time + Self.repeatInterval
                requestClaim(.input)
            }
        }
        for (phone, claim) in pending {
            if time - claim.sentAt >= Self.challengeWait {
                pending[phone] = nil
            } else if claim.claim == .strong, time - claim.sentAt >= Self.strongRetryInterval, claim.tries < Self.strongTries {
                pending[phone] = Pending(claim: .strong, sentAt: time, tries: claim.tries + 1)
                sendReport(to: phone, claim: .strong, challenge: nil)
            }
        }
    }

    /// Alerts are already on this Mac for every phone that told us (so no claim is repeated).
    private var alertsAreHere: Bool {
        let phones = connectedPhones()
        return !phones.isEmpty && phones.allSatisfy { phoneState[$0]?.here == true }
    }

    private func requestClaim(_ claim: AttentionClaim) {
        guard state == .unlocked else { return }
        let time = now()
        for phone in connectedPhones() {
            if let existing = pending[phone], existing.claim == claim, time - existing.sentAt < Self.strongRetryInterval { continue }
            pending[phone] = Pending(claim: claim, sentAt: time, tries: 1)
            sendReport(to: phone, claim: claim, challenge: nil)
        }
    }

    // MARK: Requests to the phone (OD-29)

    /// Where the last request to [deviceID] stands; nil when there is none to show.
    func requestStatus(for deviceID: String) -> AttentionRequestStatus? {
        if settingRequests[deviceID] != nil { return .waiting }
        return keptRequests.contains(deviceID) ? .kept : nil
    }

    /// Asks the phone to turn automatic switching [on] or off. The Mac changes nothing itself: the phone answers
    /// with `attention.state` (turning it on applies at once, turning it off needs the user on the phone). False when it was not sent.
    @discardableResult
    func requestAutoSwitching(_ on: Bool, of deviceID: String) -> Bool {
        sendSettingRequest(to: deviceID, auto: on, use: nil)
    }

    /// Asks the phone to send its alerts to this Mac now ("Send alerts here").
    @discardableResult
    func requestAlertsHere(of deviceID: String) -> Bool {
        sendSettingRequest(to: deviceID, auto: nil, use: true)
    }

    private func sendSettingRequest(to deviceID: String, auto: Bool?, use: Bool?) -> Bool {
        sequence += 1
        let payload = AttentionSettingPayload(e: epoch, n: sequence, auto: auto, use: use)
        guard let data = try? JSONEncoder().encode(payload), sendSetting(deviceID, data) else {
            diagnostics("setting_request_sent", "not_sent")
            return false
        }
        diagnostics("setting_request_sent", "ok")
        keptRequests.remove(deviceID)
        settingRequests[deviceID] = SettingRequest(auto: auto, sentAt: now())
        changed()
        return true
    }

    /// A request stands until the phone's state shows it happened, or its wait is over: then it was not taken.
    private func settleRequests(with state: AttentionStatePayload, from deviceID: String) {
        guard let request = settingRequests[deviceID] else { return }
        let done = request.auto.map { state.auto == $0 } ?? state.here
        if done {
            settingRequests[deviceID] = nil
        }
    }

    private func expireRequests(at time: TimeInterval) {
        for (phone, request) in settingRequests {
            let wait = request.auto == nil ? Self.useWait : Self.settingWait
            if time - request.sentAt >= wait {
                settingRequests[phone] = nil
                keptRequests.insert(phone)
                changed()
            }
        }
    }

    // MARK: The phone's answer

    /// `attention.state` from [deviceID]. A challenge answers a claim intent; it is answered only while the
    /// claim's condition still holds (F3): unlocked and the user acted within the last few seconds.
    func receive(_ state: AttentionStatePayload, from deviceID: String) {
        let before = phoneState[deviceID]
        phoneState[deviceID] = state
        settleRequests(with: state, from: deviceID)
        if before != state { changed() }
        guard let challenge = state.ch else { return }
        guard let claim = pending[deviceID] else {
            diagnostics("challenge_ignored", "no_claim")
            return
        }
        pending[deviceID] = nil
        guard self.state == .unlocked, now() - lastActionAt <= Self.actionFreshness else {
            diagnostics("challenge_ignored", "condition_gone")
            return
        }
        sendReport(to: deviceID, claim: claim.claim, challenge: challenge)
    }

    // MARK: Sending

    @discardableResult
    private func sendReport(to deviceID: String, claim: AttentionClaim?, challenge: String?) -> Bool {
        sequence += 1
        let payload = AttentionReportPayload(e: epoch, n: sequence, st: state.rawValue, c: claim?.rawValue, ch: challenge)
        guard let data = try? JSONEncoder().encode(payload) else { return false }
        let sent = send(deviceID, data)
        diagnostics(claim == nil ? "report_sent" : (challenge == nil ? "claim_intent_sent" : "claim_sent"), sent ? "ok" : "not_sent")
        return sent
    }
}
