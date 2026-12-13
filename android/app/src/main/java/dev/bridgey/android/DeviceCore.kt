package dev.bridgey.android

import android.content.SharedPreferences
import dev.bridgey.core.discovery.DiscoveredPeer
import java.net.ServerSocket
import java.net.Socket
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

// MULTI-DEVICE CORE
//
// Every Bridgey installation is an equal peer: an Android phone or tablet, a Mac, or any future
// platform. The Core is built from these pieces, and nothing in them knows which platform is on
// the other side:
//
//   LocalDevice        this installation: deviceId + identity key + name + platform + deviceType
//   DeviceRegistry     trusted peers keyed by deviceId (existing "bridgey.trust" storage), plus
//                      ephemeral presence (endpoints from discovery)
//   PeerSessionManager sessions[deviceId] -> PeerSession, plus pending sockets that have not yet
//                      said who they are. Sessions are fully independent of each other.
//   DeviceRouting      the routing/compatibility seam: which connected device today's
//                      single-peer features use (activePeer). Not a property of any session.
//   AttentionTracker   the Mac phone alerts go to (Attention.kt); independent of activePeer.
//   MD-1               addressed delivery (connectedSession/deliver), receive identity
//                      (connectedDeviceId), DeviceDirectory, PeerLifecycle, DeviceAuthorization.
//
// Identity is deviceId + the pinned identity key. Service name, hostname, IP address, port,
// platform and deviceType are discovery hints and never identify, trust, route or reconnect a
// device. Trust is pairwise and never propagated. CONNECTED != ACTIVE.

internal data class LocalDevice(
    val deviceId: String,
    val name: String,
    val deviceType: String,
) {
    val platform: String get() = "android"

    companion object {
        /** Descriptive only: phone or tablet by the standard 600dp smallest-width split. */
        fun deviceTypeFor(smallestScreenWidthDp: Int): String = if (smallestScreenWidthDp >= 600) "tablet" else "phone"
    }
}

// region Presence (discovery, keyed by deviceId)

internal data class PeerEndpoint(val serviceName: String, val host: String, val port: Int)

internal data class PeerPresence(
    val deviceId: String,
    val name: String,
    val platform: String?,
    val deviceType: String?,
    val protocolVersion: Int?,
    val endpoints: List<PeerEndpoint>,
)

internal object DevicePresence {
    /**
     * Groups discovery adverts by their TXT deviceId. One device may be advertised under several
     * service names (mDNS renames, stale re-registrations); one service name is never a device.
     * Adverts without a valid id, unresolved adverts and our own advert are not peers.
     */
    fun group(peers: List<DiscoveredPeer>, localDeviceId: String): Map<String, PeerPresence> =
        peers.filter { it.deviceIdHint != null && it.deviceIdHint != localDeviceId && it.host != null && it.port != null }
            .groupBy { it.deviceIdHint!! }
            .mapValues { (id, adverts) ->
                val sorted = adverts.sortedBy { it.serviceName }
                val first = sorted.first()
                PeerPresence(
                    deviceId = id,
                    name = first.deviceNameHint,
                    platform = first.platformHint,
                    deviceType = first.deviceTypeHint,
                    protocolVersion = first.protocolVersionHint,
                    endpoints = sorted.map { PeerEndpoint(it.serviceName, it.host!!, it.port!!) },
                )
            }
}

// endregion

// region Registry (trust + presence)

internal enum class TrustEvaluation { TRUSTED, UNKNOWN, IDENTITY_MISMATCH }

internal data class TrustRecord(
    val id: String,
    val name: String,
    val identityKey: String,
    // Optional descriptive metadata. Absent in records written by earlier releases; never identity.
    val platform: String? = null,
    val deviceType: String? = null,
    val protocolVersion: Int? = null,
    val lastSeenMillis: Long? = null,
)

