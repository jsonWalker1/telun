import Foundation

/// Which TCP pairing message a session may still accept (Security v2 review F12–F14).
///
/// The handshake runs once per session: an offer only on a fresh incoming socket, an answer only on
/// our own dial, a confirm only while connecting/verifying. Anything else must never re-key or
/// re-authenticate a session — an injected `pairing.offer` on a connected session used to replace
/// its key with one the injector knows, without any signature check.
enum HandshakeGate {
    enum Verdict: Equatable {
        /// Process the message.
        case accept
        /// Drop it silently (a late duplicate a legitimate peer may send).
        case ignore
        /// Protocol violation: close the session.
        case reject
    }

    /// `phase == nil` means the session has not announced a deviceId yet (still pending).
    static func verdict(
        kind: String,
        phase: PeerSessionPhase?,
        initiatedLocally: Bool,
        hasPairingKey: Bool,
        remoteConfirmed: Bool,
        sessionMatches: Bool
    ) -> Verdict {
        switch kind {
        case "pairing.offer":
            return phase == nil && !initiatedLocally && !hasPairingKey ? .accept : .reject
        case "pairing.answer":
            return phase == nil && initiatedLocally && !hasPairingKey && sessionMatches ? .accept : .reject
        case "pairing.confirm":
            if phase == .connected || remoteConfirmed { return .ignore }
            return phase != nil && hasPairingKey && sessionMatches ? .accept : .reject
        case "pairing.cancel":
            return sessionMatches && phase != .connected ? .accept : .ignore
        default:
            return .accept
        }
    }
}
