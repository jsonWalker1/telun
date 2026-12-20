package dev.bridgey.android

/**
 * THE ONE RULE that decides between two connections to the same device (twin of ConnectionArbitration.swift). PeerSessionManager.identify and TlsConnectionRegistry both
 * call it, so there is no second arbitration authority. The preferred initiator is the lower deviceId, on both sides. `established` means the connection has finished authenticating.
 *  - PeerSessionManager asks at identification, when the candidate is NOT established yet: an established existing connection always wins (unchanged behaviour).
 *  - TLS asks at registration, when BOTH are established: the existing connection does not win by being first, because each side may have finished a different one first; the
 *    connection initiated by the preferred initiator wins on both sides, so they converge.
 *  - Ids are compared as CANONICAL UUIDs (lowercase, see [DeviceIds]) so the preferred initiator and the initiator comparison are the same on both ends whatever the casing on the
 *    wire (C2.8, F4). An id that is not a UUID has no canonical form (none since TLS step 5); the TLS registry rejects such ids before it asks.
 *  - NO local timing decides here (C2.8, F4): a "silent winner is suspect" rule evaluated by one side only would let one end replace a winner that the other still keeps, and both
 *    would close their candidate. A half-open winner is freed by its own close (transport or an authenticated keepalive, C3); see phase-c-plan 17.6 for the missing protocol input.
 *  - Two connections initiated by the SAME side (C2.7, K13): the tie is broken by the connection id (SHA-256 of the TLS exporter, identical on both ends of one connection,
 *    different for two connections): the LOWER id wins on both sides, so they converge. PeerSessionManager passes no connection ids (null): the existing one stays, as before.
 */
internal object ConnectionArbitration {
    class Side(val initiatedLocally: Boolean, val established: Boolean, val connectionId: ByteArray? = null)

    /** True when the candidate replaces the existing connection (the existing one must be closed, exactly once, by the caller). */
    fun candidateReplaces(localDeviceId: String, remoteDeviceId: String, existing: Side, candidate: Side): Boolean {
        if (existing.established && !candidate.established) return false
        val local = DeviceIds.canonical(localDeviceId) ?: localDeviceId
        val remote = DeviceIds.canonical(remoteDeviceId) ?: remoteDeviceId
        val preferredInitiator = minOf(local, remote)
        fun initiator(side: Side) = if (side.initiatedLocally) local else remote
        if (initiator(candidate) == initiator(existing)) {
            val candidateId = candidate.connectionId ?: return false
            val existingId = existing.connectionId ?: return false
            return compareUnsigned(candidateId, existingId) < 0
        }
        return initiator(candidate) == preferredInitiator
    }

    private fun compareUnsigned(a: ByteArray, b: ByteArray): Int {
        for (i in 0 until minOf(a.size, b.size)) { val d = (a[i].toInt() and 0xff) - (b[i].toInt() and 0xff); if (d != 0) return d }
        return a.size - b.size
    }
}
