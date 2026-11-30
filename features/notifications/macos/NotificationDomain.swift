import Foundation

// REMOTE NOTIFICATION DOMAIN (canonical spec: plan/specs/remote-notification-model.md, 2026-11-30).
//
// What this Mac knows about each phone notification, and what the user did with it. The phone stays
// the authority on whether a notification exists (PhoneNotification, Android); a RemoteNotification is
// this Mac's replica of it, a DismissIntent the user's wish to close one. Pure and deterministic:
// event + now -> new state + effects. It knows nothing about TCP, BLE, Notification Center, the notch
// or the UI; adapters in Pairing.swift feed it events and carry out its effects. Content is never
// logged and never part of a DismissIntent (I10).

/// I1: one notification of one phone. `notificationID` is opaque to the Mac (64 hex characters).
struct NotificationIdentity: Hashable, Codable {
    let deviceID: String
    let notificationID: String
}

enum RemoteNotificationKind: Equatable {
    case message
    /// Its own projection is the call card (features/calls); a call never gets a DismissIntent.
    case call
}

struct RemoteNotificationContent: Equatable {
    var packageName: String
    var applicationName: String
    var title: String
    var text: String
    var conversationID: String?

    /// I6 / OQ1-F: "the same content" is the same title and text.
    func sameMessage(as other: RemoteNotificationContent) -> Bool {
        title == other.title && text == other.text
    }
}

/// A phone action this replica offers (bound to its revision). Never shown to AppState as a token.
struct RemoteNotificationAction: Equatable {
    let token: String
    let title: String
    let allowsReply: Bool
}

/// Spec §5. `confirmed`: an unbroken route to the phone since the last confirmation (post or
/// snapshot). `unverified`: a gap since then; the phone had it, it may not have it any more.
enum NotificationPresence: Equatable {
    case confirmed
    case unverified
}

/// This Mac's replica of one phone notification. Never decides whether it exists (I2).
struct RemoteNotification: Equatable {
    let identity: NotificationIdentity
    var kind: RemoteNotificationKind
    var content: RemoteNotificationContent
    /// The highest phone `postTime` received (R1); nil = adopted from Notification Center, unknown (R6).
    var revision: Int64?
    var presence: NotificationPresence
    var actions: [RemoteNotificationAction]
    var confirmedAt: Date
}

/// The user's wish to close a notification, kept apart from the replica so it outlives it (I7).
/// Persisted: identity, revision, delivery, creation time - never content or action tokens.
struct DismissIntent: Codable, Equatable {
    enum Delivery: String, Codable {
        /// The phone could not hear it yet.
        case pending
        /// Sent at least once (the phone may still have refused or missed it).
        case sent
    }

    let identity: NotificationIdentity
    /// The highest revision the user had seen (nil: an adopted replica of unknown revision).
    var revision: Int64?
    var delivery: Delivery
    let createdAt: Date
}

/// One `notifications.post`, as the domain needs it. `reachable`: a dismiss could reach the phone now.
struct NotificationPost: Equatable {
    let identity: NotificationIdentity
    let kind: RemoteNotificationKind
    let content: RemoteNotificationContent
    let revision: Int64
    let actions: [RemoteNotificationAction]
    let hasSound: Bool
    let resync: Bool
    let missed: Bool
    let reachable: Bool
}

/// A delivered Notification Center entry found at launch (spec transition 11).
struct AdoptedNotification: Equatable {
    let identity: NotificationIdentity
    let kind: RemoteNotificationKind
    let content: RemoteNotificationContent
}

enum NotificationDomainEvent: Equatable {
    case post(NotificationPost)
    case remove(NotificationIdentity)
    /// A complete `notifications.sync` from [deviceID] (every part arrived).
    case snapshot(deviceID: String, notificationIDs: Set<String>)
    /// The route events could arrive on is gone (TCP session ended, or the BLE link with no session).
    case routeLost(deviceID: String)
    /// The user closed these here. [reachable]: phones a dismiss reaches now.
    case dismiss([NotificationIdentity], reachable: Set<String>)
    /// An inferred Notification Center Clear All of these.
    case clearAll([NotificationIdentity], reachable: Set<String>)
    /// Launch: Notification Center leftovers. [allowed]: phones this Mac may mirror (trusted, local
    /// grant and the last known capability).
    case adopt([AdoptedNotification], allowed: Set<String>)
    /// Mirroring of this phone ended here (local grant off, the phone's capability off, global off).
    case mirroringRevoked(deviceID: String)
    case forget(deviceID: String)
    /// Only the TTL check, which every other event also runs first.
    case tick
}

