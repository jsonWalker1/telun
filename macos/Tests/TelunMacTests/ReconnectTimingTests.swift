import XCTest
@testable import TelunMac

final class ReconnectTimingTests: XCTestCase {
    /// Audit C-10 (source pin; NWListener failure needs the network): a failed listener is replaced after the backoff while the
    /// transport runs, and stop() ends that.
    func testAFailedListenerIsReplacedWhileTheTransportRuns() throws {
        let source = try String(contentsOf: XCTUnwrap(AppSources.file(named: "TlsControlTransport.swift")), encoding: .utf8)
        XCTAssertTrue(source.contains("self.listenerFailed(String(describing: error))"))
        XCTAssertTrue(source.contains("guard let self, self.running, self.listener == nil else { return }"))
        XCTAssertTrue(source.contains("let delay = reconnectDelay(attempt: listenerRestarts)"))
        XCTAssertFalse(source.contains(#"DispatchQueue.main.async { self?.record("listener_down""#))
    }

    /// Audit C-11 / C-12 (source pin; NetService needs mDNS): a late resolve of a removed or replaced service is dropped, a removed
    /// service's resolve is stopped, and a failed browse, resolve or publish is tried again.
    func testBonjourDropsLateResolvesAndRecoversFromFailures() throws {
        let source = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Discovery.swift")), encoding: .utf8)
        XCTAssertTrue(source.contains("guard isRunning, services[service.name] === service, service.name != ownServiceName else { return }"))
        XCTAssertTrue(source.contains("services.removeValue(forKey: service.name)?.stop()"))
        XCTAssertTrue(source.contains("self.browser.searchForServices(ofType: Self.serviceType, inDomain: \"local.\")"))
        XCTAssertTrue(source.contains("resolveRetried.insert(sender.name).inserted"))
        XCTAssertTrue(source.contains("didNotPublish"))
    }

    /// Review S-1: a new endpoint replaces a pending retry at most once per 30 s per device; a burst of wake and network events is
    /// handled once (QA RR1).
    func testANewEndpointSkipsTheBackoffAtMostOncePerWindow() throws {
        let t = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(newEndpointBypassAllowed(lastBypassAt: nil, now: t))
        XCTAssertFalse(newEndpointBypassAllowed(lastBypassAt: t, now: t.addingTimeInterval(29.9)))
        XCTAssertTrue(newEndpointBypassAllowed(lastBypassAt: t, now: t.addingTimeInterval(30)))
        let source = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Pairing.swift")), encoding: .utf8)
        XCTAssertTrue(source.contains("registry.presence.mapValues { Set($0.endpoints.map(\\.host)) }"))
        XCTAssertTrue(source.contains("guard first else { return }"))
        XCTAssertTrue(source.contains("dialledHosts[id] == nil {"))
    }

    /// Hardware 2026-12-26 (C-17 follow-up, source pin; needs the network): joining the phone's hotspot ends a dial still aimed at
    /// the old hostname instead of waiting out its 15 s deadline, and only an unauthenticated dial is ended.
    func testJoiningTheHotspotEndsADialToTheOldAddress() throws {
        let pairing = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Pairing.swift")), encoding: .utf8)
        XCTAssertTrue(pairing.contains("inFlight != reconnectTargets(deviceID).first?.host"))
        // Review L-1: at most once per 5 s per device.
        let t = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(abandonDialAllowed(lastAbandonAt: nil, now: t))
        XCTAssertFalse(abandonDialAllowed(lastAbandonAt: t, now: t.addingTimeInterval(4.9)))
        XCTAssertTrue(abandonDialAllowed(lastAbandonAt: t, now: t.addingTimeInterval(5)))
        let transport = try String(contentsOf: XCTUnwrap(AppSources.file(named: "TlsControlTransport.swift")), encoding: .utf8)
        XCTAssertTrue(transport.contains("state == .connecting || state == .authenticating else { return false }"))
        XCTAssertTrue(transport.contains("registry.attemptFailed(id, .localClose)"))
    }

    /// Hardware 2026-12-26: a dial `soon` after a network change takes the preferred candidate (the hotspot from its subnet),
    /// never the one the grown attempt count rotates to.
    func testASoonDialTakesThePreferredCandidate() throws {
        let pairing = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Pairing.swift")), encoding: .utf8)
        XCTAssertTrue(pairing.contains("let index = soon ? 0 : attempt"))
        XCTAssertTrue(pairing.contains("current[index % current.count]"))
        XCTAssertEqual(reconnectCandidates(discovered: [], last: (host: "phone-old.local", port: 42458), announced: ["10.211.63.10"],
                                           localIPv4: ["10.211.63.131"], port: 42458).first?.host, "10.211.63.10")
    }

    /// Audit C-26: connection logs name the kind of address and an id prefix, never an address, a hostname or a device name
    /// (NSLog is public in the unified log). C-23: quitting stops the listener, discovery and Bluetooth.
    func testConnectionLogsCarryNoAddressOrNameAndQuitCleansUp() throws {
        let pairing = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Pairing.swift")), encoding: .utf8)
        XCTAssertFalse(pairing.contains("%@:%d"))
        XCTAssertFalse(pairing.contains("attempting %@ peer=%@\", host, peerName"))
        XCTAssertFalse(pairing.contains("discovery match peer=%@\", name"))
        XCTAssertTrue(pairing.contains("self.tlsControl?.stop()\n                self.discovery?.stop()\n                self.bleCentral?.stop()"))
    }

    /// Audit C-20 / C-21: a dial that started nothing is retried with the backoff; the dial slot is keyed by the canonical id.
    func testADialThatStartedNothingIsRetriedAndSlotsAreCanonical() throws {
        XCTAssertEqual(TlsControlTransport.slot("89AA4FFF-0000-4000-8000-000000000000"), "89aa4fff-0000-4000-8000-000000000000")
        XCTAssertEqual(TlsControlTransport.slot("not-a-uuid"), "not-a-uuid")
        let pairing = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Pairing.swift")), encoding: .utf8)
        XCTAssertTrue(pairing.contains("} else if !tlsControl.isDialing(expectedDeviceID) {"))
        let transport = try String(contentsOf: XCTUnwrap(AppSources.file(named: "TlsControlTransport.swift")), encoding: .utf8)
        XCTAssertFalse(transport.contains("dialing.insert(deviceID)"))
        XCTAssertFalse(transport.contains("dialing.remove(expectedPeer)"))
    }

    /// Audit C-27 (source pin; the session flow needs a peer): the user's Disconnect pauses automatic dials on both sides until a
    /// new session or the user's own Connect; the peer is told with `link.pause`.
    func testDisconnectPausesAutomaticDialsUntilTheUserConnects() throws {
        let pairing = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Pairing.swift")), encoding: .utf8)
        XCTAssertTrue(pairing.contains("current.send(PairingMessage(kind: \"link.pause\", sessionId: current.id))"))
        XCTAssertTrue(pairing.contains("if trigger == .user { pausedDeviceIDs.remove(expectedDeviceID) }"))
        XCTAssertTrue(pairing.contains("guard !pausedDeviceIDs.contains(deviceID) else { return } // C-27"))
        XCTAssertTrue(pairing.contains("pausedDeviceIDs.remove(id) // C-27: connected again"))
        XCTAssertTrue(pairing.contains("case \"link.pause\":"))
    }

    /// TLN-0037: a phone that turns Telun off says so (`link.pause` status "off"): shown, not paused, cleared by a new session.
    func testAPhoneTurningTelunOffIsShownNotPaused() throws {
        let pairing = try String(contentsOf: XCTUnwrap(AppSources.file(named: "Pairing.swift")), encoding: .utf8)
        XCTAssertTrue(pairing.contains("if message.status == \"off\" { phoneTurnedOff(id) } else { pauseDevice(id, by: \"peer\") }"))
        XCTAssertTrue(pairing.contains("turnedOffDeviceIDs.remove(id) // TLN-0037"))
    }

    /// Audit C-06: only an address discovery did not report before counts as new; a lost one or the same one does not.
    func testOnlyANewlyDiscoveredEndpointIsNew() {
        let before = ["a": Set(["old.local:42458"]), "b": Set(["10.0.0.5:42458"])]
        let now = ["a": Set(["old.local:42458", "new.local:42458"]), "b": Set(["10.0.0.5:42458"]), "c": Set(["10.0.0.9:42458"])]
        XCTAssertEqual(newlyDiscoveredEndpoints(previous: before, current: now), ["a": ["new.local:42458"], "c": ["10.0.0.9:42458"]])
        XCTAssertEqual(newlyDiscoveredEndpoints(previous: now, current: before), [:])
        XCTAssertEqual(newlyDiscoveredEndpoints(previous: now, current: now), [:])
    }

    /// Audit C-07: a session that did not answer after a wake or a network change is redialled like a heartbeat timeout.
    func testASessionThatDidNotAnswerAfterANetworkChangeIsRetried() {
        XCTAssertTrue(shouldRetryEndedSession(end: .of(TlsEnd.localClose), closeReason: .networkLost))
        XCTAssertFalse(shouldRetryEndedSession(end: .of(TlsEnd.localClose), closeReason: nil))
        let asked = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(sessionProbeFailed(askedAt: asked, lastReceivedAt: Date(timeIntervalSince1970: 99)))
        XCTAssertFalse(sessionProbeFailed(askedAt: asked, lastReceivedAt: Date(timeIntervalSince1970: 100.2)))
        XCTAssertLessThan(sessionProbeTimeout, 30)
    }

    /// Audit 2026-12-26 C-03 (source pin; the limits themselves are LimiterTests): every accepted connection is admitted before TLS,
    /// its ticket is released at the attempt's end or registration, and the deadline covers accepted connections as well as dials.
    func testTheListenerAdmitsBeforeTlsAndEveryAttemptHasTheDeadline() throws {
        let source = try String(contentsOf: XCTUnwrap(AppSources.file(named: "TlsControlTransport.swift")), encoding: .utf8)
        XCTAssertTrue(source.contains("guard let ticket = admit(connection) else { return }"))
        XCTAssertTrue(source.contains("admission.admit"))
        XCTAssertEqual(source.components(separatedBy: "tickets.removeValue(forKey: ").count - 1, 2) // registered + attempt ended
        XCTAssertTrue(source.contains("asyncAfter(deadline: .now() + dialDeadline)"))
        XCTAssertFalse(source.contains("if initiatedLocally {\n            // No dial holds"))
    }

    func testTheBackoffDoublesAndStopsAtThirtySeconds() {
        XCTAssertEqual((0...6).map(reconnectDelay), [1, 2, 4, 8, 16, 30, 30])
        XCTAssertEqual(reconnectDelay(attempt: -3), 1)
        XCTAssertEqual(reconnectDelay(attempt: .max), 30)
    }

    func testAHeartbeatTimeoutIsRetriedButAPlainLocalCloseIsNot() {
        let local = TlsAttemptEnd.of(.localClose)
        XCTAssertTrue(shouldRetryEndedSession(end: local, closeReason: .heartbeat))
        XCTAssertFalse(shouldRetryEndedSession(end: local, closeReason: nil))
        XCTAssertTrue(shouldRetryEndedSession(end: TlsAttemptEnd.of(TlsEnd.peerClosed), closeReason: nil))
        XCTAssertFalse(shouldRetryEndedSession(end: TlsAttemptEnd.of(TlsEnd.revoked), closeReason: nil))
        XCTAssertGreaterThan(dialDeadline, 5) // longer than the TCP connect timeout
    }

    func testAnAnnouncedHotspotIsDialledOnlyFromItsOwnSubnet() {
        // With a discovered endpoint the hotspot is still in the rotation (its hostname can name an unreachable address).
        let found = reconnectCandidates(discovered: [("phone.local", 42458)], last: ("192.168.0.72", 42458), announced: ["10.211.63.10"],
                                        localIPv4: ["10.211.63.131"], port: 42458)
        XCTAssertEqual(found.map(\.host), ["10.211.63.10", "phone.local"]) // in its subnet the hotspot goes first
        let onHotspot = reconnectCandidates(discovered: [], last: ("192.168.0.72", 42458), announced: ["10.211.63.10"],
                                            localIPv4: ["10.211.63.131"], port: 42458)
        XCTAssertEqual(onHotspot.map(\.host), ["10.211.63.10", "192.168.0.72"])
        // A Mac on another network (a hotel) never dials the announced address (review F1).
        let elsewhere = reconnectCandidates(discovered: [], last: ("192.168.0.72", 42458), announced: ["10.211.63.10"],
                                            localIPv4: ["172.20.4.9"], port: 42458)
        XCTAssertEqual(elsewhere.map(\.host), ["192.168.0.72"])
        XCTAssertFalse(sameIPv4Subnet24("10.211.63.10", "10.211.63.10"))
    }

    func testARefusalAtTheHotspotIsNeverForgottenThereAndTheRotationGoesOn() {
        // From the hotspot: not counted, retried; the third permanent one drops it and the retry still goes on.
        XCTAssertEqual(hotspotAttemptVerdict(fromHotspot: true, authenticationFailed: true, failureClass: .permanent, refusalsBefore: 0),
                       HotspotAttemptVerdict(countAsRefused: false, refusals: 1, dropHotspot: false, retry: true))
        XCTAssertEqual(hotspotAttemptVerdict(fromHotspot: true, authenticationFailed: true, failureClass: .permanent, refusalsBefore: 2),
                       HotspotAttemptVerdict(countAsRefused: false, refusals: 3, dropHotspot: true, retry: true))
        // Elsewhere: a refusal counts (forgotten there) and a permanent failure is not retried.
        XCTAssertEqual(hotspotAttemptVerdict(fromHotspot: false, authenticationFailed: true, failureClass: .permanent, refusalsBefore: 2),
                       HotspotAttemptVerdict(countAsRefused: true, refusals: 2, dropHotspot: false, retry: false))
        XCTAssertTrue(hotspotAttemptVerdict(fromHotspot: false, authenticationFailed: false, failureClass: .transient, refusalsBefore: 0).retry)
    }

    func testAHotspotAnnouncementKeepsOnlyPrivateIPv4() {
        XCTAssertEqual(parseHotspotAnnouncement(Data(#"{"addresses":["10.211.63.10","8.8.8.8","x"]}"#.utf8)), ["10.211.63.10"])
        XCTAssertEqual(parseHotspotAnnouncement(Data(#"{"addresses":[]}"#.utf8)), [])
        XCTAssertNil(parseHotspotAnnouncement(Data(#"{"addresses":["10.0.0.1","10.0.0.2","10.0.0.3","10.0.0.4","10.0.0.5"]}"#.utf8)))
        XCTAssertNil(parseHotspotAnnouncement(Data("nope".utf8)))
        XCTAssertFalse(isPrivateIPv4("172.32.0.1"))
        XCTAssertFalse(isPrivateIPv4("10.0.0"))
        // Review S-1: only the canonical dotted quad passes, so the Mac dials exactly what it checked.
        XCTAssertEqual(parseHotspotAnnouncement(Data(#"{"addresses":["+10.0.0.5","010.0.0.5","10.0.0.05","10.0.0.5"]}"#.utf8)), ["10.0.0.5"])
        XCTAssertEqual(parseHotspotAnnouncement(Data(#"{"addresses":["10.0.0.5 ","１0.0.0.5"]}"#.utf8)), [])
        XCTAssertNil(ipv4Octets("10.0.0.0256"))
        XCTAssertEqual(ipv4Octets("0.10.100.255"), [0, 10, 100, 255])
        XCTAssertFalse(sameIPv4Subnet24("010.211.63.10", "10.211.63.131"))
    }

    /// Audit C-09: a peer that never answered a heartbeat expires after 90 s (as on Android), not never.
    func testHeartbeatsAreDueAfterThirtySecondsOrNinetyWithoutAnAnsweredOne() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertTrue(heartbeatExpired(supported: false, lastReceivedAt: .distantPast, now: now))
        XCTAssertFalse(heartbeatExpired(supported: false, lastReceivedAt: Date(timeIntervalSince1970: 10.001), now: now))
        XCTAssertTrue(heartbeatExpired(supported: false, lastReceivedAt: Date(timeIntervalSince1970: 10), now: now))
        XCTAssertFalse(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 80), now: now))
        XCTAssertTrue(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 70), now: now))
        XCTAssertTrue(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 69), now: now))
    }

    /// Audit 2026-12-26 C-01: the dial's own end decides (a failed dial never becomes a session since TLS step 5).
    func testOnlyAFailedOwnDialThatWillBeRetriedRefreshesTheServiceItDialled() {
        let endpoints = [(host: "phone-old.local", serviceName: "Telun A"), (host: "192.168.0.39", serviceName: "Telun B")]
        XCTAssertEqual(serviceToRefresh(after: .of(TlsEnd.transportFailed), willRetry: true, dialledHost: "phone-old.local", endpoints: endpoints), "Telun A")
        XCTAssertEqual(serviceToRefresh(after: .of(TlsEnd.peerClosed), willRetry: true, dialledHost: "192.168.0.39", endpoints: endpoints), "Telun B")
        XCTAssertNil(serviceToRefresh(after: .of(TlsEnd.transportFailed), willRetry: false, dialledHost: "phone-old.local", endpoints: endpoints))
        XCTAssertNil(serviceToRefresh(after: .of(TlsEnd.authenticationFailed), willRetry: true, dialledHost: "phone-old.local", endpoints: endpoints))
        XCTAssertNil(serviceToRefresh(after: .of(TlsEnd.noPin), willRetry: true, dialledHost: "phone-old.local", endpoints: endpoints))
        // The last endpoint or a hotspot address: no service advertises it, nothing to resolve.
        XCTAssertNil(serviceToRefresh(after: .of(TlsEnd.transportFailed), willRetry: true, dialledHost: "192.168.43.1", endpoints: endpoints))
        XCTAssertNil(serviceToRefresh(after: .of(TlsEnd.transportFailed), willRetry: true, dialledHost: nil, endpoints: endpoints))
    }

    func testTheFallbackGraceOutlastsTheNormalDialer() {
        XCTAssertEqual(peerDialsFallbackGrace, 35)
    }

    func testAPeerIsArmedOnceUntilItsTimerFires() {
        var timers: [() -> Void] = []
        var fired: [String] = []
        let fallback = PeerDialsFallback(grace: 1) { _, work in timers.append(work) }
        XCTAssertEqual(fallback.arm(["b", "a"], fire: { fired.append($0) }), ["a", "b"])
        XCTAssertEqual(fallback.arm(["a", "c"], fire: { fired.append($0) }), ["c"], "a is already waiting")
        XCTAssertTrue(fallback.isPending("a"))
        timers.forEach { $0() }
        XCTAssertEqual(fired.sorted(), ["a", "b", "c"])
        XCTAssertFalse(fallback.isPending("a"))
        XCTAssertEqual(fallback.arm(["a"], fire: { fired.append($0) }), ["a"], "it can be armed again after firing")
    }

    func testTheTimerUsesTheGrace() {
        var delays: [TimeInterval] = []
        _ = PeerDialsFallback(grace: 12) { delay, _ in delays.append(delay) }.arm(["x"], fire: { _ in })
        XCTAssertEqual(delays, [12])
    }
}
