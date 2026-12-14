package dev.bridgey.android

/**
 * TLS-30: what this phone knows about Macs that forgot it. Pure and in memory only; mirrored by the Mac's `ForgottenThere`.
 *  - [confirmed]: the Mac said so over its own authenticated session (`trust.forgotten`, sent just before its Forget closes the session). Such a Mac is
 *    not dialled again; it connects itself after a new pairing.
 *  - [suspected]: its dials were refused after the TLS handshake [REFUSALS_FOR_HINT] times in a row (the Forget happened while they were apart). Anyone
 *    can refuse a connection, so this is only a hint and the dials go on.
 * Both end when the Mac authenticates again or is forgotten (or replaced) here. Not thread-safe: the owner serialises the calls.
 */
internal class ForgottenThere {
    companion object {
        const val REFUSALS_FOR_HINT = 5
    }

    private val confirmedIds = mutableSetOf<String>()
    private val suspectedIds = mutableSetOf<String>()
    private val refusals = mutableMapOf<String, Int>()

    val confirmed: Set<String> get() = confirmedIds.toSet()
    val suspected: Set<String> get() = suspectedIds.toSet()

    fun mayDial(deviceId: String): Boolean = deviceId !in confirmedIds

    /** A dial to a paired Mac ended `AUTHENTICATION_FAILED`. True when the hint appeared now. */
    fun dialRefused(deviceId: String): Boolean {
        val count = (refusals[deviceId] ?: 0) + 1
        refusals[deviceId] = count
        if (count < REFUSALS_FOR_HINT || deviceId in confirmedIds) return false
        return suspectedIds.add(deviceId)
    }

    /** `trust.forgotten` from the Mac's own authenticated session. True when it is new. */
    fun notice(deviceId: String): Boolean {
        suspectedIds.remove(deviceId)
        refusals.remove(deviceId)
        return confirmedIds.add(deviceId)
    }

    /** It authenticated again, or it was forgotten or replaced here. */
    fun clear(deviceId: String) {
        confirmedIds.remove(deviceId)
        suspectedIds.remove(deviceId)
        refusals.remove(deviceId)
    }
}