/** The existing "bridgey.trust" store (peer.<id>.name / peer.<id>.identityKey), plus metadata keys. */
internal class AndroidTrustRegistry(
    private val preferences: SharedPreferences,
    /** N4: a device whose Forget is not yet verified complete is untrusted here, whatever the file still holds. */
    private val revocations: RevocationLedger? = null,
) {
    private val mutableIds = MutableStateFlow(loadIds())
    val trustedDeviceIds: StateFlow<Set<String>> = mutableIds.asStateFlow()
    private val mutableDevices = MutableStateFlow(loadDevices())
    val trustedDevices: StateFlow<List<TrustedDevice>> = mutableDevices.asStateFlow()

    /** True while the device's Forget has begun and is not verified complete (N4). */
    fun isRevocationPending(deviceId: String): Boolean = revocations?.isPending(deviceId) == true

    // TRUST GENERATION (C2.2, M2). A per-device counter that moves on EVERY change of what the device is trusted with: a pin created, a pin whose key differs, a Forget
    // (remove), a replacement by QR. It never moves for a refresh with the same key or for metadata. A TLS session captures the value when it is registered and is valid
    // only while it is unchanged, so A -> B -> A, or Forget and a new pairing with the same key, cannot make a stale session valid again, whatever hooks ran or did not run.
    // The counter is bumped AFTER the write (a reader that sees the new pin but the old counter is invalidated by the later bump: fail closed).
    private val trustClock = java.util.concurrent.atomic.AtomicLong(1)
    private val trustEpoch = trustClock.get()
    private val trustChangedAt = java.util.concurrent.ConcurrentHashMap<String, Long>()

    fun trustGeneration(deviceId: String): Long = maxOf(trustEpoch, trustChangedAt[deviceId.lowercase()] ?: 0L)

    private fun noteTrustChange(deviceId: String) {
        trustChangedAt[deviceId.lowercase()] = trustClock.incrementAndGet()
    }

    @Synchronized
    fun save(deviceId: String, name: String, identityKey: String) {
        if (isRevocationPending(deviceId)) return
        val keyChanged = preferences.getString("peer.$deviceId.identityKey", null) != identityKey
        preferences.edit()
            .putString("peer.$deviceId.name", name)
            .putString("peer.$deviceId.identityKey", identityKey)
            .apply()
        if (keyChanged) noteTrustChange(deviceId)
        publish()
    }

    @Synchronized
    fun updateMetadata(deviceId: String, name: String, platform: String?, deviceType: String?, protocolVersion: Int?, lastSeenMillis: Long): Boolean {
        if (identityKey(deviceId) == null) return false
        preferences.edit().apply {
            if (name.isNotBlank()) putString("peer.$deviceId.name", name)
            platform?.let { putString("peer.$deviceId.platform", it) }
            deviceType?.let { putString("peer.$deviceId.deviceType", it) }
            protocolVersion?.let { putInt("peer.$deviceId.protocolVersion", it) }
            putLong("peer.$deviceId.lastSeen", lastSeenMillis)
        }.apply()
        publish()
        return true
    }

    /**
     * N4: removes EVERY `peer.<id>.*` key of the device (not a fixed suffix list, so a key added later cannot be
     * left behind), under any spelling of the id, in one `commit()`. True only when the commit succeeded and a
     * re-read finds nothing left; the caller must not report a Forget as done otherwise.
     */
    @Synchronized
    fun remove(deviceId: String): Boolean {
        if (!isSupportedDeviceId(deviceId)) return false // never delete by a key that cannot be parsed back (A-1)
        val editor = preferences.edit()
        preferences.all.keys.filter { ownedBy(it, deviceId) }.forEach { editor.remove(it) }
        val committed = editor.commit()
        noteTrustChange(deviceId)                       // whatever the commit did: nothing trusted before a Forget stays valid after it
        publish()
        return committed && preferences.all.keys.none { ownedBy(it, deviceId) }
    }

    /**
     * The trusted ids read NOW from the persisted preferences (`preferences.all`), not from the cached
     * [trustedDeviceIds] flow, so a decision that must not rest on a stale cache can use it. Ids pending revocation
     * are excluded (they are hidden and are checked through the ledger); unsupported ids are NOT skipped. Null when
     * the read failed: the caller must fail closed.
     */
    fun readTrustedIdsFromStore(): Set<String>? = if (revocations?.isKnown == false) null else runCatching { loadIds() }.getOrNull()   // an UNKNOWN ledger hides every pin: nothing can be concluded (C2.7, K9)

    /**
     * RECOVERY ONLY (C2.7, K9; C2.8, F3): removes EVERY stored pin and all its metadata, hidden ones included (ids are read from the raw keys, not from the filtered list), in one
     * commit, and reports true only when a re-read finds nothing left. The trust generation of every affected device moves WHATEVER the commit returned (like [remove]): a TLS
     * session captured before is invalid at its next use. The caller runs it inside the trust transaction and only for [RevocationLedger.recover].
     */
    @Synchronized
    fun removeAllStoredForRecovery(): Boolean {
        val keys = preferences.all.keys.filter { it.startsWith("peer.") }
        val editor = preferences.edit()
        keys.forEach { editor.remove(it) }
        val committed = editor.commit()
        keys.map { it.removePrefix("peer.").substringBefore('.') }.toSet().forEach { noteTrustChange(it) }
        publish()
        return committed && preferences.all.keys.none { it.startsWith("peer.") }
    }

    /** Ids of every stored pin, including hidden ones (recovery needs them to clear the per-device settings). */
    fun allStoredIdsForRecovery(): Set<String> = preferences.all.keys.filter { it.startsWith("peer.") }.map { it.removePrefix("peer.").substringBefore('.') }.toSet()

    /** True when any `peer.<id>.*` key of the device is still stored (verification after [remove]). */
    fun hasStoredState(deviceId: String): Boolean = preferences.all.keys.any { ownedBy(it, deviceId) }

    private fun ownedBy(key: String, deviceId: String): Boolean {
        if (!key.startsWith("peer.")) return false
        return sameDevice(key.removePrefix("peer.").substringBefore('.'), deviceId)
    }

    fun identityKey(deviceId: String): String? =
        if (isRevocationPending(deviceId)) null else preferences.getString("peer.$deviceId.identityKey", null)

    /** QR path only (§4.3, E3): the stored deviceId with the same UUID value, whatever its spelling. */
    fun storedIdMatchingUuid(deviceId: String): String? = loadIds().firstOrNull { QrPairingInitiator.sameUuid(it, deviceId) }

    /**
     * The only writer of QR pins (§6.4): compare-and-set against [expectedKey] (null = absent), found by
     * UUID value and written under the stored spelling, with commit() and its result checked. A refresh
     * and a replacement keep the stored name (R5, D10); a replacement drops the old metadata.
     */
    @Synchronized
    fun replacePin(deviceId: String, expectedKey: String?, identityKey: String, name: String, lastSeenMillis: Long): PinWriteResult {
        if (isRevocationPending(deviceId)) return PinWriteResult.Failed // finish the Forget first (N4)
        val existing = storedIdMatchingUuid(deviceId)
        val current = existing?.let(::identityKey)
        if (current != expectedKey || (existing == null && name.isBlank())) return PinWriteResult.Failed
        val id = existing ?: deviceId
        val storedName = existing?.let { preferences.getString("peer.$it.name", null) } ?: name
        val result = when {
            current == null -> PinWriteResult.Created(id)
            current == identityKey -> PinWriteResult.Refreshed(id)
            else -> PinWriteResult.Replaced(id)
        }
        // Everything stored for the device before the write, to put back when commit() fails (O-1). Every key
        // of the device, not a fixed suffix list: the same rule as N4's remove, so a later key is covered too.
        val previous = preferences.all.filterKeys { ownedBy(it, id) }
        val editor = preferences.edit()
        // SharedPreferences applies removals before puts in one commit.
        if (result is PinWriteResult.Replaced) preferences.all.keys.filter { ownedBy(it, id) }.forEach { editor.remove(it) }
        val stored = editor
            .putString("peer.$id.name", storedName)
            .putString("peer.$id.identityKey", identityKey)
            .putLong("peer.$id.lastSeen", lastSeenMillis)
            .commit()
        if (!stored) {
            // A failed commit() has already changed the in-memory values: restore them before anything is
            // published, so a pin the user was told was not saved is never trusted.
            preferences.edit().apply {
                preferences.all.keys.filter { ownedBy(it, id) }.forEach { remove(it) }
                previous.forEach { (key, value) ->
                    when (value) {
                        is String -> putString(key, value)
                        is Int -> putInt(key, value)
                        is Long -> putLong(key, value)
                        is Boolean -> putBoolean(key, value)
                        is Float -> putFloat(key, value)
                        is Set<*> -> putStringSet(key, value.filterIsInstance<String>().toSet())
                    }
                }
            }.commit()
        }
        if (!stored || result !is PinWriteResult.Refreshed) noteTrustChange(id)   // a refresh with the same key keeps sessions valid
        publish()
        return if (stored) result else PinWriteResult.Failed
    }

    fun record(deviceId: String): TrustRecord? {
        val identityKey = identityKey(deviceId) ?: return null
        return TrustRecord(
            id = deviceId,
            name = preferences.getString("peer.$deviceId.name", null) ?: "Unknown device",
            identityKey = identityKey,
            platform = preferences.getString("peer.$deviceId.platform", null),
            deviceType = preferences.getString("peer.$deviceId.deviceType", null),
            protocolVersion = preferences.getInt("peer.$deviceId.protocolVersion", 0).takeIf { it > 0 },
            lastSeenMillis = preferences.getLong("peer.$deviceId.lastSeen", 0L).takeIf { it > 0 },
        )
    }

    private fun publish() {
        mutableIds.value = loadIds()
        mutableDevices.value = loadDevices()
    }

    private fun loadIds(): Set<String> = preferences.all.keys
        .asSequence()
        .filter { it.startsWith("peer.") && it.endsWith(".identityKey") }
        .map { it.removePrefix("peer.").removeSuffix(".identityKey") }
        .filterNot(::isRevocationPending)
        .toSet()

    private fun loadDevices(): List<TrustedDevice> = loadIds().map { id ->
        TrustedDevice(id, preferences.getString("peer.$id.name", null) ?: "Unknown device")
    }.sortedBy { it.name.lowercase() }
}