enum NotificationDomainEffect: Equatable {
    enum DropReason: String, Equatable {
        case expired
        case limit
    }

    /// Show or replace this replica in the projections. [alert]: sound and moment allowed (I9).
    case show(NotificationIdentity, alert: Bool)
    /// Take this replica out of every projection.
    case hide(NotificationIdentity)
    /// Re-posted as missed while every Mac was away: one "N while away" moment.
    case missed(NotificationIdentity)
    /// Tell the phone. [bulk]: as one Clear All (`notifications.dismissMany`).
    case sendDismiss(deviceID: String, notificationIDs: [String], bulk: Bool)
    /// A launch leftover of a phone this Mac may not mirror: remove it from Notification Center.
    case discard(NotificationIdentity)
    /// These phones' intents changed: persist them.
    case intentsChanged(deviceIDs: Set<String>)
    /// Intents that ended by policy (count only, never ids).
    case intentsDropped(deviceID: String, reason: DropReason, count: Int)
}

/// `a ≥ b` with nil as −∞ (R6).
func notificationRevision(_ a: Int64?, isAtLeast b: Int64?) -> Bool {
    guard let b else { return true }
    guard let a else { return false }
    return a >= b
}

struct NotificationDomain: Equatable {
    /// Persistence policy (OQ2), not invariants.
    static let intentLifetime: TimeInterval = 7 * 24 * 60 * 60
    static let maximumIntentsPerDevice = 200

    private(set) var replicas: [NotificationIdentity: RemoteNotification] = [:]
    private(set) var intents: [NotificationIdentity: DismissIntent] = [:]

    init() {}

    /// Launch with the persisted intents; expired ones are dropped (no replica exists yet).
    init(intents loaded: [DismissIntent], now: Date) {
        for intent in loaded where now.timeIntervalSince(intent.createdAt) < Self.intentLifetime {
            intents[intent.identity] = intent
        }
        for deviceID in Set(intents.keys.map(\.deviceID)) { _ = enforceLimit(deviceID) }
    }

    /// I8: a replica is visible unless an intent covers its revision.
    func isVisible(_ identity: NotificationIdentity) -> Bool {
        replicas[identity].map(isVisible) ?? false
    }

    func isVisible(_ replica: RemoteNotification) -> Bool {
        guard let intent = intents[replica.identity] else { return true }
        return !notificationRevision(intent.revision, isAtLeast: replica.revision)
    }

    var visibleReplicas: [RemoteNotification] { replicas.values.filter(isVisible) }

