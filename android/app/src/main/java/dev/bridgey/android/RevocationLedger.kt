package dev.bridgey.android

import android.content.SharedPreferences

/**
 * N4: a durable record that a Forget has begun and is not yet verified complete.
 *
 * Forget spans files that cannot change together (the pin in `bridgey.trust`, the per-device grants in
 * `bridgey.settings`). The entry is written (commit) before anything is deleted and is removed only after
 * every store was re-read and found clean. While it exists the device counts as untrusted everywhere that
 * asks [AndroidTrustRegistry], so a crash between two deletions can never restore the pin or its grants:
 * the next start finishes the job ([DeviceForget.resumePending]).
 *
 * Entries hold a deviceId and a timestamp only; they carry no key and no permission.
 */
internal class RevocationLedger(private val preferences: SharedPreferences) {
    /** Device ids whose Forget has begun and not completed. */
    fun pending(): Set<String> = preferences.all.keys
        .filter { it.startsWith(PREFIX) }
        .map { it.removePrefix(PREFIX) }
        .toSet()

    /** By UUID value, so another spelling of the same deviceId is still covered. */
    fun isPending(deviceId: String): Boolean = pending().any { sameDevice(it, deviceId) }

    /** True only when the entry is on disk (commit succeeded). Idempotent. */
    fun begin(deviceId: String, nowMillis: Long = System.currentTimeMillis()): Boolean =
        preferences.edit().putLong(PREFIX + deviceId, nowMillis).commit()

    /** True only when the removal is on disk. A missing entry is already complete. */
    fun complete(deviceId: String): Boolean {
        val keys = preferences.all.keys.filter { it.startsWith(PREFIX) && sameDevice(it.removePrefix(PREFIX), deviceId) }
        if (keys.isEmpty()) return true
        return preferences.edit().apply { keys.forEach(::remove) }.commit()
    }

    private companion object {
        const val PREFIX = "revoked."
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
