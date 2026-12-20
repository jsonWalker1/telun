package dev.bridgey.android

import android.content.SharedPreferences

/**
 * N4: a durable record that a Forget has begun and is not yet verified complete.
 *
 * Forget spans files that cannot change together (the pin in `bridgey.trust`, the per-device grants in `bridgey.settings`). The entry is written (commit) before anything is
 * deleted and is removed only after every store was re-read and found clean. While it exists the device counts as untrusted everywhere that asks [AndroidTrustRegistry], so a
 * crash between two deletions can never restore the pin or its grants: the next start finishes the job ([DeviceForget.resumePending]).
 *
 * Entries hold a deviceId and a timestamp only; they carry no key and no permission.
 *
 * FAIL CLOSED (C2.3, L4). A SharedPreferences file that is corrupt, missing or unreadable looks EMPTY to the API, which would read as "nothing is pending". So the ledger
 * proves that it is the file it wrote: it holds a sentinel (`ledger.sentinel` = "v1"), and a second marker (`ledger.sentinel.expected`) lives in ANOTHER file, the trust
 * store ([markerStore]). The state is [LedgerState.Unknown] (everything is pending, nothing can begin or complete) when
 *  - the sentinel is missing but the marker says it was written (the ledger file was lost or emptied),
 *  - the sentinel has another value, or an entry has another type (corruption),
 *  - the file cannot be read, or a write needed to initialize it fails.
 * First installation and the upgrade from a build without a sentinel are the ONE explicit path of initialization: sentinel absent AND marker absent, so the current content
 * (empty, or the legacy entries) is adopted and both are written, sentinel first (a crash between the two leaves a ledger that proves itself and a marker that is rewritten
 * on the next read). A ledger that was already lost before this version cannot be detected; every later loss can. Backups are off (`allowBackup=false`), so a restore cannot
 * bring back an older pair of files.
 */