/** The result of a QR pin write (§6.4). */
internal sealed interface PinWriteResult {
    data class Created(val deviceId: String) : PinWriteResult
    data class Refreshed(val deviceId: String) : PinWriteResult
    data class Replaced(val deviceId: String) : PinWriteResult
    data object Failed : PinWriteResult
}

internal class DeviceRegistry(private val trust: AndroidTrustRegistry) {
    @Volatile private var presenceByDevice: Map<String, PeerPresence> = emptyMap()

    val trustedDeviceIdsFlow: StateFlow<Set<String>> get() = trust.trustedDeviceIds
    val trustedDevicesFlow: StateFlow<List<TrustedDevice>> get() = trust.trustedDevices

    fun trustedDeviceIds(): Set<String> = trust.trustedDeviceIds.value
    fun device(deviceId: String): TrustRecord? = trust.record(deviceId)
    fun identityKey(deviceId: String): String? = trust.identityKey(deviceId)
    fun presence(): Map<String, PeerPresence> = presenceByDevice

    fun evaluate(deviceId: String, identityKey: String): TrustEvaluation {
        val pinned = trust.identityKey(deviceId) ?: return TrustEvaluation.UNKNOWN
        return if (pinned == identityKey) TrustEvaluation.TRUSTED else TrustEvaluation.IDENTITY_MISMATCH
    }

