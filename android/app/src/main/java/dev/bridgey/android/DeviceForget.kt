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

/** Whether a Forget changed the device's trust: only then may its other state be reset and its session ended. */
internal val DeviceForget.Result.tookEffect: Boolean
    get() = this is DeviceForget.Result.Completed || this is DeviceForget.Result.Pending

/**
 * What PairingCoordinator does around a Forget, with the effects injected so the rule can be tested: the other
 * state of a device is reset, its QR repair ended and its session closed ONLY when the Forget took effect
 * (Completed, or Pending = recorded and blocked). `NotStarted` and `InvalidDeviceId` changed nothing: the device
 * stays trusted, keeps its session and its state, and the result is only reported.
 */
internal class ForgetFlow(
    private val forget: (String) -> DeviceForget.Result,
    private val effects: Effects,
) {
    class Effects(
        val cancelQrRepair: (String) -> Unit,
        val resetDeviceState: (String) -> Unit,
        val endSession: (String) -> Unit,
        val report: (String, DeviceForget.Result) -> Unit,
    )

    fun run(deviceId: String): DeviceForget.Result {
        val result = forget(deviceId)
        if (result.tookEffect) {
            effects.cancelQrRepair(deviceId)
            effects.resetDeviceState(deviceId)
        }
        effects.report(deviceId, result)
        if (result.tookEffect) effects.endSession(deviceId)
        return result
    }
}

/**
 * Recovery from an UNKNOWN revocation ledger, with Forget's effects for EVERY device it removed (C2.8, F3). It is never a weaker Forget:
 *  1. inside the trust transaction (serialized with Forget, registration and Reset Identity): every pin and every per-device grant, record and reference is removed FIRST (the
 *     lost ledger entries may have named any of them), the trust generation of each affected device moves, and only then is the ledger re-initialized as empty (LINEARIZATION POINT:
 *     the ledger becomes Known). A failure at any step leaves it UNKNOWN: fail-closed, and the call can be repeated (idempotent);
 *  2. OUTSIDE every lock: every TLS handshake and session ends, and for each removed device its QR repair ends, its other state resets and its V1 session ends. Each effect is
 *     isolated, so one that throws cannot skip the others. The effects run whenever pins were (or may have been) destroyed, `Completed` or `Failed`.
 * Not wired to any UI: offering it is a product decision (it deletes every pairing). `NotNeeded` means the ledger was already known: nothing was changed.
 */
internal class RevocationRecoveryFlow(
    private val recover: () -> Attempt,
    private val effects: Effects,
) {
    /** What the transaction did: `destroyed` is true when a destructive step ran; `completed` when the ledger is known again. */
    class Attempt(val completed: Boolean, val destroyed: Boolean, val removedIds: Set<String>)

    class Effects(
        val endAllTlsSessions: () -> Unit,
        val cancelQrRepair: (String) -> Unit,
        val resetDeviceState: (String) -> Unit,
        val endSession: (String) -> Unit,
    )

    sealed interface Result {
        data object NotNeeded : Result
        data class Completed(val removedIds: Set<String>) : Result
        data class Failed(val removedIds: Set<String>) : Result
    }

    fun run(): Result {
        val attempt = recover()
        if (!attempt.destroyed) return if (attempt.completed) Result.NotNeeded else Result.Failed(emptySet())
        runCatching { effects.endAllTlsSessions() }
        for (id in attempt.removedIds.sorted()) {
            runCatching { effects.cancelQrRepair(id) }
            runCatching { effects.resetDeviceState(id) }
            runCatching { effects.endSession(id) }
        }
        return if (attempt.completed) Result.Completed(attempt.removedIds) else Result.Failed(attempt.removedIds)
    }
}

/**
 * Reset identity (M1, Android). The identity key is replaced only after EVERY pairing was removed and verified,
 * never before: a pairing that could not be removed stops the whole operation with the key unchanged and no
 * new key presented to anyone. The registry is read first (the ids to remove are a snapshot taken before
 * anything is deleted) and the result is checked afterwards against a fresh read, so a pin that survived is
 * never taken for "no pairings".
 *
 * Platform limit: Android `SharedPreferences` gives no signal that a file failed to load; a corrupt or
 * unreadable file looks like an empty one. This plan cannot detect that case. What it does guarantee is that
 * no pin the app can see is skipped, that a failed Forget stops the reset, and that a genuinely empty registry
 * resets normally.
 */
internal object IdentityResetPlan {
    sealed interface Outcome {
        data object Completed : Outcome

        /** Some pairing could not be removed (or one was added meanwhile): the identity was NOT rotated. */
        data class NotCompleted(val notRemoved: List<String>) : Outcome

        /** The persisted state could not be read to verify the removal: the identity was NOT rotated. */
        data object NotVerified : Outcome

        /** Every pairing is removed but the new key could not be created. */
        data object RotationFailed : Outcome
    }

