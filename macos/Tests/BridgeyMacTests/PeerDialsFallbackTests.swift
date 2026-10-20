import XCTest
@testable import BridgeyMac

/// PEER_DIALS FALLBACK: the Mac (higher deviceId) normally never dials from discovery; when the
/// phone does not connect within the grace, the Mac dials once. These are pure state tests - they do
/// not prove the hardware restart scenario.
final class PeerDialsFallbackTests: XCTestCase {
    private final class FakeSession {}

    private let mac = "ff185f1a-0000-4000-8000-000000000000"
    private let phone = "25b15cab-0000-4000-8000-000000000000"

    private func presence(_ hosts: String...) -> PeerPresence {
        PeerPresence(deviceID: phone, name: "Phone", platform: "android", deviceType: "phone", protocolVersion: 1,
                     endpoints: hosts.map { PeerEndpoint(serviceName: "Bridgey-25b15cab", host: $0, port: 42_458) })
    }

    /// What firePeerDialsFallback checks at fire time: dial only when peer_dials is the ONLY reason.
    private func reason(trusted: Bool = true, state: PeerConnectionState = .offline, busy: Bool = false,
                        backoff: Bool = false, discovered: PeerPresence? = nil) -> String? {
        reconnectSkipReason(localDeviceID: mac, peerID: phone, trusted: trusted, state: state, sessionBusy: busy,
                            backoffPending: backoff, presence: discovered)
    }

    private final class ManualScheduler {
        var pending: [(TimeInterval, () -> Void)] = []
        func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) { pending.append((delay, work)) }
        func fireAll() { let jobs = pending; pending = []; jobs.forEach { $0.1() } }
    }

    func testOrdinaryPeerDialsPolicyIsUnchangedTheMacStillDoesNotDialFromDiscovery() {
        let targets = ReconnectPlanner.discoveryDialTargets(localDeviceID: mac, trustedDeviceIDs: [phone],
                                                           presence: [phone: presence("Android_X.local.")], isBusy: { _ in false })
        XCTAssertTrue(targets.isEmpty)
        XCTAssertEqual(reason(discovered: presence("Android_X.local.")), "peer_dials")
    }

    func testADiscoveredTrustedPeerWithoutSessionArmsOneTimerThatFiresOnceAfterTheGrace() {
        let scheduler = ManualScheduler()
        let fallback = PeerDialsFallback(grace: 35, schedule: scheduler.schedule)
        var fired: [String] = []
        XCTAssertEqual(fallback.arm([phone]) { fired.append($0) }, [phone])
        XCTAssertEqual(scheduler.pending.map(\.0), [35])
        XCTAssertTrue(fired.isEmpty, "nothing is dialled before the grace")
        scheduler.fireAll()
        XCTAssertEqual(fired, [phone])
        XCTAssertFalse(fallback.isPending(phone))
    }

    func testRepeatedDiscoveryWhileATimerIsPendingNeverArmsAnother() {
        let scheduler = ManualScheduler()
        let fallback = PeerDialsFallback(grace: 35, schedule: scheduler.schedule)
        for _ in 0..<50 { fallback.arm([phone]) { _ in } }
        XCTAssertEqual(scheduler.pending.count, 1)
    }

    func testTheGraceIsTheNormalDialersLongestBackoffPlusItsDiscoveryResolve() {
        XCTAssertEqual(peerDialsFallbackGrace, 35)
        XCTAssertGreaterThan(peerDialsFallbackGrace, reconnectDelay(attempt: 100))
    }

    func testAtFireTimeOnlyAPeerStillWaitingForItsDialerIsDialled() {
        let discovered = presence("Android_X.local.")
        XCTAssertEqual(reason(discovered: discovered), "peer_dials") // dial
        XCTAssertEqual(reason(state: .connected, busy: true, discovered: discovered), "connected") // connected just before the dial
        XCTAssertEqual(reason(state: .connecting, busy: true, discovered: discovered), "handshake_in_progress") // handshake
        XCTAssertEqual(reason(busy: true, discovered: discovered), "handshake_in_progress") // an attempt in flight (pending dial)
        XCTAssertEqual(reason(backoff: true, discovered: discovered), "backoff_pending") // the existing backoff already retries
        XCTAssertEqual(reason(discovered: nil), "not_discovered") // the peer disappeared
        XCTAssertEqual(reason(trusted: false, discovered: discovered), "not_trusted") // forgotten meanwhile
        XCTAssertEqual(reason(discovered: presence()), "no_endpoints")
    }

    /// The Mac's fallback dial and the phone's own dial at the same time: one session on both sides.
    func testSimultaneousFallbackDialAndPhoneDialConvergeOnOneSession() {
        // While both are handshaking the phone's dial (lower id) wins on both sides, in either order.
        for phoneFirst in [true, false] {
            let onMac = PeerSessionManager<FakeSession>(localDeviceID: mac)
            let fallbackDial = FakeSession()
            let phoneDial = FakeSession()
            onMac.addPending(fallbackDial, initiatedLocally: true, expectedDeviceID: phone)
            onMac.addPending(phoneDial, initiatedLocally: false, expectedDeviceID: nil)
            if phoneFirst {
                XCTAssertEqual(onMac.identify(phoneDial, as: phone).result, .identified)
                XCTAssertEqual(onMac.identify(fallbackDial, as: phone).result, .rejectedDuplicate)
            } else {
                XCTAssertEqual(onMac.identify(fallbackDial, as: phone).result, .identified)
                let second = onMac.identify(phoneDial, as: phone)
                XCTAssertEqual(second.result, .identified)
                XCTAssertTrue(second.displaced === fallbackDial)
            }
            XCTAssertTrue(onMac.session(for: phone) === phoneDial)
        }
        // A fallback session already authenticated keeps winning: the late phone dial is rejected.
        let onMac = PeerSessionManager<FakeSession>(localDeviceID: mac)
        let fallbackDial = FakeSession()
        onMac.addPending(fallbackDial, initiatedLocally: true, expectedDeviceID: phone)
        XCTAssertEqual(onMac.identify(fallbackDial, as: phone).result, .identified)
        XCTAssertTrue(onMac.markConnected(fallbackDial))
        let lateDial = FakeSession()
        onMac.addPending(lateDial, initiatedLocally: false, expectedDeviceID: nil)
        XCTAssertEqual(onMac.identify(lateDial, as: phone).result, .rejectedDuplicate)
        XCTAssertTrue(onMac.connectedSession(for: phone) === fallbackDial)
    }

    func testAFailedFallbackDialContinuesThroughTheExistingBackoffNotANewScheduler() {
        // A failed pending dial reports its expected deviceId, which is what endSession hands to
        // scheduleReconnect (the existing per-device backoff, capped at 30 s).
        let onMac = PeerSessionManager<FakeSession>(localDeviceID: mac)
        let fallbackDial = FakeSession()
        onMac.addPending(fallbackDial, initiatedLocally: true, expectedDeviceID: phone)
        XCTAssertEqual(onMac.remove(fallbackDial), phone)
        XCTAssertEqual(reconnectDelay(attempt: 100), 30)
    }
}