    /** Creates or refreshes a pairwise trust record. Never rebinds a deviceId to another key. */
    fun remember(deviceId: String, name: String, identityKey: String): Boolean {
        if (evaluate(deviceId, identityKey) == TrustEvaluation.IDENTITY_MISMATCH) return false
        if (trust.isRevocationPending(deviceId)) return false // finish the Forget first (N4)
        trust.save(deviceId, name, identityKey)
        return true
    }

    /** lastSeen plus the discovery hints for this deviceId; hints never change the identity. */
    fun recordConnection(deviceId: String, name: String, atMillis: Long): Boolean {
        val hints = presenceByDevice[deviceId]
        return trust.updateMetadata(deviceId, name, hints?.platform, hints?.deviceType, hints?.protocolVersion, atMillis)
    }

    /** N4: true only when the pin and all its stored metadata are durably gone. */
    fun forget(deviceId: String): Boolean = trust.remove(deviceId)

    fun hasStoredState(deviceId: String): Boolean = trust.hasStoredState(deviceId)

    /** RECOVERY ONLY (see AndroidTrustRegistry). */
    fun allStoredIdsForRecovery(): Set<String> = trust.allStoredIdsForRecovery()
    fun removeAllStoredForRecovery(): Boolean = trust.removeAllStoredForRecovery()

    /** The trusted ids read from the persisted store now (not the cache); null if that read failed. */
    fun readTrustedIdsFromStore(): Set<String>? = trust.readTrustedIdsFromStore()

    /** QR Pairing v1 (§6.4): the pin with the same UUID value, and the compare-and-set write. */
    fun pinnedMatchingUuid(deviceId: String): TrustRecord? = trust.storedIdMatchingUuid(deviceId)?.let(trust::record)

    fun replacePin(deviceId: String, expectedKey: String?, identityKey: String, name: String, nowMillis: Long): PinWriteResult =
        trust.replacePin(deviceId, expectedKey, identityKey, name, nowMillis)

    fun updatePresence(presence: Map<String, PeerPresence>) {
        presenceByDevice = presence
    }

    fun endpoints(deviceId: String): List<PeerEndpoint> = presenceByDevice[deviceId]?.endpoints.orEmpty()
}

// endregion

// region Sessions

internal enum class PeerSessionPhase { CONNECTING, VERIFYING, CONNECTED }

internal enum class PeerConnectionState { OFFLINE, CONNECTING, VERIFYING, CONNECTED }

internal enum class PeerIdentifyResult {
    IDENTIFIED,
    /** Another session already owns this deviceId; the new one must be closed. */
    REJECTED_DUPLICATE,
    /** The socket claims to be this device. */
    REJECTED_SELF,
    /** The session was already identified as a different device. */
    REJECTED_IDENTITY_CHANGE,
    /** Not a session this manager knows (already removed). */
    REJECTED_UNKNOWN,
}

internal data class IdentifyOutcome<S>(val result: PeerIdentifyResult, val displaced: S?)

data class ConnectedPeer(val deviceId: String, val order: Int)

/**
 * Owns which session belongs to which device. One session per deviceId; any number of devices.
 * Thread-safe: each session's read loop runs on its own coroutine. Never touches I/O.
 */
internal class PeerSessionManager<S : Any>(val localDeviceId: String) {
    private class Entry<S>(
        val session: S,
        val initiatedLocally: Boolean,
        var phase: PeerSessionPhase,
        var capabilities: Map<String, Boolean>? = null,
        var connectionOrder: Int? = null,
    )

    private class Pending<S>(val session: S, val initiatedLocally: Boolean, val expectedDeviceId: String?)

    private val entries = linkedMapOf<String, Entry<S>>()
    private val pending = mutableListOf<Pending<S>>()
    private var nextConnectionOrder = 0

    /** A socket that has not yet identified its device (accepted, or dialled before the answer). */
    @Synchronized
    fun addPending(session: S, initiatedLocally: Boolean, expectedDeviceId: String?) {
        if (containsLocked(session)) return
        pending += Pending(session, initiatedLocally, expectedDeviceId)
    }

    /**
     * Binds a session to the deviceId it announced. Duplicate protection is scoped to that
     * deviceId: a connected session always wins; while both are still handshaking, the connection
     * initiated by the lower deviceId wins on both sides, so a simultaneous dial converges instead
     * of tearing down both. `displaced` is a losing session the caller must close.
     */
    @Synchronized
    fun identify(session: S, deviceId: String): IdentifyOutcome<S> {
        deviceIdLocked(session)?.let {
            return IdentifyOutcome(if (it == deviceId) PeerIdentifyResult.IDENTIFIED else PeerIdentifyResult.REJECTED_IDENTITY_CHANGE, null)
        }
        val index = pending.indexOfFirst { it.session === session }
        if (index < 0) return IdentifyOutcome(PeerIdentifyResult.REJECTED_UNKNOWN, null)
        if (deviceId == localDeviceId) return IdentifyOutcome(PeerIdentifyResult.REJECTED_SELF, null)
        val candidate = pending[index]
        var displaced: S? = null
        entries[deviceId]?.let { existing ->
            // The rule is shared with the TLS registry (ConnectionArbitration); for V1 the candidate is never established yet.
            if (!ConnectionArbitration.candidateReplaces(
                    localDeviceId, deviceId,
                    existing = ConnectionArbitration.Side(existing.initiatedLocally, established = existing.phase == PeerSessionPhase.CONNECTED),
                    candidate = ConnectionArbitration.Side(candidate.initiatedLocally, established = false),
                )
            ) {
                return IdentifyOutcome(PeerIdentifyResult.REJECTED_DUPLICATE, null)
            }
            displaced = existing.session
        }
        pending.removeAt(index)
        entries[deviceId] = Entry(session, candidate.initiatedLocally, PeerSessionPhase.CONNECTING)
        return IdentifyOutcome(PeerIdentifyResult.IDENTIFIED, displaced)
    }

