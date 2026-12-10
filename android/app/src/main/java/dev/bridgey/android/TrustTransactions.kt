package dev.bridgey.android

/**
 * The three places where the phone's pins change under one lock (M2.3c): the QR pin write, Forget and
 * the completion guard. The code is moved out of PairingCoordinator unchanged, in the same order, so that
 * the real logic can be called from a JVM test without a coordinator. The lock is owned here and nowhere else.
 */
internal class TrustTransactions(private val registry: DeviceRegistry) {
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
        // §7.2 in the same step, before M6: no older session of this Mac continues against the new pin.
        effects.endSessionsOf(id)
        if (result is PinWriteResult.Replaced) effects.resetDeviceState(id)
        return true
    }

    /** Under the lock: a reconnect completing at this moment cannot pin the device again. True when the pin is gone. */
    fun forget(deviceId: String): Boolean = synchronized(lock) { registry.forget(deviceId) }

    /**
     * The check and the write of a completing session are one step under the lock, against a Forget in
     * between: a session confirmed as paired only refreshes a pin that still exists (QR review 2 N1). A QR
     * session's pin was written by [commitQrPin] before M6: it only checks that the pin is still there.
     * The lambdas only read the current state, inside the lock, where the code read it before.
     */
    fun confirmSession(
        ownsDeviceId: () -> Boolean,
        mustBePinned: () -> Boolean,
        writesPin: () -> Boolean,
        deviceId: String,
        identityKey: String,
        name: String,
    ): Boolean = synchronized(lock) {
        ownsDeviceId() &&
            (!mustBePinned() || registry.evaluate(deviceId, identityKey) == TrustEvaluation.TRUSTED) &&
            (!writesPin() || registry.remember(deviceId, name, identityKey))
    }
}

/** What the coordinator does around a QR pin write; all of it stays in the coordinator. */
internal interface QrPinEffects {
    fun recorded(result: PinWriteResult)
    /** The connected session of this Mac and the pending dials expecting it end without a reconnect. */
    fun endSessionsOf(deviceId: String)
    fun resetDeviceState(deviceId: String)
}
