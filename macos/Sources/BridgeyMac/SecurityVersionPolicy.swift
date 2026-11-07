import Foundation

// SECURITY VERSION POLICY (Security v2 §7 + review notes) - pure decisions, not wired yet: there is no
// v2 handshake to negotiate. Rules:
// - Unauthenticated hints (mDNS TXT, BLE adverts) never decide anything, so they are not an input.
// - A peer's security capability is stored only from an authenticated session, and its minimum
//   version never decreases (HSTS-like): once a peer proved v2, v1 is refused for it.
// - The selected version must be the highest common one of both signed lists; a lower selection is
//   a downgrade and fails the handshake.
// Byte-identical port: android/.../SecurityVersionPolicy.kt.

enum SecurityVersionPolicy {
    enum Plan: Equatable {
        /// Only a v2 handshake; a failure is never retried as v1.
        case v2Only
        /// v2 first; v1 only after v2 failed, and only for a peer never proven to support v2.
        case v2ThenV1Fallback
        /// This build has no v2.
        case v1Only
        /// No version both sides may use (e.g. this build is older than the peer's proven minimum).
        case refuse
    }

    /// Which handshake to start with a device. `peerMinVersion` is the stored minimum of a trusted
    /// device (nil = never recorded); `trusted == false` means a first pairing.
    static func plan(localSupported: Set<Int>, trusted: Bool, peerMinVersion: Int?, allowV1FirstPairing: Bool) -> Plan {
        guard let localMax = localSupported.max() else { return .refuse }
        if let minimum = peerMinVersion, minimum > localMax { return .refuse }
        guard localSupported.contains(2) else { return localSupported.contains(1) ? .v1Only : .refuse }
        if !trusted { return allowV1FirstPairing && localSupported.contains(1) ? .v2ThenV1Fallback : .v2Only }
        if (peerMinVersion ?? 1) >= 2 || !localSupported.contains(1) { return .v2Only }
        return .v2ThenV1Fallback
    }

    /// The highest version in both lists, or nil (unknown versions are ignored, none in common = refuse).
    static func select(localSupported: Set<Int>, peerSupported: Set<Int>) -> Int? {
        localSupported.intersection(peerSupported).max()
    }

    /// Whether a selection made by the peer is the one both signed lists require. A lower selection
    /// is a downgrade attempt.
    static func verifySelection(_ selected: Int, localSupported: Set<Int>, peerSupported: Set<Int>) -> Bool {
        selected == select(localSupported: localSupported, peerSupported: peerSupported)
    }

    /// The minimum version to store for a trusted device after a session. Only an authenticated
    /// session counts; the value never decreases. `peerSupportsV2` is the peer's own encrypted claim
    /// made inside that authenticated session (review note: record it at once, even over v1).
    static func updatedMinVersion(current: Int?, authenticated: Bool, negotiated: Int, peerSupportsV2: Bool) -> Int? {
        guard authenticated else { return current }
        let proven = max(negotiated, peerSupportsV2 ? 2 : 1)
        return max(current ?? proven, proven)
    }
}
