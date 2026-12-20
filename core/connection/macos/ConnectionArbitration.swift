import Foundation

// THE ONE RULE that decides between two connections to the same device. PeerSessionManager.identify and TlsConnectionRegistry both call it, so there is no second
// arbitration authority. The Android twin is ConnectionArbitration.kt; the registry tests (both platforms) share one table of cases.
//
// The preferred initiator is the lower deviceId, on both sides. `established` means the connection has finished authenticating.
//  - PeerSessionManager asks at identification, when the candidate is NOT established yet: an established existing connection always wins (unchanged behaviour).
//  - TLS asks at registration, when BOTH are established: then the existing connection does not win by being first, because each side may have finished a different
//    one first; the connection initiated by the preferred initiator wins on both sides, so they converge.
//  - Ids are compared as CANONICAL UUIDs (lowercase, see DeviceIds) so the preferred initiator and the initiator comparison are the same on both ends whatever the casing on the
//    wire (C2.8, F4). An id that is not a UUID has no canonical form (none since TLS step 5); the TLS registry rejects such ids before it asks.
//  - NO local timing decides here (C2.8, F4): a "silent winner is suspect" rule evaluated by one side only would let one end replace a winner that the other still keeps, and both
//    would close their candidate. A half-open winner is freed by its own close (transport or an authenticated keepalive, C3); see phase-c-plan 17.6 for the missing protocol input.
//  - Two connections initiated by the SAME side (C2.7, K13): the tie is broken by the connection id (SHA-256 of the TLS exporter, identical on both ends of one connection,
//    different for two connections): the LOWER id wins on both sides, so they converge. PeerSessionManager passes no connection ids (nil): the existing one stays, as before.
enum ConnectionArbitration {
    struct Side: Equatable {
        let initiatedLocally: Bool
        let established: Bool
        var connectionID: Data? = nil
    }

    /// True when the candidate replaces the existing connection (the existing one must be closed, exactly once, by the caller).
    static func candidateReplaces(localDeviceID: String, remoteDeviceID: String, existing: Side, candidate: Side) -> Bool {
        if existing.established && !candidate.established { return false }
        let local = DeviceIds.canonical(localDeviceID) ?? localDeviceID, remote = DeviceIds.canonical(remoteDeviceID) ?? remoteDeviceID
        let preferredInitiator = min(local, remote)
        func initiator(_ side: Side) -> String { side.initiatedLocally ? local : remote }
        if initiator(candidate) == initiator(existing) {
            guard let candidateID = candidate.connectionID, let existingID = existing.connectionID else { return false }
            return candidateID.lexicographicallyPrecedes(existingID)
        }
        return initiator(candidate) == preferredInitiator
    }
}
