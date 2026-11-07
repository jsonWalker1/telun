import XCTest
@testable import BridgeyMac

/// Security v2 review F12–F14: the pairing handshake runs once per session and can never re-key or
/// end a connected session.
final class HandshakeGateTests: XCTestCase {
    private func verdict(
        _ kind: String,
        phase: PeerSessionPhase?,
        initiatedLocally: Bool = false,
        hasPairingKey: Bool = false,
        remoteConfirmed: Bool = false,
        sessionMatches: Bool = true
    ) -> HandshakeGate.Verdict {
        HandshakeGate.verdict(kind: kind, phase: phase, initiatedLocally: initiatedLocally, hasPairingKey: hasPairingKey,
                              remoteConfirmed: remoteConfirmed, sessionMatches: sessionMatches)
    }

    func testOfferAcceptedOnlyOnFreshIncomingSession() {
        XCTAssertEqual(verdict("pairing.offer", phase: nil), .accept)
        XCTAssertEqual(verdict("pairing.offer", phase: nil, initiatedLocally: true), .reject)
    }

    func testOfferOnIdentifiedOrConnectedSessionIsRejected() {
        // F12: an injected offer must not replace the key of an authenticated session.
        for phase in [PeerSessionPhase.connecting, .verifying, .connected] {
            XCTAssertEqual(verdict("pairing.offer", phase: phase, hasPairingKey: true, remoteConfirmed: true), .reject)
        }
    }

    func testAnswerAcceptedOnlyOnceOnOwnDial() {
        XCTAssertEqual(verdict("pairing.answer", phase: nil, initiatedLocally: true), .accept)
        XCTAssertEqual(verdict("pairing.answer", phase: nil, initiatedLocally: false), .reject)
        XCTAssertEqual(verdict("pairing.answer", phase: nil, initiatedLocally: true, sessionMatches: false), .reject)
        XCTAssertEqual(verdict("pairing.answer", phase: nil, initiatedLocally: true, hasPairingKey: true), .reject)
        XCTAssertEqual(verdict("pairing.answer", phase: .connected, initiatedLocally: true, hasPairingKey: true), .reject)
    }

    func testConfirmBeforeKeyExchangeIsRejected() {
        // F13: a confirm before the answer must not reach the (missing) pairing key.
        XCTAssertEqual(verdict("pairing.confirm", phase: nil, initiatedLocally: true), .reject)
        XCTAssertEqual(verdict("pairing.confirm", phase: .connecting, hasPairingKey: false), .reject)
    }

    func testConfirmAcceptedWhileHandshaking() {
        XCTAssertEqual(verdict("pairing.confirm", phase: .connecting, hasPairingKey: true), .accept)
        XCTAssertEqual(verdict("pairing.confirm", phase: .verifying, hasPairingKey: true), .accept)
        XCTAssertEqual(verdict("pairing.confirm", phase: .verifying, hasPairingKey: true, sessionMatches: false), .reject)
    }

    func testDuplicateOrLateConfirmIsIgnored() {
        XCTAssertEqual(verdict("pairing.confirm", phase: .verifying, hasPairingKey: true, remoteConfirmed: true), .ignore)
        XCTAssertEqual(verdict("pairing.confirm", phase: .connected, hasPairingKey: true, remoteConfirmed: true), .ignore)
    }

    func testCancelNeverEndsConnectedSession() {
        // F14: a plaintext cancel only ends a handshake in progress, and only for its own session id.
        XCTAssertEqual(verdict("pairing.cancel", phase: .connected), .ignore)
        XCTAssertEqual(verdict("pairing.cancel", phase: .verifying, sessionMatches: false), .ignore)
        XCTAssertEqual(verdict("pairing.cancel", phase: .verifying), .accept)
        XCTAssertEqual(verdict("pairing.cancel", phase: nil), .accept)
    }

    func testRemainingMatrixEdges() {
        XCTAssertEqual(verdict("pairing.offer", phase: nil, hasPairingKey: true), .reject)
        XCTAssertEqual(verdict("pairing.confirm", phase: .connecting, hasPairingKey: true, sessionMatches: false), .reject)
        XCTAssertEqual(verdict("pairing.confirm", phase: .verifying, hasPairingKey: true, remoteConfirmed: true, sessionMatches: false), .ignore)
        // A trusted reconnect stays in .connecting; the other side may still cancel it.
        XCTAssertEqual(verdict("pairing.cancel", phase: .connecting), .accept)
    }

    func testMalformedOfferOrAnswerIsAViolation() {
        // A pending socket must not get a second offer after a malformed first one, and an empty
        // deviceId must never reach identify().
        for kind in ["pairing.offer", "pairing.answer"] {
            XCTAssertTrue(HandshakeGate.hasRequiredFields(kind: kind, deviceId: "peer", publicKey: "key"))
            XCTAssertFalse(HandshakeGate.hasRequiredFields(kind: kind, deviceId: nil, publicKey: "key"))
            XCTAssertFalse(HandshakeGate.hasRequiredFields(kind: kind, deviceId: "", publicKey: "key"))
            XCTAssertFalse(HandshakeGate.hasRequiredFields(kind: kind, deviceId: "peer", publicKey: nil))
            XCTAssertFalse(HandshakeGate.hasRequiredFields(kind: kind, deviceId: "peer", publicKey: ""))
        }
        XCTAssertTrue(HandshakeGate.hasRequiredFields(kind: "pairing.confirm", deviceId: nil, publicKey: nil))
    }

    func testOtherKindsAreNotGated() {
        XCTAssertEqual(verdict("clipboard.update", phase: .connected), .accept)
    }
}
