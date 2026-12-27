package dev.telun.core.tlsauth

// interfaces.md section 4.4. Charge on signature, release on success; the known-sources set lives in memory only and is empty after a restart.

/**
 * Addresses that completed tls.auth in this run. An address is never an identity and never carries an unlimited privilege.
 * There is deliberately no way to load or save this set.
 */
class KnownSources(private val limits: TlsAuthLimits, private val clock: MonotonicClock) {
    private val seen = HashMap<RemoteAddress, Double>()

    @Synchronized fun markAuthenticated(address: RemoteAddress) { seen[address] = clock.nowSeconds() }

    @Synchronized fun isKnown(address: RemoteAddress): Boolean {
        val at = seen[address] ?: return false
        if (clock.nowSeconds() - at > limits.knownSourceTtlSeconds) { seen.remove(address); return false }
        return true
    }
}

/**
 * A charge taken when the acceptor decides to sign. Settled as authenticated it is released and the address becomes known;
 * in every other outcome (including being dropped) the charge stays until the window expires.
 */
class SigningPermit internal constructor(private val budget: SigningBudget, private val id: Long, private val address: RemoteAddress) {
    private var settled = false

    fun settle(authenticated: Boolean) {
        synchronized(this) { if (settled) return; settled = true }
        if (!authenticated) return
        budget.release(id)
        budget.markKnown(address)
    }
}

class SigningBudget(private val limits: TlsAuthLimits, private val clock: MonotonicClock, private val known: KnownSources) {
    private class Charge(val id: Long, val key: SourceKey, val at: Double)
    private val charges = ArrayList<Charge>()
    private var nextId = 0L

    /** null = refused (the acceptor then closes silently without signing). */
    fun reserve(address: RemoteAddress): SigningPermit? {
        val isKnown = known.isKnown(address)
        val key = SourceKey.make(address, known)
        synchronized(this) {
            val now = clock.nowSeconds()
            charges.removeAll { now - it.at >= limits.windowSeconds }
            val perSource = if (isKnown) limits.knownPerSource else limits.unknownPerSource
            // Unknown sources may use only the general part of the global pool; the reserved part is for sources that authenticated in this run.
            val globalCap = if (isKnown) limits.globalSignatures else limits.globalSignatures - limits.reservedForKnown
            if (charges.count { it.key == key } >= perSource || charges.size >= globalCap) return null
            nextId += 1
            charges.add(Charge(nextId, key, now))
            return SigningPermit(this, nextId, address)
        }
    }

    internal fun release(id: Long) { synchronized(this) { charges.removeAll { it.id == id } } }
    internal fun markKnown(address: RemoteAddress) = known.markAuthenticated(address)
}

enum class AdmissionRefusal { RATE, PENDING_PER_SOURCE, PENDING_TOTAL }

class AdmissionTicket internal constructor(private val admission: ListenerAdmission, internal val key: SourceKey) {
    private var released = false
    /** Idempotent. Call when the connection has resolved (authenticated, refused or closed). */
    fun release() { synchronized(this) { if (released) return; released = true }; admission.release(key) }
}

sealed interface AdmissionDecision {
    class Admit(val ticket: AdmissionTicket) : AdmissionDecision
    data class Refuse(val reason: AdmissionRefusal) : AdmissionDecision
}

/** Decided by the adapter on the TCP connection BEFORE any TLS work (P9 round 3). A known source gets a higher but finite limit. */
class ListenerAdmission(private val limits: TlsAuthLimits, private val clock: MonotonicClock, private val known: KnownSources) {
    private val recent = HashMap<SourceKey, MutableList<Double>>()
    private val pendingBySource = HashMap<SourceKey, Int>()
    private var pendingTotal = 0

    fun admit(address: RemoteAddress): AdmissionDecision {
        val isKnown = known.isKnown(address)
        val key = SourceKey.make(address, known)
        synchronized(this) {
            val now = clock.nowSeconds()
            val times = recent.getOrPut(key) { mutableListOf() }
            times.removeAll { now - it >= limits.windowSeconds }
            pruneIdle(now)
            // Review L-1: the last reservedPendingForKnown slots are for sources that authenticated before, so a flood of unknown
            // sources (8 addresses x 8 pending, held to the 15 s deadline) cannot keep the paired device out.
            val totalCap = if (isKnown) limits.maxPending else limits.maxPending - limits.reservedPendingForKnown
            if (pendingTotal >= totalCap) return AdmissionDecision.Refuse(AdmissionRefusal.PENDING_TOTAL)
            if ((pendingBySource[key] ?: 0) >= limits.maxPendingPerSource) return AdmissionDecision.Refuse(AdmissionRefusal.PENDING_PER_SOURCE)
            if (times.size >= (if (isKnown) limits.admissionPerKnownSource else limits.admissionPerUnknownSource)) return AdmissionDecision.Refuse(AdmissionRefusal.RATE)
            times.add(now); pendingBySource[key] = (pendingBySource[key] ?: 0) + 1; pendingTotal += 1
            return AdmissionDecision.Admit(AdmissionTicket(this, key))
        }
    }

    internal fun release(key: SourceKey) {
        synchronized(this) {
            val n = pendingBySource[key] ?: 0
            if (n > 1) pendingBySource[key] = n - 1 else pendingBySource.remove(key) // review L-2: no empty entries
            if (pendingTotal > 0) pendingTotal -= 1
        }
    }

    /** Review L-2: sources seen once are forgotten when their window passed (a key per new address used to stay for the run). */
    private fun pruneIdle(now: Double) {
        if (recent.size <= PRUNE_ABOVE) return
        recent.entries.removeAll { (key, times) -> (pendingBySource[key] ?: 0) == 0 && times.all { now - it >= limits.windowSeconds } }
    }

    /** The number of sources remembered now (tests). */
    internal val rememberedSources: Int get() = synchronized(this) { recent.size }

    private companion object { const val PRUNE_ABOVE = 256 }
}