    @Synchronized
    fun setPhase(phase: PeerSessionPhase, session: S): Boolean {
        val entry = entryLocked(session) ?: return false
        entry.phase = phase
        return true
    }

    @Synchronized
    fun markConnected(session: S): Boolean {
        val entry = entryLocked(session) ?: return false
        entry.phase = PeerSessionPhase.CONNECTED
        if (entry.connectionOrder == null) entry.connectionOrder = nextConnectionOrder++
        return true
    }

    /** Stores the capabilities this peer negotiated (its features.update). Per session, never shared. */
    @Synchronized
    fun setCapabilities(capabilities: Map<String, Boolean>, session: S): Boolean {
        val entry = entryLocked(session) ?: return false
        entry.capabilities = capabilities
        return true
    }

    /**
     * Removes exactly this session object. A rejected duplicate never removes the live session
     * registered for the same deviceId. Returns the device this session was for: its identified
     * deviceId, or the target of a still-pending dial. Null if it was already removed.
     */
    @Synchronized
    fun remove(session: S): String? {
        val index = pending.indexOfFirst { it.session === session }
        if (index >= 0) return pending.removeAt(index).expectedDeviceId
        val id = deviceIdLocked(session) ?: return null
        entries.remove(id)
        return id
    }

    @Synchronized fun contains(session: S): Boolean = containsLocked(session)
    @Synchronized fun deviceId(session: S): String? = deviceIdLocked(session)
    @Synchronized fun session(deviceId: String): S? = entries[deviceId]?.session
    @Synchronized fun phase(session: S): PeerSessionPhase? = entryLocked(session)?.phase
    @Synchronized fun capabilities(deviceId: String): Map<String, Boolean>? = entries[deviceId]?.capabilities

    @Synchronized
    fun state(deviceId: String): PeerConnectionState = when (entries[deviceId]?.phase) {
        null -> PeerConnectionState.OFFLINE
        PeerSessionPhase.CONNECTING -> PeerConnectionState.CONNECTING
        PeerSessionPhase.VERIFYING -> PeerConnectionState.VERIFYING
        PeerSessionPhase.CONNECTED -> PeerConnectionState.CONNECTED
    }

    /** Connected devices in the order they connected (the routing fallback order). */
    @Synchronized
    fun connectedInOrder(): List<ConnectedPeer> = entries.mapNotNull { (id, entry) ->
        if (entry.phase == PeerSessionPhase.CONNECTED) entry.connectionOrder?.let { ConnectedPeer(id, it) } else null
    }.sortedBy { it.order }

    /** A device with a session, or an outgoing dial still waiting for its answer. */
    @Synchronized
    fun isBusy(deviceId: String): Boolean = entries.containsKey(deviceId) || pending.any { it.expectedDeviceId == deviceId }

    @Synchronized
    fun verifyingSession(): S? = entries.values.firstOrNull { it.phase == PeerSessionPhase.VERIFYING }?.session

    @Synchronized fun identifiedSessions(): List<S> = entries.values.map { it.session }
    @Synchronized fun pendingSessions(): List<S> = pending.map { it.session }

    /**
     * MD-1 addressing: the session of this device only while it is connected (authenticated).
     * Never falls back to another device and never consults the routed (active) peer.
     */
    @Synchronized
    fun connectedSession(deviceId: String): S? =
        entries[deviceId]?.takeIf { it.phase == PeerSessionPhase.CONNECTED }?.session

    /**
     * MD-1 receive identity: the device a message on this session comes from, only while the
     * session is connected. Pending or handshaking sessions have no sender identity yet.
     */
    @Synchronized
    fun connectedDeviceId(session: S): String? =
        deviceIdLocked(session)?.takeIf { entries[it]?.phase == PeerSessionPhase.CONNECTED }

    /**
     * MD-1 addressed delivery: hands exactly the connected session of [deviceId] to [deliver]
     * (outside the lock). False, with nothing delivered, when that device is not connected.
     */
    fun deliver(deviceId: String, deliver: (S) -> Boolean): Boolean {
        val session = connectedSession(deviceId) ?: return false
        return deliver(session)
    }

    private fun containsLocked(session: S) = pending.any { it.session === session } || entryLocked(session) != null
    private fun entryLocked(session: S) = entries.values.firstOrNull { it.session === session }
    private fun deviceIdLocked(session: S) = entries.entries.firstOrNull { it.value.session === session }?.key
}

