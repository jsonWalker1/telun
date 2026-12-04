package dev.bridgey.android

/**
 * N4: Forget as a durable, ordered, verifiable operation across the stores that hold trust and
 * authorization for one device.
 *
 * Order (each step is a synchronous `commit()` whose result is checked):
 *  1. record the revocation in the [RevocationLedger]. If this cannot be written nothing has changed and the
 *     result is [Result.NotStarted]: Forget is refused explicitly, never faked.
 *  2. delete the pin and every `peer.<id>.*` key (`bridgey.trust`). From step 1 on the registry already treats
 *     the device as untrusted, so the pin cannot authenticate anything even if this step fails.
 *  3. delete the grants, BLE capability record, Phone & Messages grant and routing reference (`bridgey.settings`).
 *  4. drop what was queued for the device (`outbox/`).
 *  5. re-read every store; only if nothing of the device is left, remove the ledger entry.
 * A failure in 2–5 leaves the ledger entry in place ([Result.Pending]); [resumePending] repeats the steps at
 * the next start, before any connection is accepted. The operation is idempotent. Other devices are never
 * touched: every delete is keyed by this device's id.
 *
 * Not covered, and not claimed: a restore of an old copy of these files from outside the app (the app is
 * `allowBackup="false"`, but a root or ADB restore is outside what the app can detect).
 */
internal class DeviceForget(
    private val ledger: RevocationLedger,
    private val registry: DeviceRegistry,
    private val settings: BridgeySettings,
    private val clearQueuedFiles: (String) -> Unit,
) {
    sealed interface Result {
        /** Everything is deleted and verified; the ledger entry is gone. */
        data object Completed : Result

        /** The device is untrusted from now on, but a store could not be cleaned yet; retried at next start. */
        data class Pending(val failedStep: String) : Result

        /** The revocation could not be recorded; nothing was changed. */
        data object NotStarted : Result

        /** The id is not a supported device id (see [isSupportedDeviceId]); nothing was changed or deleted. */
        data object InvalidDeviceId : Result
    }

    fun forget(deviceId: String): Result {
        if (!isSupportedDeviceId(deviceId)) return Result.InvalidDeviceId
        if (!ledger.begin(deviceId)) return Result.NotStarted
        return finish(deviceId)
    }

    /** Finishes every Forget that began and was not verified complete. Safe to call at any time. */
    fun resumePending(): Map<String, Result> = ledger.pending().associateWith { id ->
        // A ledger entry that is not a supported id can never name a real device: drop it explicitly, never skip silently.
        if (!isSupportedDeviceId(id)) {
            ledger.complete(id)
            Result.InvalidDeviceId
        } else {
            finish(id)
        }
    }

    private fun finish(deviceId: String): Result {
        if (!registry.forget(deviceId)) return Result.Pending("pin")
        if (!settings.removeDevice(deviceId)) return Result.Pending("settings")
        runCatching { clearQueuedFiles(deviceId) }.onFailure { return Result.Pending("outbox") }
        if (registry.hasStoredState(deviceId) || settings.hasDeviceState(deviceId)) return Result.Pending("verify")
        return if (ledger.complete(deviceId)) Result.Completed else Result.Pending("ledger")
    }
}
