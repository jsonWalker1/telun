package dev.telun.core.discovery

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.SystemClock
import android.util.Log
import java.net.InetAddress
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

class NsdDiscoveryService(
    context: Context,
    private var identity: LocalDiscoveryIdentity,
    private val servicePort: Int = DEFAULT_PORT,
) : DiscoveryService {
    private val nsd = context.applicationContext.getSystemService(NsdManager::class.java)
    private val wifiManager = context.applicationContext.getSystemService(WifiManager::class.java)
    private val connectivityManager = context.applicationContext.getSystemService(ConnectivityManager::class.java)
    private val found = ConcurrentHashMap<String, DiscoveredPeer>()
    private val mutablePeers = MutableStateFlow<List<DiscoveredPeer>>(emptyList())
    override val peers: StateFlow<List<DiscoveredPeer>> = mutablePeers.asStateFlow()
    private var running = false
    private var lastRestartElapsedMs = 0L

    // mDNS browsing has no notion of "the network changed" — after a real interface swap (Wi-Fi
    // drop/reconnect, roam to a different network), NsdManager keeps browsing on its own internal
    // backoff schedule instead of immediately re-querying, which can leave a phone that regains
    // Wi-Fi in the background silently undiscoverable for many minutes until that schedule happens
    // to line up. Restarting discovery on every "network available" event forces an immediate
    // fresh query instead of waiting on that backoff.
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            Log.i(TAG, "DISCOVERY network available, restarting discovery")
            restartNsd()
        }
    }

    // Without this, the Wi-Fi radio can silently drop incoming mDNS multicast packets to save
    // power (observed in practice: our own service registers fine, but the peer's advertisement
    // is never received — most reliably reproduced right after a device reboot or Wi-Fi
    // reassociation). NsdManager does not acquire this on the app's behalf.
    private var multicastLock: WifiManager.MulticastLock? = null

    // NSD SELF-HEALING (2026-10-01): every registration/browse cycle uses FRESH listener instances,
    // tagged with a generation. NsdManager tears down a stopped listener asynchronously and refuses
    // to reuse an instance until then ("listener already in use"); reusing the same two listeners
    // across a restart made the new registration fail while the old one was still being torn
    // down, leaving the phone neither published nor browsing until the app restarted (reproduced
    // live on a Wi-Fi off/on: "browse start failed: listener already in use" followed 14 ms later
    // by "browsing stopped" + "service unpublished", then no reconnect for 8+ minutes). Callbacks
    // from an older generation are ignored; any failure or unexpected stop of the CURRENT
    // generation schedules a retry with backoff instead of giving up.
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private var generation = 0
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var registeredGeneration = -1
    private var browsingGeneration = -1
    private var retryAttempt = 0
    private val retryRunnable = Runnable { restartNsd(reason = "retry", force = true) }
    private val deferredRestartRunnable = Runnable { restartNsd(reason = "deferred network change", force = true) }
    private val beginRunnable = Runnable { beginNsd() }

    private fun newRegistrationListener(gen: Int) = object : NsdManager.RegistrationListener {
        override fun onServiceRegistered(info: NsdServiceInfo) {
            Log.i(TAG, "DISCOVERY service published name=${info.serviceName}")
            onCycleHealthy(gen, registered = true)
        }
        override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {
            Log.w(TAG, "DISCOVERY publish failed code=$errorCode")
            onCycleFailed(gen, "publish failed code=$errorCode")
        }
        override fun onServiceUnregistered(info: NsdServiceInfo) {
            Log.i(TAG, "DISCOVERY service unpublished")
            onCycleFailed(gen, "service unpublished unexpectedly")
        }
        override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {
            Log.w(TAG, "DISCOVERY unpublish failed code=$errorCode")
        }
    }

    private fun newDiscoveryListener(gen: Int) = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(type: String) {
            Log.i(TAG, "DISCOVERY browsing started")
            onCycleHealthy(gen, registered = false)
        }
        override fun onDiscoveryStopped(type: String) {
            Log.i(TAG, "DISCOVERY browsing stopped")
            onCycleFailed(gen, "browsing stopped unexpectedly")
        }
        override fun onStartDiscoveryFailed(type: String, errorCode: Int) {
            Log.w(TAG, "DISCOVERY browse start failed code=$errorCode")
            onCycleFailed(gen, "browse start failed code=$errorCode")
        }
        override fun onStopDiscoveryFailed(type: String, errorCode: Int) {
            Log.w(TAG, "DISCOVERY browse stop failed code=$errorCode")
        }
        override fun onServiceFound(info: NsdServiceInfo) {
            if (info.serviceName == registeredServiceName) return
            browsed[info.serviceName] = info
            resolve(info)
        }
        override fun onServiceLost(info: NsdServiceInfo) {
            browsed.remove(info.serviceName)
            found.remove(info.serviceName)
            emitPeers()
            Log.i(TAG, "DISCOVERY peer lost service=${info.serviceName}")
        }
    }

    private val registeredServiceName = "Telun-${identity.deviceId.take(8)}"

    /** Every service browsing reported, to resolve again (refresh); a resolve alone never repeats. */
    private val browsed = java.util.concurrent.ConcurrentHashMap<String, NsdServiceInfo>()
    private var lastRefreshElapsedMs = 0L

    /**
     * TLN-0018: a Mac that got a new address (Wi-Fi rejoined, new DHCP lease) keeps its service, so
     * browsing reports nothing and the phone dialled the old address for good (EHOSTUNREACH). A
     * failed dial asks for this: every known service is resolved again, at most every 10 s.
     */
    @Synchronized
    override fun refresh() {
        val now = SystemClock.elapsedRealtime()
        if (!running || now - lastRefreshElapsedMs < REFRESH_MIN_INTERVAL_MS) return
        lastRefreshElapsedMs = now
        Log.i(TAG, "DISCOVERY refresh: resolving ${browsed.size} service(s) again")
        browsed.values.forEach(::resolve)
    }

    @Synchronized
    override fun start() {
        if (running) return
        running = true
        retryAttempt = 0
        runCatching {
            wifiManager?.createMulticastLock("telun-discovery")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        }.onSuccess { multicastLock = it }
            .onFailure { Log.w(TAG, "DISCOVERY could not acquire multicast lock: ${it.message}") }
        runCatching {
            connectivityManager?.registerNetworkCallback(
                NetworkRequest.Builder()
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                    .build(),
                networkCallback,
            )
        }.onFailure { Log.w(TAG, "DISCOVERY could not register network callback: ${it.message}") }
        // registerNetworkCallback delivers an immediate onAvailable for a network that is already
        // up (the common cold-start case). Seeding the debounce window makes that callback defer to
        // the end of the window instead of tearing down this brand-new registration at once.
        lastRestartElapsedMs = SystemClock.elapsedRealtime()
        beginNsd()
    }

    @Synchronized
    override fun stop() {
        resolves.clear()
        resolveTimeout?.let(handler::removeCallbacks)
        resolveTimeout = null
        if (!running) return
        running = false
        handler.removeCallbacks(retryRunnable)
        handler.removeCallbacks(deferredRestartRunnable)
        handler.removeCallbacks(beginRunnable)
        runCatching { connectivityManager?.unregisterNetworkCallback(networkCallback) }
        tearDownCurrentCycle()
        runCatching { multicastLock?.release() }
        multicastLock = null
        found.clear()
        browsed.clear()
        emitPeers()
    }

    /** Re-issues registration + browse against whatever network is current, with fresh listeners.
     * Network changes inside the debounce window are deferred to its end, never dropped. */
    @Synchronized
    private fun restartNsd(reason: String = "network available", force: Boolean = false) {
        if (!running) return
        val now = SystemClock.elapsedRealtime()
        val sinceLast = now - lastRestartElapsedMs
        if (!force && sinceLast < RESTART_DEBOUNCE_MS) {
            handler.removeCallbacks(deferredRestartRunnable)
            handler.postDelayed(deferredRestartRunnable, RESTART_DEBOUNCE_MS - sinceLast)
            return
        }
        lastRestartElapsedMs = now
        handler.removeCallbacks(retryRunnable)
        handler.removeCallbacks(deferredRestartRunnable)
        Log.i(TAG, "DISCOVERY restarting ($reason)")
        tearDownCurrentCycle()
        found.clear()
        emitPeers()
        // Fresh listeners can never collide with the old ones; the short pause only gives the
        // asynchronous unregister time to finish so the service keeps its exact mDNS name.
        handler.removeCallbacks(beginRunnable)
        handler.postDelayed(beginRunnable, REREGISTER_DELAY_MS)
    }

    /** Stops the current cycle. Bumping the generation first makes its stop callbacks "old". */
    private fun tearDownCurrentCycle() {
        generation++
        registrationListener?.let { listener -> runCatching { nsd.unregisterService(listener) } }
        discoveryListener?.let { listener -> runCatching { nsd.stopServiceDiscovery(listener) } }
        registrationListener = null
        discoveryListener = null
    }

    @Synchronized
    private fun beginNsd() {
        if (!running) return
        tearDownCurrentCycle()
        val gen = generation
        val info = NsdServiceInfo().apply {
            serviceName = registeredServiceName
            serviceType = SERVICE_TYPE
            port = servicePort
            setAttribute("id", identity.deviceId)
            setAttribute("name", identity.deviceName.take(64))
            setAttribute("version", PROTOCOL_VERSION.toString())
            setAttribute("platform", "android")
            identity.deviceType?.let { setAttribute("type", it) } // additive hint; older peers ignore unknown keys
        }
        val registration = newRegistrationListener(gen).also { registrationListener = it }
        val browse = newDiscoveryListener(gen).also { discoveryListener = it }
        runCatching { nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, registration) }
            .onFailure {
                Log.w(TAG, "DISCOVERY publish start failed: ${it.message}")
                onCycleFailed(gen, "publish start threw")
            }
        runCatching { nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, browse) }
            .onFailure {
                Log.w(TAG, "DISCOVERY browse start failed: ${it.message}")
                onCycleFailed(gen, "browse start threw")
            }
    }

    @Synchronized
    private fun onCycleHealthy(gen: Int, registered: Boolean) {
        if (gen != generation) return
        if (registered) registeredGeneration = gen else browsingGeneration = gen
        if (registeredGeneration == gen && browsingGeneration == gen) {
            retryAttempt = 0
            handler.removeCallbacks(retryRunnable)
        }
    }

    /** A failure or unexpected stop of the CURRENT cycle: never give up while running. */
    @Synchronized
    private fun onCycleFailed(gen: Int, reason: String) {
        if (!running || gen != generation) return
        val delay = discoveryRetryDelayMillis(retryAttempt++)
        Log.w(TAG, "DISCOVERY self-heal: $reason, retrying in ${delay}ms")
        handler.removeCallbacks(retryRunnable)
        handler.postDelayed(retryRunnable, delay)
    }

    @Synchronized
    fun updateDeviceName(value: String) {
        val name = value.trim().take(64).ifBlank { "Android device" }
        if (name == identity.deviceName) return
        val restart = running
        if (restart) stop()
        identity = identity.copy(deviceName = name)
        if (restart) {
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ start() }, 300)
        }
    }

    /**
     * TLN-0013/0014 (Huawei Android 8, Redmi Android 10): before Android 14 NsdManager resolves one
     * service at a time and fails the next with FAILURE_ALREADY_ACTIVE (3) instead of queueing it, so
     * with two Macs on the network one of them was never resolved. Resolves run one at a time here;
     * a busy failure is retried a few times. Each resolve carries a token ([ResolveQueue]): a late
     * callback of a resolve that already timed out must not end the one started after it.
     */
    private val resolves = ResolveQueue<NsdServiceInfo>({ it.serviceName }, RESOLVE_RETRIES)
    /** Timeout of the resolve in flight; a resolve whose callback never comes must not block the queue. */
    private var resolveTimeout: Runnable? = null

    @Synchronized
    private fun resolve(info: NsdServiceInfo) {
        resolves.offer(info)
        pumpResolve()
    }

    @Synchronized
    private fun pumpResolve() {
        if (!running) return
        val (token, next) = resolves.next() ?: return
        val timeout = Runnable { resolveTimedOut(token) }
        resolveTimeout = timeout
        handler.postDelayed(timeout, RESOLVE_TIMEOUT_MS)
        resolveNow(next, token)
    }

    @Synchronized
    private fun resolveTimedOut(token: Long) {
        if (!resolves.timedOut(token)) return
        resolveTimeout = null
        Log.w(TAG, "DISCOVERY resolve timed out")
        pumpResolve()
    }

    @Synchronized
    private fun resolveDone(info: NsdServiceInfo, token: Long, errorCode: Int?) {
        val end = resolves.finished(token, info, busy = errorCode == NsdManager.FAILURE_ALREADY_ACTIVE)
        if (end == ResolveQueue.End.Stale) {
            Log.w(TAG, "DISCOVERY stale resolve callback ignored")
            return
        }
        resolveTimeout?.let(handler::removeCallbacks)
        resolveTimeout = null
        if (end is ResolveQueue.End.Retry) {
            val gen = generation
            handler.postDelayed({ if (running && gen == generation) resolve(info) }, RESOLVE_RETRY_MS * end.attempt) // C-19
        }
        pumpResolve()
    }

    @Suppress("DEPRECATION")
    private fun resolveNow(info: NsdServiceInfo, token: Long) {
        val gen = generation
        val listener = object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "DISCOVERY resolve failed code=$errorCode service=${serviceInfo.serviceName}")
                resolveDone(info, token, errorCode)
            }
            override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                // A late success still carries a valid peer record; only the queue lifecycle is token-gated.
                try {
                    acceptIfCurrent(serviceInfo, gen)
                } finally {
                    resolveDone(info, token, null)
                }
            }
        }
        // The legacy resolver is retained as the minSdk-compatible path; resolves are serialized
        // above (NsdManager does it itself only from Android 14). Discovery hints remain untrusted.
        runCatching { nsd.resolveService(info, listener) }.onFailure {
            Log.w(TAG, "DISCOVERY resolve not started: ${it.javaClass.simpleName}")
            resolveDone(info, token, -1)
        }
    }

    /**
     * Audit C-19: a resolve that ends after its cycle was replaced (a network change restarted NSD and cleared `found`) or
     * after stop() would bring back a peer with its old address, the pattern of TLN-0018; it is dropped.
     */
    @Synchronized
    private fun acceptIfCurrent(info: NsdServiceInfo, gen: Int) {
        if (!running || gen != generation) {
            Log.i(TAG, "DISCOVERY late resolve of an old cycle ignored")
            return
        }
        accept(info)
    }

    private fun accept(info: NsdServiceInfo) {
        val attributes = info.attributes.mapValues { it.value ?: byteArrayOf() }
        val parsed = DiscoveryTxtRecord.parse(info.serviceName, attributes)
        // Our own advert after an mDNS rename ("Telun-xxxx (2)") is recognised by deviceId.
        if (parsed.deviceIdHint == identity.deviceId) return
        val host = resolvedHost(info)
        found[parsed.key] = parsed.copy(host = host?.hostAddress, port = info.port.takeIf { it in 1..65535 }, seenAtMillis = android.os.SystemClock.elapsedRealtime())
        emitPeers()
        Log.i(TAG, "DISCOVERY peer discovered service=${info.serviceName}")
    }

    @Suppress("DEPRECATION")
    private fun resolvedHost(info: NsdServiceInfo): InetAddress? =
        if (Build.VERSION.SDK_INT >= 34) preferredHost(info.hostAddresses) else info.host

    private fun emitPeers() {
        mutablePeers.value = found.values.sortedBy { it.deviceNameHint.lowercase() }
    }

    companion object {
        /**
         * The address to dial among those a resolve returned (API 34+, in no promised order): IPv4, then a routable IPv6, a link-local IPv6 last.
         * Hardware 2026-12-14: the first one was a link-local IPv6 without its interface, which cannot be dialled (ConnectException, QR "can't find").
         */
        internal fun preferredHost(addresses: List<InetAddress>): InetAddress? = addresses.minByOrNull {
            when {
                it is java.net.Inet4Address -> 0
                !it.isLinkLocalAddress -> 1
                else -> 2
            }
        }

        const val SERVICE_TYPE = "_telun._tcp."
        const val DEFAULT_PORT = 42_458
        const val PROTOCOL_VERSION = 1
        private const val TAG = "Telun"
        private const val RESTART_DEBOUNCE_MS = 3_000L
        private const val RESOLVE_RETRIES = 5
        private const val RESOLVE_RETRY_MS = 400L
        private const val RESOLVE_TIMEOUT_MS = 10_000L
        private const val REREGISTER_DELAY_MS = 750L
        private const val REFRESH_MIN_INTERVAL_MS = 10_000L
    }
}

data class LocalDiscoveryIdentity(val deviceId: String, val deviceName: String, val deviceType: String? = null) {
    init { require(runCatching { UUID.fromString(deviceId) }.isSuccess) }
}

/** Backoff for re-establishing NSD after a failure: 2 s, 5 s, 15 s, 30 s, then every 60 s. */
internal fun discoveryRetryDelayMillis(attempt: Int): Long = when {
    attempt <= 0 -> 2_000L
    attempt == 1 -> 5_000L
    attempt == 2 -> 15_000L
    attempt == 3 -> 30_000L
    else -> 60_000L
}