/**
 * Accepts every incoming connection on its own coroutine, so one peer's long-lived session never
 * blocks another peer from connecting (the previous loop served one socket at a time).
 */
internal fun acceptConnections(
    server: ServerSocket,
    scope: CoroutineScope,
    onFailure: (Throwable) -> Unit = {},
    handle: (Socket) -> Unit,
) {
    scope.launch {
        while (!server.isClosed) {
            val socket = try {
                server.accept()
            } catch (error: java.io.IOException) {
                if (!server.isClosed) onFailure(error)
                break
            }
            scope.launch {
                // One peer's socket failing must never take down the process or other sessions.
                runCatching { handle(socket) }.onFailure { runCatching { socket.close() } }
            }
        }
    }
}

/**
 * One serial writer per session. Writes fanned out to several peers are queued here instead of
 * being written one after another on the caller's thread, so a peer that stops reading (zero TCP
 * window) can only ever block its own queue - never another session's writes or the caller.
 * Writes of one session stay in order and never overlap.
 */
internal class SessionWriter(private val scope: CoroutineScope) {
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val dispatcher = kotlinx.coroutines.Dispatchers.IO.limitedParallelism(1)

    fun enqueue(write: () -> Unit) {
        scope.launch(dispatcher) { runCatching(write) }
    }
}

// endregion

// region Routing compatibility seam

enum class DeviceRoutingMode(val key: String) {
    /** Several devices may be connected; one is selected for today's single-peer features. */
    SINGLE_ACTIVE("singleActive"),
    /**
     * Several devices may be active. Features will route by deviceId once they are migrated;
     * until then the legacy single-peer features still read activePeer.
     */
    MULTIPLE_ACTIVE("multipleActive"),
    ;

    companion object {
        fun fromKey(key: String?): DeviceRoutingMode = entries.firstOrNull { it.key == key } ?: SINGLE_ACTIVE
    }
}

object DeviceRouting {
    /**
     * The device today's single-peer features use. A pure function of the connected sessions and
     * the user's explicit choice: it never changes trust, capabilities or connection state.
     * The Mac the user chose for these features if connected, otherwise the earliest-connected device.
     * Phone alerts never come from here: they follow the attention Mac (Attention.kt).
     */
    @Suppress("UNUSED_PARAMETER")
    fun activePeer(mode: DeviceRoutingMode, legacyFeaturesDeviceId: String?, connected: List<ConnectedPeer>): String? {
        // Both modes select the same legacy peer until features route by deviceId themselves.
        if (legacyFeaturesDeviceId != null && connected.any { it.deviceId == legacyFeaturesDeviceId }) return legacyFeaturesDeviceId
        return connected.minByOrNull { it.order }?.deviceId
    }
}

// endregion

// region Device directory (MD-1)

/**
 * Platform hint of a device. Comes from discovery adverts or the trust record's metadata, so it is
 * descriptive only: it may decide what is *offered*, never who is trusted or what is authorized.
 */
enum class DevicePlatform(val key: String) {
    ANDROID("android"),
    MACOS("macos"),
    UNKNOWN("unknown"),
    ;

    companion object {
        fun fromHint(hint: String?): DevicePlatform =
            entries.firstOrNull { it != UNKNOWN && it.key == hint?.lowercase() } ?: UNKNOWN
    }
}

/** Device kind hint (TXT `type` / trust metadata). Descriptive only, like [DevicePlatform]. */
enum class DeviceKind(val key: String) {
    PHONE("phone"),
    TABLET("tablet"),
    COMPUTER("computer"),
    UNKNOWN("unknown"),
    ;

    companion object {
        fun fromHint(hint: String?): DeviceKind =
            entries.firstOrNull { it != UNKNOWN && it.key == hint?.lowercase() } ?: UNKNOWN
    }
}

/**
 * What a device appears to be: platform + kind, and the roles derived from them. Never identity,
 * trust or authorization; used only to decide what Bridgey offers.
 */
data class DeviceProfile(val platform: DevicePlatform, val kind: DeviceKind) {
    /** The device that owns a cellular line (places and receives phone calls): an Android phone. */
    val ownsCellularLine: Boolean get() = platform == DevicePlatform.ANDROID && kind == DeviceKind.PHONE
}

/**
 * One device as routing and UI see it. A read-only projection of Trust (name, metadata), Presence
 * (hints) and the session table (state, capabilities); never a source of truth.
 */
internal data class DeviceDirectoryEntry(
    val deviceId: String,
    val name: String,
    val isTrusted: Boolean,
    val connection: PeerConnectionState,
    /**
     * The peer's last features.update for the current session (key present = the peer's software
     * knows the feature, value = the peer grants it to us). Null until it arrives.
     */
    val capabilities: Map<String, Boolean>?,
    val platform: DevicePlatform,
    val kind: DeviceKind,
    /** The device today's single-peer features use (activePeer). Routing only. */
    val isRouted: Boolean,
) {
    val profile: DeviceProfile get() = DeviceProfile(platform, kind)
}

internal object DeviceDirectory {
    data class TrustedDevice(val deviceId: String, val name: String, val platform: String?, val deviceType: String?)

