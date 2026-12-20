package dev.bridgey.android

/**
 * The places where the phone's pins change under one lock (M2.3c): the QR pin write and the completion guard
 * run here; Forget (Durable Forget, N4) is run by the coordinator inside [underLock], so that it is serialised
 * with them. The code was moved out of PairingCoordinator so that the real logic can be called from a JVM test
 * without a coordinator. The lock is owned here and nowhere else.
 */
internal class TrustTransactions(
    private val registry: DeviceRegistry,
    /** The TLS registry once it exists; a QR pin write ends the device's sessions through it. */
    private val tlsSessions: () -> TlsSessionTerminating? = { null },
) {
    /** Guards a pin's check-and-write against Forget (was PairingCoordinator.trustLock). */
    private val lock = Any()

    /**
     * The phone's compare-and-set pin write under the lock (§6.4), then the reset of a replacement (D6).
     * Only the write is under the lock; the effects run after it, in the order they ran in writeQrPin.
     */
    fun commitQrPin(write: QrPhonePinWrite, nowMillis: Long, effects: QrPinEffects): Boolean {
        val result = synchronized(lock) {
            registry.replacePin(write.deviceId, write.expectedKey, write.identityKey, write.name, nowMillis)
        }
        effects.recorded(result)
        val id = when (result) {
            is PinWriteResult.Created -> result.deviceId
            is PinWriteResult.Refreshed -> result.deviceId
            is PinWriteResult.Replaced -> result.deviceId
            PinWriteResult.Failed -> return false
        }
        // §7.2 in the same step, before M6: no older session of this Mac continues against the new pin. Its TLS sessions end whatever the result,
        // also for a refresh with the same key (the Mac does the same).
        tlsSessions()?.abort(id)
        effects.endSessionsOf(id)
        if (result is PinWriteResult.Replaced) effects.resetDeviceState(id)
        return true
    }

    /**
     * Runs [block] under the trust lock: a reconnect completing at this moment cannot pin the device again.
     * N4's Forget (recording the revocation, cleaning and re-reading the stores) runs inside it.
     */
    fun <T> underLock(block: () -> T): T = synchronized(lock) { block() }

}

/** What the coordinator does around a QR pin write; all of it stays in the coordinator. */
internal interface QrPinEffects {
    fun recorded(result: PinWriteResult)
    /** The connected session of this Mac and the pending dials expecting it end without a reconnect. */
    fun endSessionsOf(deviceId: String)
    fun resetDeviceState(deviceId: String)
}
