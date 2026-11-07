import XCTest
@testable import BridgeyMac

/// Security v2 §7: version negotiation and downgrade resistance (pure policy, not wired yet).
final class SecurityVersionPolicyTests: XCTestCase {
    private typealias P = SecurityVersionPolicy
    private let both: Set<Int> = [1, 2]

    func testTodaysBuildStaysOnV1() {
        XCTAssertEqual(P.plan(localSupported: [1], trusted: true, peerMinVersion: nil, allowV1FirstPairing: true), .v1Only)
        XCTAssertEqual(P.plan(localSupported: [1], trusted: false, peerMinVersion: nil, allowV1FirstPairing: true), .v1Only)
    }

    func testExistingTrustedPeerTriesV2FirstAndKeepsItsPin() {
        // v1 -> v2: a peer trusted under v1 (no recorded minimum) may still fall back during the window.
        XCTAssertEqual(P.plan(localSupported: both, trusted: true, peerMinVersion: nil, allowV1FirstPairing: false), .v2ThenV1Fallback)
        XCTAssertEqual(P.plan(localSupported: both, trusted: true, peerMinVersion: 1, allowV1FirstPairing: false), .v2ThenV1Fallback)
    }

    func testPeerThatProvedV2IsNeverDowngraded() {
        // v2 -> v1 downgrade attempt: once recorded, v1 is never planned for that peer again.
        XCTAssertEqual(P.plan(localSupported: both, trusted: true, peerMinVersion: 2, allowV1FirstPairing: true), .v2Only)
        // A rolled-back build cannot satisfy the recorded minimum: refuse, never quietly run v1.
        XCTAssertEqual(P.plan(localSupported: [1], trusted: true, peerMinVersion: 2, allowV1FirstPairing: true), .refuse)
    }

    func testFirstPairingFallsBackToV1OnlyWhenExplicitlyAllowed() {
        XCTAssertEqual(P.plan(localSupported: both, trusted: false, peerMinVersion: nil, allowV1FirstPairing: false), .v2Only)
        XCTAssertEqual(P.plan(localSupported: both, trusted: false, peerMinVersion: nil, allowV1FirstPairing: true), .v2ThenV1Fallback)
        XCTAssertEqual(P.plan(localSupported: [2], trusted: true, peerMinVersion: nil, allowV1FirstPairing: true), .v2Only)
        XCTAssertEqual(P.plan(localSupported: [], trusted: true, peerMinVersion: nil, allowV1FirstPairing: true), .refuse)
    }

    func testSelectionIsTheHighestCommonVersionAndUnknownVersionsAreIgnored() {
        XCTAssertEqual(P.select(localSupported: both, peerSupported: [1, 2]), 2)
        XCTAssertEqual(P.select(localSupported: both, peerSupported: [1]), 1)
        XCTAssertEqual(P.select(localSupported: both, peerSupported: [2, 3, 99]), 2)
        XCTAssertNil(P.select(localSupported: both, peerSupported: [3, 7]), "unknown versions only: refuse")
        XCTAssertNil(P.select(localSupported: both, peerSupported: []))
    }

    func testForgedLowerSelectionIsADowngrade() {
        // Malicious version stripping: both signed lists contain 2, a selection of 1 fails.
        XCTAssertFalse(P.verifySelection(1, localSupported: both, peerSupported: both))
        XCTAssertTrue(P.verifySelection(2, localSupported: both, peerSupported: both))
        XCTAssertTrue(P.verifySelection(1, localSupported: both, peerSupported: [1]))
        XCTAssertFalse(P.verifySelection(3, localSupported: both, peerSupported: [1, 2, 3]))
    }

    func testOnlyAnAuthenticatedSessionRecordsCapabilityAndTheMinimumNeverDecreases() {
        // Unauthenticated claims change nothing.
        XCTAssertNil(P.updatedMinVersion(current: nil, authenticated: false, negotiated: 2, peerSupportsV2: true))
        XCTAssertEqual(P.updatedMinVersion(current: 2, authenticated: false, negotiated: 1, peerSupportsV2: false), 2)
        // An authenticated v1 session with the peer's encrypted "I support v2" records 2 at once.
        XCTAssertEqual(P.updatedMinVersion(current: nil, authenticated: true, negotiated: 1, peerSupportsV2: true), 2)
        XCTAssertEqual(P.updatedMinVersion(current: nil, authenticated: true, negotiated: 1, peerSupportsV2: false), 1)
        XCTAssertEqual(P.updatedMinVersion(current: 1, authenticated: true, negotiated: 2, peerSupportsV2: false), 2)
        // Never decreases.
        XCTAssertEqual(P.updatedMinVersion(current: 2, authenticated: true, negotiated: 1, peerSupportsV2: false), 2)
    }
}