    /**
     * Every trusted device plus every connected device, sorted by name. Metadata recorded on an
     * authenticated connection wins over live discovery hints (anyone can advertise those); the
     * session's announced name wins over the stored name.
     */
    fun entries(
        trusted: List<TrustedDevice>,
        presence: Map<String, PeerPresence>,
        connectedNames: Map<String, String>,
        state: (String) -> PeerConnectionState,
        capabilities: (String) -> Map<String, Boolean>?,
        routedDeviceId: String?,
    ): List<DeviceDirectoryEntry> {
        val trustedById = trusted.associateBy { it.deviceId }
        return (trustedById.keys + connectedNames.keys).map { id ->
            val record = trustedById[id]
            val hints = presence[id]
            DeviceDirectoryEntry(
                deviceId = id,
                name = connectedNames[id] ?: record?.name ?: hints?.name ?: "${ProductName.DISPLAY} device",
                isTrusted = record != null,
                connection = state(id),
                capabilities = capabilities(id),
                platform = DevicePlatform.fromHint(record?.platform ?: hints?.platform),
                kind = DeviceKind.fromHint(record?.deviceType ?: hints?.deviceType),
                isRouted = id == routedDeviceId,
            )
        }.sortedWith(compareBy({ it.name.lowercase() }, { it.deviceId }))
    }
}

// endregion

// region Per-device lifecycle (MD-1)

/** Per-device lifecycle events for code that keeps per-device state. Explicit methods, no bus. */
interface PeerLifecycleObserver {
    fun sessionStarted(deviceId: String) {}
    fun sessionEnded(deviceId: String) {}
    /** The local grant for this device or the peer's grant to us (features.update) changed. */
    fun authorizationChanged(deviceId: String) {}
}

/**
 * Emits per-device lifecycle events, driven by the session table. Events are bound to the session
 * object: [sessionEnded] is emitted only by the session whose [sessionStarted] was emitted, exactly
 * once, so an old session ending can never end a newer one and one device never ends another. If a
 * device's previous session was never reported ended, starting a new one reports it first.
 *
 * Thread-safe and serialized: sessions start and end on different threads (confirm coroutine, read
 * loops, UI), so every check and every notification runs under one lock, in order. Observers are
 * called on the emitting thread and must not block; an observer that throws never breaks the Core
 * or other observers. Observers are held strongly: remove them when their owner goes away.
 */
class PeerLifecycle {
    private val observers = java.util.concurrent.CopyOnWriteArrayList<PeerLifecycleObserver>()
    private val lock = Any()
    private val startedSessions = mutableMapOf<String, Any>()

    fun addObserver(observer: PeerLifecycleObserver) {
        observers.addIfAbsent(observer)
    }

    fun removeObserver(observer: PeerLifecycleObserver) {
        observers -= observer
    }

    fun startedDeviceIds(): Set<String> = synchronized(lock) { startedSessions.keys.toSet() }

    /** [isCurrent] must confirm, under this lock, that [session] is still the connected session of [deviceId]. */
    fun sessionStarted(deviceId: String, session: Any, isCurrent: () -> Boolean = { true }) {
        synchronized(lock) {
            if (!isCurrent() || startedSessions[deviceId] === session) return
            if (startedSessions.containsKey(deviceId)) notify { it.sessionEnded(deviceId) }
            startedSessions[deviceId] = session
            notify { it.sessionStarted(deviceId) }
        }
    }

    fun sessionEnded(deviceId: String, session: Any) {
        synchronized(lock) {
            if (startedSessions[deviceId] !== session) return
            startedSessions.remove(deviceId)
            notify { it.sessionEnded(deviceId) }
        }
    }

    fun authorizationChanged(deviceIds: Set<String>) {
        synchronized(lock) { deviceIds.sorted().forEach { id -> notify { it.authorizationChanged(id) } } }
    }

    private inline fun notify(event: (PeerLifecycleObserver) -> Unit) {
        observers.forEach { observer -> runCatching { event(observer) } }
    }
}

internal object DeviceAuthorization {
    /**
     * Devices whose local grants changed between two settings snapshots. A global change affects
     * every device in [devices]; a per-device change affects only that device. Devices outside
     * [devices] (e.g. just forgotten) are never reported.
     */
    fun <F> changedDevices(
        oldGlobal: Map<F, Boolean>,
        newGlobal: Map<F, Boolean>,
        oldPerDevice: Map<String, Map<F, Boolean>>,
        newPerDevice: Map<String, Map<F, Boolean>>,
        devices: Set<String>,
    ): Set<String> {
        if (oldGlobal != newGlobal) return devices
        return (oldPerDevice.keys + newPerDevice.keys).filterTo(mutableSetOf()) {
            it in devices && oldPerDevice[it] != newPerDevice[it]
        }
    }
}

// endregion

// region Reconnect / features.update