    func intents(of deviceID: String) -> [DismissIntent] {
        intents.values.filter { $0.identity.deviceID == deviceID }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Every phone this domain holds anything of.
    var deviceIDs: Set<String> { Set(replicas.keys.map(\.deviceID)).union(intents.keys.map(\.deviceID)) }

    mutating func apply(_ event: NotificationDomainEvent, now: Date) -> [NotificationDomainEffect] {
        var effects = expire(now: now)
        switch event {
        case .post(let post): effects += apply(post, now: now)
        case .remove(let identity): effects += remove(identity)
        case .snapshot(let deviceID, let notificationIDs): effects += snapshot(deviceID, notificationIDs, now: now)
        case .routeLost(let deviceID):
            for identity in replicas.keys where identity.deviceID == deviceID { replicas[identity]?.presence = .unverified }
        case .dismiss(let identities, let reachable): effects += dismiss(identities, reachable: reachable, bulk: false, now: now)
        case .clearAll(let identities, let reachable): effects += dismiss(identities, reachable: reachable, bulk: true, now: now)
        case .adopt(let items, let allowed): effects += adopt(items, allowed: allowed, now: now)
        case .mirroringRevoked(let deviceID), .forget(let deviceID): effects += dropDevice(deviceID)
        case .tick: break
        }
        return effects
    }

    // MARK: - Transitions

    /// Transitions 1, 1b, 2 (R1-R6, I6, I9).
    private mutating func apply(_ post: NotificationPost, now: Date) -> [NotificationDomainEffect] {
        let identity = post.identity
        let old = replicas[identity]
        let wasVisible = old.map(isVisible) ?? false
        var effects: [NotificationDomainEffect] = []

        var replica = old ?? RemoteNotification(identity: identity, kind: post.kind, content: post.content, revision: nil,
                                                presence: .confirmed, actions: [], confirmedAt: now)
        // R6: nil is unknown, so any post replaces it; R3: an older post changes nothing but presence.
        let replacesContent = old == nil || notificationRevision(post.revision, isAtLeast: old?.revision)
        let increased = old?.revision.map { post.revision > $0 } ?? true
        if replacesContent {
            replica.kind = post.kind
            replica.content = post.content
            replica.actions = post.actions
            replica.revision = max(post.revision, old?.revision ?? post.revision)
        }
        replica.presence = .confirmed
        replica.confirmedAt = now

        if var intent = intents[identity] {
            // I6 / OQ1-F: same content as the hidden replica keeps the dismissal; without one, only the revision decides.
            let hiddenSame = old.map { !wasVisible && $0.content.sameMessage(as: post.content) } ?? false
            if notificationRevision(intent.revision, isAtLeast: post.revision) || hiddenSame {
                intent.revision = max(intent.revision ?? post.revision, post.revision)
                if post.reachable {
                    intent.delivery = .sent
                    effects.append(.sendDismiss(deviceID: identity.deviceID, notificationIDs: [identity.notificationID], bulk: false))
                }
                intents[identity] = intent
            } else {
                intents[identity] = nil
            }
            effects.append(.intentsChanged(deviceIDs: [identity.deviceID]))
        }

        replicas[identity] = replica
        let visible = isVisible(replica)
        if visible && (!wasVisible || replacesContent) {
            effects.append(.show(identity, alert: increased && !post.resync && post.hasSound))
        } else if !visible && wasVisible {
            effects.append(.hide(identity))
        }
        if visible && post.resync && post.missed && post.kind == .message { effects.append(.missed(identity)) }
        return effects
    }

    /// Transition 3: the phone says it is gone. Its intent, if any, stays (I7).
    private mutating func remove(_ identity: NotificationIdentity) -> [NotificationDomainEffect] {
        guard let replica = replicas.removeValue(forKey: identity) else { return [] }
        return isVisible(replica) ? [.hide(identity)] : []
    }

    /// Transitions 9 (sync part) and 13: I4. Intents are untouched: an empty sync cannot tell
    /// "nothing here" from "you are not the target".
    private mutating func snapshot(_ deviceID: String, _ notificationIDs: Set<String>, now: Date) -> [NotificationDomainEffect] {
        var effects: [NotificationDomainEffect] = []
        for (identity, replica) in replicas where identity.deviceID == deviceID {
            if notificationIDs.contains(identity.notificationID) {
                replicas[identity]?.presence = .confirmed
                replicas[identity]?.confirmedAt = now
            } else {
                let visible = isVisible(replica)
                replicas[identity] = nil
                if visible { effects.append(.hide(identity)) }
            }
        }
        return effects.sorted { $0.sortKey < $1.sortKey }
    }

    /// Transitions 4-7. A call is told to the phone but keeps its replica (the call card owns it).
    private mutating func dismiss(_ identities: [NotificationIdentity], reachable: Set<String>, bulk: Bool,
                                  now: Date) -> [NotificationDomainEffect] {
        var effects: [NotificationDomainEffect] = []
        var toSend: [String: [String]] = [:]
        var changed: Set<String> = []
        for identity in identities {
            let deviceID = identity.deviceID
            let canSend = reachable.contains(deviceID)
            guard let replica = replicas[identity], replica.kind == .message else {
                // Unknown here, or a call: only the phone is told, as before.
                if canSend { toSend[deviceID, default: []].append(identity.notificationID) }
                continue
            }
            let wasVisible = isVisible(replica)
            let previous = intents[identity]
            intents[identity] = DismissIntent(
                identity: identity,
                revision: [replica.revision, previous?.revision].compactMap { $0 }.max(),
                delivery: canSend ? .sent : (previous?.delivery ?? .pending),
                createdAt: previous?.createdAt ?? now
            )
            changed.insert(deviceID)
            if canSend { toSend[deviceID, default: []].append(identity.notificationID) }
            if wasVisible { effects.append(.hide(identity)) }
        }
        for deviceID in changed { effects += enforceLimit(deviceID) }
        for deviceID in toSend.keys.sorted() {
            effects.append(.sendDismiss(deviceID: deviceID, notificationIDs: toSend[deviceID]!, bulk: bulk))
        }
        if !changed.isEmpty { effects.append(.intentsChanged(deviceIDs: changed)) }
        return effects
    }

    /// Transition 11: leftovers become Unverified replicas of unknown revision, without action tokens.
    private mutating func adopt(_ items: [AdoptedNotification], allowed: Set<String>, now: Date) -> [NotificationDomainEffect] {
        var effects: [NotificationDomainEffect] = []
        for item in items {
            guard allowed.contains(item.identity.deviceID) else {
                effects.append(.discard(item.identity))
                continue
            }
            // A post that arrived first knows more.
            guard replicas[item.identity] == nil else { continue }
            let replica = RemoteNotification(identity: item.identity, kind: item.kind, content: item.content, revision: nil,
                                             presence: .unverified, actions: [], confirmedAt: now)
            replicas[item.identity] = replica
            // A persisted intent covers it (nil revision): it leaves Notification Center too.
            if !isVisible(replica) { effects.append(.hide(item.identity)) }
        }
        return effects
    }

    /// Transitions 14 and 15: nothing of this phone stays here.
    private mutating func dropDevice(_ deviceID: String) -> [NotificationDomainEffect] {
        var effects: [NotificationDomainEffect] = []
        for (identity, replica) in replicas where identity.deviceID == deviceID {
            if isVisible(replica) { effects.append(.hide(identity)) }
            replicas[identity] = nil
        }
        let hadIntents = intents.keys.contains { $0.deviceID == deviceID }
        intents = intents.filter { $0.key.deviceID != deviceID }
        if hadIntents { effects.append(.intentsChanged(deviceIDs: [deviceID])) }
        return effects.sorted { $0.sortKey < $1.sortKey }
    }

    /// Transition 16: TTL. A hidden replica whose intent ended is visible again at once, silently (I9).
    private mutating func expire(now: Date) -> [NotificationDomainEffect] {
        let expired = intents.values.filter { now.timeIntervalSince($0.createdAt) >= Self.intentLifetime }
        guard !expired.isEmpty else { return [] }
        return release(expired, reason: .expired)
    }

    /// Transition 16: at most [maximumIntentsPerDevice] per phone; the oldest go first.
    private mutating func enforceLimit(_ deviceID: String) -> [NotificationDomainEffect] {
        let own = intents(of: deviceID)
        guard own.count > Self.maximumIntentsPerDevice else { return [] }
        return release(Array(own.prefix(own.count - Self.maximumIntentsPerDevice)), reason: .limit)
    }

    private mutating func release(_ ended: [DismissIntent], reason: NotificationDomainEffect.DropReason) -> [NotificationDomainEffect] {
        var effects: [NotificationDomainEffect] = []
        var counts: [String: Int] = [:]
        for intent in ended.sorted(by: { $0.createdAt < $1.createdAt }) {
            intents[intent.identity] = nil
            counts[intent.identity.deviceID, default: 0] += 1
            if let replica = replicas[intent.identity], isVisible(replica) { effects.append(.show(intent.identity, alert: false)) }
        }
        for deviceID in counts.keys.sorted() {
            effects.append(.intentsDropped(deviceID: deviceID, reason: reason, count: counts[deviceID]!))
        }
        effects.append(.intentsChanged(deviceIDs: Set(counts.keys)))
        return effects
    }
}

private extension NotificationDomainEffect {
    /// A stable order for effects built from dictionary iteration.
    var sortKey: String {
        switch self {
        case .hide(let identity): return "hide|\(identity.deviceID)|\(identity.notificationID)"
        case .intentsChanged: return "~intents"
        default: return "\(self)"
        }
    }
}
