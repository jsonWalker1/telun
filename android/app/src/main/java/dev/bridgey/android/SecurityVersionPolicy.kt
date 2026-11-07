package dev.bridgey.android

// SECURITY VERSION POLICY (Security v2 §7 + review notes) - pure decisions, not wired yet: there is no
// v2 handshake to negotiate. Rules:
// - Unauthenticated hints (mDNS TXT, BLE adverts) never decide anything, so they are not an input.
// - A peer's security capability is stored only from an authenticated session, and its minimum
//   version never decreases (HSTS-like): once a peer proved v2, v1 is refused for it.
// - The selected version must be the highest common one of both signed lists; a lower selection is
//   a downgrade and fails the handshake.
// Port of macos/.../SecurityVersionPolicy.swift.

internal object SecurityVersionPolicy {
    enum class Plan {
        /** Only a v2 handshake; a failure is never retried as v1. */
        V2_ONLY,
        /** v2 first; v1 only after v2 failed, and only for a peer never proven to support v2. */
        V2_THEN_V1_FALLBACK,
        /** This build has no v2. */
        V1_ONLY,
        /** No version both sides may use (e.g. this build is older than the peer's proven minimum). */
        REFUSE,
    }

    /**
     * Which handshake to start with a device. [peerMinVersion] is the stored minimum of a trusted
     * device (null = never recorded); `trusted == false` means a first pairing.
     */
    fun plan(localSupported: Set<Int>, trusted: Boolean, peerMinVersion: Int?, allowV1FirstPairing: Boolean): Plan {
        val localMax = localSupported.maxOrNull() ?: return Plan.REFUSE
        if (peerMinVersion != null && peerMinVersion > localMax) return Plan.REFUSE
        if (2 !in localSupported) return if (1 in localSupported) Plan.V1_ONLY else Plan.REFUSE
        if (!trusted) return if (allowV1FirstPairing && 1 in localSupported) Plan.V2_THEN_V1_FALLBACK else Plan.V2_ONLY
        if ((peerMinVersion ?: 1) >= 2 || 1 !in localSupported) return Plan.V2_ONLY
        return Plan.V2_THEN_V1_FALLBACK
    }

    /** The highest version in both lists, or null (unknown versions are ignored, none in common = refuse). */
    fun select(localSupported: Set<Int>, peerSupported: Set<Int>): Int? = localSupported.intersect(peerSupported).maxOrNull()

    /** Whether a selection made by the peer is the one both signed lists require. A lower selection is a downgrade attempt. */
    fun verifySelection(selected: Int, localSupported: Set<Int>, peerSupported: Set<Int>): Boolean =
        selected == select(localSupported, peerSupported)

    /**
     * The minimum version to store for a trusted device after a session. Only an authenticated
     * session counts; the value never decreases. [peerSupportsV2] is the peer's own encrypted claim
     * made inside that authenticated session (review note: record it at once, even over v1).
     */
    fun updatedMinVersion(current: Int?, authenticated: Boolean, negotiated: Int, peerSupportsV2: Boolean): Int? {
        if (!authenticated) return current
        val proven = maxOf(negotiated, if (peerSupportsV2) 2 else 1)
        return maxOf(current ?: proven, proven)
    }
}
