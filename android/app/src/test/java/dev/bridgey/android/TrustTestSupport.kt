package dev.bridgey.android

// Test fixtures for pins. Production writes a pin only through replacePin (compare-and-set, commit()); the V1 handshake's
// save()/remember() went with it in TLS step 5. These build the same state for tests through that one path.

/** Pins [identityKey] for [deviceId] as a completed pairing would (a refresh or a first pin; never a rebind). */
internal fun DeviceRegistry.remember(deviceId: String, name: String, identityKey: String): Boolean {
    if (evaluate(deviceId, identityKey) == TrustEvaluation.IDENTITY_MISMATCH) return false
    return replacePin(deviceId, identityKey(deviceId), identityKey, name, 0L) !is PinWriteResult.Failed
}

/** Sets the stored pin of [deviceId] to [identityKey], whatever was pinned before (test setup only). */
internal fun AndroidTrustRegistry.save(deviceId: String, name: String, identityKey: String) {
    replacePin(deviceId, identityKey(deviceId), identityKey, name, 0L)
}