internal class RevocationLedger(
    private val preferences: SharedPreferences,
    /** Another file, written when the sentinel is. Null only in tests that do not model a lost file: then a missing sentinel is always an initialization. */
    private val markerStore: SharedPreferences? = null,
) {
    sealed interface LedgerState {
        /** The ledger is the one this app wrote; [pending] are the devices whose Forget began and is not complete. */
        data class Known(val pending: Set<String>) : LedgerState

        /**
         * The ledger cannot be trusted. Nothing is known about pending Forgets. `lost` is true only for EVIDENCE that the ledger's content is gone or damaged (its sentinel is missing
         * or invalid, an entry is corrupt); a failure to read or to write is NOT evidence of a loss (C2.8, F3): recovery destroys every pairing and must never run on it.
         */
        data class Unknown(val reason: String, val lost: Boolean = false) : LedgerState
    }

    /**
     * One reading of the whole ledger. Never throws; never turns an unreadable state into an empty one.
     *
     * WHAT ANDROID CAN AND CANNOT TELL APART (C2.9, N4). `SharedPreferences` exposes no load status: a file that is missing, a file whose load failed (I/O, permission, a parse
     * error: the platform logs it and serves an EMPTY map) and a file that is really empty all look the same through `all`. So:
     *  - an exception from `all` or from the marker read is `Unknown(lost = false)`: a failed READ is never evidence of a loss and recovery refuses it;
     *  - a corrupt entry or an invalid sentinel is positive evidence of damage: `Unknown(lost = true)`;
     *  - a missing sentinel while the marker (another file) says the ledger existed is `Unknown(lost = true)`. LIMIT: it cannot be told apart from a ledger file whose LOAD failed
     *    silently (the platform then shows an empty map). Recovery is explicit, unwired and destroys every pairing, so its caller must treat this case as "the ledger is gone OR
     *    unreadable" and confirm with the user before running it (the F2 recovery UX).
     *  - NOT DETECTED: if the ledger file AND the marker file (two files in the same app-data directory) both fail to load silently, or both are removed, the ledger reads as a
     *    first installation: `Known(empty)`, pending Forgets are lost, no `Unknown`. Fail-closed holds only while the marker survives. How Android behaves for credential-encrypted
     *    storage before the first unlock or after a restore is not tested here and is not claimed (`allowBackup="false"`).
     */
    @Synchronized
    fun state(): LedgerState {
        val all = try { preferences.all } catch (e: Exception) { return LedgerState.Unknown("unreadable: ${e.javaClass.simpleName}") }
        val sentinel = all[SENTINEL]
        val sentinelOk = sentinel == SENTINEL_VALUE
        if (sentinel != null && !sentinelOk) return LedgerState.Unknown("sentinel is not valid", lost = true)
        val expected = try { markerStore?.getBoolean(EXPECTED, false) == true } catch (e: Exception) { return LedgerState.Unknown("marker unreadable") }
        if (!sentinelOk) {
            if (expected) return LedgerState.Unknown("the ledger lost its sentinel", lost = true)
            // First installation or upgrade: the explicit initialization. The current content is adopted, the sentinel is written first, then the marker.
            if (!preferences.edit().putString(SENTINEL, SENTINEL_VALUE).commit()) return LedgerState.Unknown("could not initialize the ledger")
            if (markerStore != null && !markerStore.edit().putBoolean(EXPECTED, true).commit()) return LedgerState.Unknown("could not write the marker")
        } else if (markerStore != null && !expected) {
            if (!markerStore.edit().putBoolean(EXPECTED, true).commit()) return LedgerState.Unknown("could not write the marker")   // a crash left the marker unwritten
        }
        val ids = mutableSetOf<String>()
        // A second read of the file: it can fail like the first one (never an exception out of state(), never a loss).
        val entries = try { preferences.all } catch (e: Exception) { return LedgerState.Unknown("unreadable: ${e.javaClass.simpleName}") }
        for ((key, value) in entries) {
            if (!key.startsWith(PREFIX)) continue
            if (value !is Long) return LedgerState.Unknown("entry $key is corrupt", lost = true)
            ids += key.removePrefix(PREFIX)
        }
        return LedgerState.Known(ids)
    }

    /** True when the ledger can be trusted. */
    val isKnown: Boolean get() = state() is LedgerState.Known

    /** Device ids whose Forget has begun and not completed. Empty when the ledger is [LedgerState.Unknown]: ask [state] or [isPending] to tell the two apart. */
    fun pending(): Set<String> = (state() as? LedgerState.Known)?.pending ?: emptySet()

    /** By UUID value, so another spelling of the same deviceId is still covered. TRUE for every device while the ledger is unknown. */
    fun isPending(deviceId: String): Boolean = when (val state = state()) {
        is LedgerState.Known -> state.pending.any { sameDevice(it, deviceId) }
        is LedgerState.Unknown -> true
    }

    /** True only when the entry is on disk (commit succeeded) and the ledger is known. Idempotent. A Forget that cannot be recorded does not start. */
    fun begin(deviceId: String, nowMillis: Long = System.currentTimeMillis()): Boolean {
        if (state() !is LedgerState.Known) return false
        return preferences.edit().putLong(PREFIX + deviceId, nowMillis).commit()
    }

    /** True only when the removal is on disk. A missing entry is already complete. False while the ledger is unknown. */
    fun complete(deviceId: String): Boolean {
        if (state() !is LedgerState.Known) return false
        val keys = preferences.all.keys.filter { it.startsWith(PREFIX) && sameDevice(it.removePrefix(PREFIX), deviceId) }
        if (keys.isEmpty()) return true
        return preferences.edit().apply { keys.forEach(::remove) }.commit()
    }

    /**
     * The explicit way out of [LedgerState.Unknown]. Entries that were lost cannot be reconstructed, so any pin may belong to a device that was forgotten: [removeAllPins] must
     * remove EVERY pin (the user pairs again) and is called FIRST and OUTSIDE this monitor (C2.7, K16: no callback runs under a lock, so it cannot take the trust lock in the
     * reverse order). Only if it returns true is the ledger re-initialized as empty (marker, then sentinel). A crash between the two leaves the ledger unknown and the call is
     * repeated. Never called automatically. The production caller runs it inside the trust transaction, so it is serialized with Forget and registration.
     */
    fun recover(removeAllPins: () -> Boolean): Boolean {
        when (val current = state()) {
            is LedgerState.Known -> return true
            is LedgerState.Unknown -> if (!current.lost) return false          // a transient failure is not a loss: nothing is destroyed (C2.8, F3)
        }
        if (!removeAllPins()) return false
        return synchronized(this) {
            // MARKER FIRST, SENTINEL LAST (C2.8, F3): the ledger is Known only when BOTH exist, so a failure or a crash between the two leaves it UNKNOWN (never "Known but without
            // the protection against the next loss"), and the repeated call completes.
            if (markerStore != null && !markerStore.edit().putBoolean(EXPECTED, true).commit()) return@synchronized false
            val editor = preferences.edit()
            runCatching { preferences.all.keys.filter { it.startsWith(PREFIX) || it == SENTINEL } }.getOrDefault(emptyList()).forEach(editor::remove)
            editor.putString(SENTINEL, SENTINEL_VALUE)
            if (!editor.commit()) return@synchronized false
            state() is LedgerState.Known
        }
    }

    private companion object {
        const val PREFIX = "revoked."
        const val SENTINEL = "ledger.sentinel"
        const val SENTINEL_VALUE = "v1"
        const val EXPECTED = "ledger.sentinel.expected"
    }
}

/**
 * The only device id format Forget supports: a canonical 8-4-4-4-12 UUID (the format every paired device has;
 * QR pairing and the Mac registry require it). The stored keys are `<prefix>.<id>.<suffix>`, so an id containing
 * '.' cannot be parsed back reliably; Forget rejects such an id explicitly before anything is deleted instead of
 * deleting the wrong keys or reporting a removal that did not happen (A-1).
 */
internal fun isSupportedDeviceId(deviceId: String): Boolean = QrPairingV1.isUuid(deviceId)

/** The same device, exact or by UUID value (QR §4.3: one device never has two spellings). */
internal fun sameDevice(a: String, b: String): Boolean = a == b || QrPairingInitiator.sameUuid(a, b)