    /**
     * The ids that are NOT verified as removed after an attempt: the refused/unfinished/surviving ones for
     * `NotCompleted`, and every paired id for `NotVerified` (nothing could be verified, so nothing is confirmed).
     * `Completed` and `RotationFailed` verified everything. This is what "pair again" may list: [paired] minus this.
     */
    fun notConfirmed(outcome: Outcome, paired: Set<String>): Set<String> = when (outcome) {
        is Outcome.NotCompleted -> outcome.notRemoved.toSet()
        Outcome.NotVerified -> paired
        Outcome.Completed, Outcome.RotationFailed -> emptySet()
    }

    /**
     * The devices a reset works on: the cached ids AND the ids read from the persisted preferences now, so a stale
     * cache cannot make a trusted device (or an unsupported id) disappear from the reset. Null when the persisted
     * read failed: the reset must not start (fail closed). Ids hidden by a pending revocation are in neither set;
     * the ledger blocks them in [run].
     */
    fun snapshot(cached: Set<String>, persisted: Set<String>?): Set<String>? = persisted?.let { cached + it }

    /** What really happened when the reset stopped: how many were verified as removed, which are not, identity untouched. */
    fun notCompletedMessage(removed: Int, notFullyRemoved: Int): String = when {
        removed == 0 -> "This phone's identity was not reset. $notFullyRemoved paired device(s) are not fully removed (their removal wasn't done or isn't finished). No device was verified as removed. Try again."
        else -> "This phone's identity was not reset. $removed other device(s) were removed and must be paired again. $notFullyRemoved paired device(s) are not fully removed (their removal wasn't done or isn't finished). Try again."
    }

    /**
     * The key is replaced only when ALL of this holds after the Forgets: nothing was refused, every removal that was
     * only recorded ("pending", blocked by the ledger) was finished by [finishPending] and none is left, a fresh read
     * shows no trusted device, and no stored state of any paired id remains. A pending removal is NOT a removal:
     * being blocked by the ledger is not enough to rotate the key. Anything else, or anything unclear, stops the
     * reset with the key untouched.
     */
    fun run(
        paired: Set<String>,
        forget: (String) -> DeviceForget.Result,
        /** Retries every unfinished removal and returns the ids that are STILL unfinished (ledger entries). */
        finishPending: () -> Set<String>,
        /**
         * The trusted ids read NOW from the persisted preferences (never the cached flow). Revocation-pending
         * devices are not in it; the ledger covers them. Null means the read failed: the reset stops.
         */
        stillTrusted: () -> Set<String>?,
        /** Whether any trust or grant state of the id is still stored, read from the persisted preferences now. */
        hasStoredState: (String) -> Boolean,
        rotate: () -> Boolean,
    ): Outcome {
        val refused = paired.sorted().filter { id ->
            when (forget(id)) {
                DeviceForget.Result.Completed, is DeviceForget.Result.Pending -> false
                DeviceForget.Result.NotStarted, DeviceForget.Result.InvalidDeviceId -> true
            }
        }
        val unfinished = finishPending()
        val trusted = stillTrusted() ?: return Outcome.NotVerified // fail closed: nothing can be concluded
        val survivors = trusted + paired.filter(hasStoredState)
        val blocked = (refused + unfinished + survivors).distinct().sorted()
        if (blocked.isNotEmpty()) return Outcome.NotCompleted(blocked)
        return if (rotate()) Outcome.Completed else Outcome.RotationFailed
    }
}

/**
 * The "pair again" list of a Reset identity: cumulative across attempts, by device id (two devices may share a name),
 * only devices VERIFIED as removed, and a device leaves it when it is paired again. A device that an attempt could not
 * finish is remembered, so a later attempt that finds it gone lists it; a device the user forgot earlier is never listed.
 */
internal class PairAgainList {
    // Thread-safety (N1): the list is touched from the reset coroutine (IO), from every authentication that
    // completes (IO reader threads) and from the UI ("Done"). Every operation holds this object's monitor. No method
    // calls out of the class (only the pure `sameDevice`), so the monitor is a leaf: it is never held while another
    // lock is taken, and no call site holds another lock while calling it, hence no lock-order cycle.
    private val removed = linkedMapOf<String, String>()
    private val attempted = linkedMapOf<String, String>()

    @Synchronized
    fun names(): List<String> = removed.values.sorted()

    /** [paired] is the id -> name snapshot of this attempt, [blocked] the ids that are not fully removed. */
    @Synchronized
    fun record(paired: Map<String, String>, blocked: Set<String>) {
        val candidates = paired + attempted.filterKeys { it !in paired }
        candidates.forEach { (id, name) ->
            if (id in blocked) {
                removed.remove(id) // paired and not fully removed now: it is not "removed" (e.g. re-paired meanwhile)
                attempted[id] = name
            } else {
                removed[id] = name
                attempted.remove(id)
            }
        }
    }

    /** The device was paired again. By id and by UUID value. */
    @Synchronized
    fun pairedAgain(deviceId: String) {
        removed.keys.filter { sameDevice(it, deviceId) }.forEach(removed::remove)
        attempted.keys.filter { sameDevice(it, deviceId) }.forEach(attempted::remove)
    }

    @Synchronized
    fun clear() { removed.clear(); attempted.clear() }
}