internal object ReconnectPlanner {
    /**
     * Trusted, discovered devices without a session or dial in flight. Per pair the lower deviceId
     * dials (the higher one accepts); no platform takes part in the decision.
     */
    fun discoveryDialTargets(
        localDeviceId: String,
        trustedDeviceIds: Set<String>,
        presence: Map<String, PeerPresence>,
        endpointIndex: (String) -> Int = { 0 },
        isBusy: (String) -> Boolean,
    ): List<Pair<String, PeerEndpoint>> = presence.keys.sorted().mapNotNull { id ->
        if (id !in trustedDeviceIds || localDeviceId >= id || isBusy(id)) return@mapNotNull null
        // Retries rotate through a device's endpoints, so a stale advert cannot pin every attempt.
        val endpoints = presence.getValue(id).endpoints
        if (endpoints.isEmpty()) null else id to endpoints[endpointIndex(id).mod(endpoints.size)]
    }
}

internal object PeerFeatureState {
    /**
     * The real local feature state for one peer. Every connected session receives this, active or
     * not: inactivity is routing, never a capability.
     */
    fun payload(deviceId: String, isEnabled: (BridgeyFeature, String) -> Boolean): Map<String, Boolean> =
        BridgeyFeature.entries.associate { it.key to isEnabled(it, deviceId) }
}

// endregion

/**
 * What a `pairing.confirm` may do to trust. A pin changes only by a local, explicit action: Forget here,
 * or Reset identity on the device whose own key was lost (docs/SECURITY_STATUS.md §C.3). A paired device
 * proving another key is blocked, and nothing else happens: no prompt, no code, no replacement, whatever
 * the peer sends. Mirror of the Mac's ConfirmGate.
 */
internal enum class ConfirmOutcome {
    /** The pinned key again (reconnect), or an unknown device (first pairing, pinned on completion). */
    ACCEPT,
    /** Not this session's device, or not authenticated: closed, nothing recorded. */
    REJECT,
    /** This session's device proved a key other than its pin: closed and listed as blocked. */
    BLOCKED,
}

internal object ConfirmGate {
    /**
     * [sessionDeviceId] is the device the session identified (bound to the signed transcript);
     * [authenticated] means the proof and the signature verify with the presented key. A deviceId that
     * only appears in the confirm is never used to record anything (review N2). QR Pairing v1 §8.2
     * item 6: an unknown device is rejected in every legacy confirm (a pin forgotten meanwhile included,
     * QR review 2 N1); new pairings exist only over QR.
     */
    fun decide(
        sessionDeviceId: String,
        confirmDeviceId: String,
        evaluation: TrustEvaluation,
        authenticated: Boolean,
    ): ConfirmOutcome = when {
        confirmDeviceId != sessionDeviceId || !authenticated -> ConfirmOutcome.REJECT
        evaluation == TrustEvaluation.IDENTITY_MISMATCH -> ConfirmOutcome.BLOCKED
        evaluation == TrustEvaluation.UNKNOWN -> ConfirmOutcome.REJECT
        else -> ConfirmOutcome.ACCEPT
    }
}

/**
 * Whether both devices treat a handshake the same way, from the `paired` each declares in its offer or
 * answer ("I hold a pin for you"). A code is shown only for a pairing that is new on BOTH devices, so it
 * always appears on both screens; a device confirms automatically only a device that still has the
 * pairing too. The declaration is unauthenticated: it can only stop a handshake, never show a code,
 * confirm anything or change trust. Absent (an older build): today's behaviour. Mirror of the Mac's.
 */
internal enum class PairingAgreement {
    RECONNECT,
    NEW_PAIRING,
    /** Pinned here, but the device no longer has a pairing with this one (it forgot it or reset). */
    FORGOTTEN_THERE,
    /** Unknown here, but the device still has an old pairing with this one: it would confirm without a code. */
    STILL_PAIRED_THERE,
    ;

    companion object {
        fun decide(pinnedHere: Boolean, peerSaysPaired: Boolean?): PairingAgreement = when {
            pinnedHere && peerSaysPaired == false -> FORGOTTEN_THERE
            !pinnedHere && peerSaysPaired == true -> STILL_PAIRED_THERE
            pinnedHere -> RECONNECT
            else -> NEW_PAIRING
        }
    }
}

/**
 * When a session whose confirms are both verified becomes connected: once the device's encrypted feature
 * state arrives (a device that refuses this one's key never sends it, so it never shows up as connected),
 * or after a short grace for a device that sends none. The grace is UX only: it decides nothing about
 * trust, which is settled by the verified confirms before this gate is reached. Every transition takes
 * the gate's lock, so a feature state racing the user's confirm is never lost. Mirror of the Mac's.
 */
internal class CompletionGate {
    enum class Step { NONE, HOLD, COMPLETE }

    private var completed = false
    private var holding = false
    private var peerAccepted = false

    @Synchronized fun isHolding(): Boolean = holding

    /** Both confirms are verified (called again on every later event). */
    @Synchronized fun bothConfirmed(): Step = when {
        completed -> Step.NONE
        !peerAccepted -> if (holding) Step.NONE else { holding = true; Step.HOLD }
        else -> { completed = true; Step.COMPLETE }
    }

    /** The device's feature state arrived. True when a held session is released (complete it now). */
    @Synchronized fun peerFeatureState(): Boolean {
        peerAccepted = true
        return holding.also { holding = false }
    }

    /** The grace for the feature state passed. True when a held session is released. */
    @Synchronized fun graceExpired(): Boolean = if (holding) peerFeatureState() else false
}
