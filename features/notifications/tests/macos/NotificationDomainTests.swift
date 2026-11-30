import Foundation
import XCTest
@testable import BridgeyMac

/// REMOTE NOTIFICATION DOMAIN: the lifecycle of plan/specs/remote-notification-model.md (transitions 1-16,
/// R1-R6, I1-I10 where a pure model can show them).
final class NotificationDomainTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private let samsung = "samsung"
    private let pixel = "pixel"

    private func id(_ c: Character, _ device: String = "samsung") -> NotificationIdentity {
        NotificationIdentity(deviceID: device, notificationID: String(repeating: c, count: 64))
    }

    private func content(_ text: String = "hi", title: String = "Jana") -> RemoteNotificationContent {
        RemoteNotificationContent(packageName: "com.whatsapp", applicationName: "WhatsApp", title: title, text: text, conversationID: nil)
    }

    private func post(_ identity: NotificationIdentity, _ revision: Int64, text: String = "hi", kind: RemoteNotificationKind = .message,
                      sound: Bool = true, resync: Bool = false, missed: Bool = false, reachable: Bool = true) -> NotificationDomainEvent {
        .post(NotificationPost(identity: identity, kind: kind, content: content(text), revision: revision,
                               actions: [RemoteNotificationAction(token: String(repeating: "f", count: 64), title: "Reply", allowsReply: true)],
                               hasSound: sound, resync: resync, missed: missed, reachable: reachable))
    }

    private func domain(_ events: [NotificationDomainEvent], at now: Date? = nil) -> NotificationDomain {
        var domain = NotificationDomain()
        events.forEach { _ = domain.apply($0, now: now ?? t0) }
        return domain
    }

    private func sends(_ effects: [NotificationDomainEffect]) -> [NotificationDomainEffect] {
        effects.filter { if case .sendDismiss = $0 { return true } else { return false } }
    }

    // MARK: post (transitions 1, 2; R1-R6; I9)

    func testInitialPostIsConfirmedShownAndAlerts() {
        var d = NotificationDomain()
        XCTAssertEqual(d.apply(post(id("a"), 10), now: t0), [.show(id("a"), alert: true)])
        XCTAssertEqual(d.replicas[id("a")]?.presence, .confirmed)
        XCTAssertEqual(d.replicas[id("a")]?.revision, 10)
        XCTAssertTrue(d.isVisible(id("a")))
    }

    func testSameRevisionReplacesContentSilently() {
        var d = domain([post(id("a"), 10, text: "short")])
        XCTAssertEqual(d.apply(post(id("a"), 10, text: "the full text"), now: t0), [.show(id("a"), alert: false)])
        XCTAssertEqual(d.replicas[id("a")]?.content.text, "the full text")
    }

    func testOlderRevisionConfirmsButNeverReplacesContentOrRevision() {
        var d = domain([post(id("a"), 10, text: "new"), .routeLost(deviceID: samsung)])
        XCTAssertEqual(d.apply(post(id("a"), 5, text: "old"), now: t0), [])
        XCTAssertEqual(d.replicas[id("a")]?.content.text, "new")
        XCTAssertEqual(d.replicas[id("a")]?.revision, 10) // I9: never decreases
        XCTAssertEqual(d.replicas[id("a")]?.presence, .confirmed)
    }

    func testNewerRevisionAlertsOnlyWhenNotResyncAndAudible() {
        var d = domain([post(id("a"), 10)])
        XCTAssertEqual(d.apply(post(id("a"), 20, text: "2"), now: t0), [.show(id("a"), alert: true)])
        XCTAssertEqual(d.apply(post(id("a"), 30, text: "3", resync: true), now: t0), [.show(id("a"), alert: false)])
        XCTAssertEqual(d.apply(post(id("a"), 40, text: "4", sound: false), now: t0), [.show(id("a"), alert: false)])
    }

    func testMissedIsSaidOnlyForAVisibleResyncedMessage() {
        var d = NotificationDomain()
        XCTAssertEqual(d.apply(post(id("a"), 10, resync: true, missed: true), now: t0),
                       [.show(id("a"), alert: false), .missed(id("a"))])
        XCTAssertFalse(d.apply(post(id("b"), 10, kind: .call, resync: true, missed: true), now: t0).contains(.missed(id("b"))))
    }

    // MARK: dismiss (transitions 4, 5, 6, 7)

    func testDismissWithThePhoneReachableHidesSendsAndRecordsASentIntent() {
        var d = domain([post(id("a"), 10)])
        let effects = d.apply(.dismiss([id("a")], reachable: [samsung]), now: t0)
        XCTAssertEqual(effects, [.hide(id("a")), .sendDismiss(deviceID: samsung, notificationIDs: [id("a").notificationID], bulk: false),
                                 .intentsChanged(deviceIDs: [samsung])])
        XCTAssertEqual(d.intents[id("a")], DismissIntent(identity: id("a"), revision: 10, delivery: .sent, createdAt: t0))
        XCTAssertFalse(d.isVisible(id("a")))
        XCTAssertNotNil(d.replicas[id("a")]) // hidden, kept for OQ1-F
    }

    func testDismissWhileThePhoneIsOfflineQueuesAPendingIntent() {
        var d = domain([post(id("a"), 10)])
        let effects = d.apply(.dismiss([id("a")], reachable: []), now: t0)
        XCTAssertEqual(effects, [.hide(id("a")), .intentsChanged(deviceIDs: [samsung])])
        XCTAssertEqual(d.intents[id("a")]?.delivery, .pending)
    }

    func testClearAllSendsOneBulkDismissPerReachablePhoneAndQueuesTheRest() {
        var d = domain([post(id("a"), 10), post(id("b"), 11), post(id("c", pixel), 12)])
        let effects = d.apply(.clearAll([id("a"), id("b"), id("c", pixel)], reachable: [samsung]), now: t0)
        XCTAssertEqual(sends(effects), [.sendDismiss(deviceID: samsung, notificationIDs: [id("a").notificationID, id("b").notificationID], bulk: true)])
        XCTAssertEqual(d.intents[id("c", pixel)]?.delivery, .pending)
        XCTAssertTrue(d.visibleReplicas.isEmpty)
    }

    func testACallIsToldToThePhoneButNeverGetsAnIntent() {
        var d = domain([post(id("a"), 10, kind: .call)])
        XCTAssertEqual(d.apply(.dismiss([id("a")], reachable: [samsung]), now: t0),
                       [.sendDismiss(deviceID: samsung, notificationIDs: [id("a").notificationID], bulk: false)])
        XCTAssertTrue(d.intents.isEmpty)
        XCTAssertTrue(d.isVisible(id("a")))
    }

    // MARK: re-post against an intent (transition 1b, 2; I6, OQ1-F)

    func testARepostOfTheDismissedRevisionIsDismissedOnThePhoneAndNeverShown() {
        var d = domain([post(id("a"), 10), .dismiss([id("a")], reachable: []), .routeLost(deviceID: samsung)])
        XCTAssertEqual(d.apply(post(id("a"), 10, resync: true), now: t0),
                       [.sendDismiss(deviceID: samsung, notificationIDs: [id("a").notificationID], bulk: false),
                        .intentsChanged(deviceIDs: [samsung])])
        XCTAssertEqual(d.intents[id("a")]?.delivery, .sent)
        XCTAssertFalse(d.isVisible(id("a")))
    }

    func testARepostWhileStillUnreachableKeepsTheIntentPending() {
        var d = domain([post(id("a"), 10), .dismiss([id("a")], reachable: [])])
        XCTAssertTrue(sends(d.apply(post(id("a"), 10, resync: true, reachable: false), now: t0)).isEmpty)
        XCTAssertEqual(d.intents[id("a")]?.delivery, .pending)
    }

    func testANewerRevisionWithTheSameContentKeepsTheDismissal() {
        var d = domain([post(id("a"), 10, text: "hi"), .dismiss([id("a")], reachable: [])])
        let effects = d.apply(post(id("a"), 11, text: "hi", resync: true), now: t0)
        XCTAssertFalse(effects.contains { if case .show = $0 { return true } else { return false } })
        XCTAssertEqual(sends(effects).count, 1)
        XCTAssertEqual(d.intents[id("a")]?.revision, 11)
        XCTAssertFalse(d.isVisible(id("a")))
    }

    func testANewerRevisionWithOtherContentEndsTheDismissalAndShowsIt() {
        var d = domain([post(id("a"), 10, text: "hi"), .dismiss([id("a")], reachable: [])])
        let effects = d.apply(post(id("a"), 11, text: "a new message"), now: t0)
        XCTAssertEqual(effects, [.intentsChanged(deviceIDs: [samsung]), .show(id("a"), alert: true)])
        XCTAssertNil(d.intents[id("a")])
        XCTAssertEqual(d.replicas[id("a")]?.content.text, "a new message")
    }

    func testWithoutAHiddenReplicaOnlyTheRevisionDecides() {
        var same = domain([post(id("a"), 10), .dismiss([id("a")], reachable: []), .remove(id("a"))])
        XCTAssertTrue(same.apply(post(id("a"), 11, text: "hi"), now: t0).contains(.show(id("a"), alert: true)))
        XCTAssertNil(same.intents[id("a")])

        var older = domain([post(id("a"), 10), .dismiss([id("a")], reachable: []), .remove(id("a"))])
        XCTAssertEqual(sends(older.apply(post(id("a"), 10), now: t0)).count, 1)
        XCTAssertFalse(older.isVisible(id("a")))
    }

    // MARK: remove (transition 3)

    func testRemoveHidesAVisibleReplicaAndKeepsAnIntent() {
        var d = domain([post(id("a"), 10), post(id("b"), 11), .dismiss([id("b")], reachable: [])])
        XCTAssertEqual(d.apply(.remove(id("a")), now: t0), [.hide(id("a"))])
        XCTAssertEqual(d.apply(.remove(id("b")), now: t0), []) // already hidden
        XCTAssertNotNil(d.intents[id("b")]) // I7: removal never ends an intent
        XCTAssertTrue(d.replicas.isEmpty)
    }

    // MARK: presence (transitions 8, 9, 10; spec §5)

    func testLosingTheRouteMakesOnlyThatPhonesReplicasUnverified() {
        var d = domain([post(id("a"), 10), post(id("c", pixel), 10)])
        XCTAssertEqual(d.apply(.routeLost(deviceID: samsung), now: t0), [])
        XCTAssertEqual(d.replicas[id("a")]?.presence, .unverified)
        XCTAssertEqual(d.replicas[id("c", pixel)]?.presence, .confirmed)
        XCTAssertTrue(d.isVisible(id("a"))) // an unverified replica stays visible (I2)
    }

    func testABleRepostConfirmsWhatCameAndLeavesTheRestUnverified() {
        var d = domain([post(id("a"), 10), post(id("b"), 11), .routeLost(deviceID: samsung)])
        _ = d.apply(post(id("a"), 10, resync: true), now: t0)
        XCTAssertEqual(d.replicas[id("a")]?.presence, .confirmed)
        XCTAssertEqual(d.replicas[id("b")]?.presence, .unverified) // no sync over the link
        XCTAssertNotNil(d.replicas[id("b")])
    }

    func testACompleteSnapshotConfirmsWhatItHasAndRemovesTheRestOfThatPhoneOnly() {
        var d = domain([post(id("a"), 10), post(id("b"), 11), post(id("c", pixel), 12),
                        .dismiss([id("d")], reachable: []), .routeLost(deviceID: samsung)])
        XCTAssertEqual(d.apply(.snapshot(deviceID: samsung, notificationIDs: [id("a").notificationID]), now: t0), [.hide(id("b"))])
        XCTAssertEqual(d.replicas[id("a")]?.presence, .confirmed)
        XCTAssertNil(d.replicas[id("b")])
        XCTAssertNotNil(d.replicas[id("c", pixel)]) // I1
    }

    func testAnEmptySnapshotRemovesReplicasButNeverIntents() {
        // Transition 13: the former target gets an empty sync; the user's dismissal stays (I4, I7, OQ7).
        var d = domain([post(id("a"), 10), .dismiss([id("a")], reachable: [])])
        _ = d.apply(.snapshot(deviceID: samsung, notificationIDs: []), now: t0)
        XCTAssertTrue(d.replicas.isEmpty)
        XCTAssertEqual(d.intents[id("a")]?.delivery, .pending)
        // This Mac becomes the target again: the same revision is dismissed on the phone.
        XCTAssertEqual(sends(d.apply(post(id("a"), 10, resync: true), now: t0)).count, 1)
        XCTAssertFalse(d.isVisible(id("a")))
    }

    // MARK: Mac restart (transition 11; R6)

    func testAdoptionMakesUnverifiedReplicasOfUnknownRevisionAndDiscardsOtherPhones() {
        var d = NotificationDomain()
        let effects = d.apply(.adopt([AdoptedNotification(identity: id("a"), kind: .message, content: content("old")),
                                      AdoptedNotification(identity: id("x", "stranger"), kind: .message, content: content())],
                                     allowed: [samsung]), now: t0)
        XCTAssertEqual(effects, [.discard(id("x", "stranger"))])
        XCTAssertEqual(d.replicas[id("a")]?.presence, .unverified)
        XCTAssertNil(d.replicas[id("a")]?.revision)
        XCTAssertEqual(d.replicas[id("a")]?.actions, [])
        // R6: any post replaces it; a resync stays silent.
        XCTAssertEqual(d.apply(post(id("a"), 5, text: "fresh", resync: true), now: t0), [.show(id("a"), alert: false)])
        XCTAssertEqual(d.replicas[id("a")]?.content.text, "fresh")
        XCTAssertEqual(d.replicas[id("a")]?.presence, .confirmed)
    }

    func testAdoptionNeverOverridesAPostThatArrivedFirst() {
        var d = domain([post(id("a"), 10, text: "live")])
        _ = d.apply(.adopt([AdoptedNotification(identity: id("a"), kind: .message, content: content("old"))], allowed: [samsung]), now: t0)
        XCTAssertEqual(d.replicas[id("a")]?.content.text, "live")
        XCTAssertEqual(d.replicas[id("a")]?.revision, 10)
    }

    func testAnAdoptedLeftoverCoveredByAPersistedIntentLeavesNotificationCenter() {
        var d = NotificationDomain(intents: [DismissIntent(identity: id("a"), revision: 10, delivery: .pending, createdAt: t0)], now: t0)
        XCTAssertEqual(d.apply(.adopt([AdoptedNotification(identity: id("a"), kind: .message, content: content())], allowed: [samsung]), now: t0),
                       [.hide(id("a"))])
    }

    func testDismissingAnAdoptedReplicaKeepsItHiddenOnItsFirstRepost() {
        var d = domain([.adopt([AdoptedNotification(identity: id("a"), kind: .message, content: content("hi"))], allowed: [samsung]),
                        .dismiss([id("a")], reachable: [])])
        XCTAssertNil(d.intents[id("a")]?.revision)
        XCTAssertEqual(sends(d.apply(post(id("a"), 99, text: "hi", resync: true), now: t0)).count, 1) // same content (OQ1-F)
        XCTAssertFalse(d.isVisible(id("a")))
    }

    // MARK: revoke and Forget (transitions 14, 15)

    func testMirroringRevokedDropsEverythingOfThatPhoneOnly() {
        var d = domain([post(id("a"), 10), post(id("b"), 11), .dismiss([id("b")], reachable: []), post(id("c", pixel), 12)])
        XCTAssertEqual(d.apply(.mirroringRevoked(deviceID: samsung), now: t0), [.hide(id("a")), .intentsChanged(deviceIDs: [samsung])])
        XCTAssertEqual(d.deviceIDs, [pixel])
        XCTAssertTrue(d.intents(of: samsung).isEmpty)
    }

    func testForgetDropsEverythingOfThatPhone() {
        var d = domain([post(id("a"), 10), .dismiss([id("a")], reachable: []), post(id("c", pixel), 12)])
        XCTAssertEqual(d.apply(.forget(deviceID: samsung), now: t0), [.intentsChanged(deviceIDs: [samsung])])
        XCTAssertEqual(d.deviceIDs, [pixel])
    }

    // MARK: TTL and limit (transition 16; OQ2)

    func testAnExpiredIntentEndsAndItsHiddenReplicaIsShownSilently() {
        var d = domain([post(id("a"), 10), .dismiss([id("a")], reachable: [])])
        XCTAssertEqual(d.apply(.tick, now: t0.addingTimeInterval(NotificationDomain.intentLifetime - 1)), [])
        XCTAssertEqual(d.apply(.tick, now: t0.addingTimeInterval(NotificationDomain.intentLifetime)),
                       [.show(id("a"), alert: false), .intentsDropped(deviceID: samsung, reason: .expired, count: 1),
                        .intentsChanged(deviceIDs: [samsung])])
        XCTAssertTrue(d.isVisible(id("a")))
        XCTAssertTrue(d.intents.isEmpty)
    }

    func testEveryEventRunsTheTtlFirst() {
        var d = domain([post(id("a"), 10), .dismiss([id("a")], reachable: [])])
        let effects = d.apply(post(id("b"), 1), now: t0.addingTimeInterval(NotificationDomain.intentLifetime + 1))
        XCTAssertTrue(effects.contains(.intentsDropped(deviceID: samsung, reason: .expired, count: 1)))
    }

    func testThe201stIntentOfAPhoneEvictsItsOldest() {
        var d = NotificationDomain()
        let ids = (0...NotificationDomain.maximumIntentsPerDevice).map {
            NotificationIdentity(deviceID: samsung, notificationID: String(format: "%064x", $0))
        }
        var last: [NotificationDomainEffect] = []
        for (index, identity) in ids.enumerated() {
            let at = t0.addingTimeInterval(TimeInterval(index))
            _ = d.apply(.post(NotificationPost(identity: identity, kind: .message, content: content("\(index)"), revision: 1, actions: [],
                                               hasSound: false, resync: false, missed: false, reachable: false)), now: at)
            last = d.apply(.dismiss([identity], reachable: []), now: at)
        }
        XCTAssertEqual(d.intents(of: samsung).count, NotificationDomain.maximumIntentsPerDevice)
        XCTAssertNil(d.intents[ids[0]])
        XCTAssertTrue(last.contains(.intentsDropped(deviceID: samsung, reason: .limit, count: 1)))
        XCTAssertTrue(last.contains(.show(ids[0], alert: false)))
        XCTAssertTrue(d.isVisible(ids[0]))
    }

    func testLoadingDropsExpiredIntentsAndKeepsTheLimit() {
        let old = DismissIntent(identity: id("a"), revision: 1, delivery: .pending, createdAt: t0.addingTimeInterval(-NotificationDomain.intentLifetime))
        let many = (0...NotificationDomain.maximumIntentsPerDevice).map {
            DismissIntent(identity: NotificationIdentity(deviceID: pixel, notificationID: String(format: "%064x", $0)), revision: 1,
                          delivery: .sent, createdAt: t0.addingTimeInterval(TimeInterval($0)))
        }
        let d = NotificationDomain(intents: [old] + many, now: t0.addingTimeInterval(1_000))
        XCTAssertNil(d.intents[id("a")])
        XCTAssertEqual(d.intents(of: pixel).count, NotificationDomain.maximumIntentsPerDevice)
        XCTAssertNil(d.intents[many[0].identity])
    }

    // MARK: invariants

    func testI1NothingOfOnePhoneTouchesAnother() {
        var d = domain([post(id("a"), 10), post(id("a", pixel), 10)])
        _ = d.apply(.dismiss([id("a")], reachable: [samsung]), now: t0)
        _ = d.apply(.snapshot(deviceID: samsung, notificationIDs: []), now: t0)
        _ = d.apply(.routeLost(deviceID: samsung), now: t0)
        XCTAssertTrue(d.isVisible(id("a", pixel)))
        XCTAssertEqual(d.replicas[id("a", pixel)]?.presence, .confirmed)
        XCTAssertNil(d.intents[id("a", pixel)])
    }

    func testI2ASnapshotNeverCreatesAReplica() {
        var d = NotificationDomain()
        XCTAssertEqual(d.apply(.snapshot(deviceID: samsung, notificationIDs: [id("a").notificationID]), now: t0), [])
        XCTAssertTrue(d.replicas.isEmpty)
    }

    func testI8VisibilityIsAFunctionOfReplicasAndIntents() {
        let d = domain([post(id("a"), 10), post(id("b"), 11), .dismiss([id("b")], reachable: [])])
        XCTAssertEqual(Set(d.visibleReplicas.map(\.identity)), [id("a")])
        for replica in d.replicas.values {
            let covered = d.intents[replica.identity].map { notificationRevision($0.revision, isAtLeast: replica.revision) } ?? false
            XCTAssertEqual(d.isVisible(replica), !covered)
        }
    }

    func testRevisionComparisonTreatsNilAsMinusInfinity() {
        XCTAssertTrue(notificationRevision(nil, isAtLeast: nil))
        XCTAssertTrue(notificationRevision(1, isAtLeast: nil))
        XCTAssertFalse(notificationRevision(nil, isAtLeast: 1))
        XCTAssertTrue(notificationRevision(2, isAtLeast: 2))
        XCTAssertFalse(notificationRevision(1, isAtLeast: 2))
    }

    // MARK: persistence (spec §6; I10)

    func testIntentsPersistPerPhoneWithoutContentAndUntrustedPhonesAreDropped() throws {
        let suite = "NotificationDomainTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DismissIntentStore(defaults: defaults)
        let a = DismissIntent(identity: id("a"), revision: 10, delivery: .pending, createdAt: t0)
        let b = DismissIntent(identity: id("b", pixel), revision: nil, delivery: .sent, createdAt: t0)
        store.save([a], for: samsung)
        store.save([b], for: pixel)

        let encoded = try XCTUnwrap(defaults.string(forKey: "settings.notifications.samsung.dismissIntents"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
        let item = try XCTUnwrap((json["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(item.keys), ["n", "r", "d", "c"]) // identity, revision, delivery, time - nothing else

        XCTAssertEqual(store.load(trustedDeviceIDs: [samsung]), [a])
        XCTAssertNil(defaults.string(forKey: "settings.notifications.pixel.dismissIntents")) // untrusted: removed
        store.save([], for: samsung)
        XCTAssertNil(defaults.string(forKey: "settings.notifications.samsung.dismissIntents"))
    }

    func testAnUnreadableRecordIsDropped() throws {
        let suite = "NotificationDomainTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(#"{"v":1,"items":[{"n":"not-an-id","d":"sent","c":1}]}"#, forKey: "settings.notifications.samsung.dismissIntents")
        XCTAssertEqual(DismissIntentStore(defaults: defaults).load(trustedDeviceIDs: [samsung]), [])
        XCTAssertNil(defaults.string(forKey: "settings.notifications.samsung.dismissIntents"))
    }
}
