package dev.telun.android

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.os.SystemClock
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/** Result of handing one message to a BLE link. Nothing is reported as sent unless it was queued whole. */
internal enum class BleSendResult { SENT, NO_LINK, QUEUE_FULL }

/**
 * BLE TRANSPORT (Phase B1, off by default): the phone as BLE peripheral for every trusted Mac.
 * GATT server + advertising (service UUID only, no device name), one connection state per central,
 * the link handshake (BleTransport.kt), at most one authenticated link per trusted deviceId.
 *
 * It never touches sessions, pairing, features or routing: TCP behaves exactly the same whether
 * this runs or not, and nothing routes production traffic to it yet (B1). The only application
 * message is the Mac's link ping (liveness + the explicit test path).
 *
 * Threading: every state change runs on one executor; GATT callbacks hop onto it in order.
 * Diagnostics (category "ble"): `conn` is a per-start ordinal of the central, `session` the first 8
 * characters of the link id, `peer` the trusted deviceId - never a Bluetooth address or payload.
 */
@SuppressLint("MissingPermission") // start() refuses to run without the runtime permissions
internal class BlePeripheral(
    private val context: Context,
    private val identity: BleIdentity,
    /** The pinned identity key of a trusted device (live read), null when it is not trusted. */
    private val trustedKey: (String) -> String?,
    private val diagnostics: TelunDiagnostics,
    /** P5: kinds this phone accepts from a Mac over a link (the BLE table of PeerDelivery). */
    private val acceptedMessageKinds: Set<String> = emptySet(),
    /** P5: an accepted application message from an authenticated Mac (called on the BLE thread). */
    private val onMessage: (deviceId: String, kind: String, plaintext: ByteArray, session: String) -> Unit = { _, _, _, _ -> },
    /** P5: a link became authenticated or ended (called on the BLE thread). */
    private val onLinksChanged: () -> Unit = {},
) {
    private val executor = Executors.newSingleThreadScheduledExecutor { Thread(it, "telun-ble") }
    private val admission = BleAdmission()
    private val links = BleLinkTable<Connection>()
    private val radio = BleRadio()
    /** Keyed by the stack's device handle; the key never leaves this class. */
    private val connections = HashMap<String, Connection>()
    /** MTU of every connected device until it uses our service (removed on disconnect). */
    private val mtus = HashMap<String, Int>()
    /**
     * Centrals we closed or refused whose physical link may linger (measured, test 7): ignored -
     * no new slot, no new handshake - until the stack reports their disconnect or a new connection,
     * at most [BleIgnoredCentrals.ttlMs] (BleLinkLimits.kt).
     */
    private val ignored = BleIgnoredCentrals()
    @Volatile private var running = false
    @Volatile private var gattServer: BluetoothGattServer? = null
    private var txCharacteristic: BluetoothGattCharacteristic? = null
    private var receiverRegistered = false
    private var heartbeat: ScheduledFuture<*>? = null
    private var ordinal = 0

    private class Connection(val device: BluetoothDevice, val key: String, val token: Long, val ordinal: Int) {
        val openedAtMs = SystemClock.elapsedRealtime()
        var mtu = 23
        var notificationsEnabled = false
        val queue = BleNotifyQueue()
        val notifyStats = BleNotifyStats()
        var queueFullReported = false
        var inFlight = false
        var inFlightSinceMs = 0L
        /** C-25: busy answers in a row (the retry backoff) and whether a retry is already scheduled. */
        var busyRetries = 0
        var busyRetryScheduled = false
        val decoder = BleFrameDecoder()
        var handshake: BleResponderHandshake? = null
        var authStartedAtMs = 0L
        var cipher: BleLinkCipher? = null
        var deviceId: String? = null
        @Volatile var linkId: String? = null
        @Volatile var authenticatedAtMs = 0L
        @Volatile var lastReceivedMs = SystemClock.elapsedRealtime()
        var closed = false
        var unknownReported = false
        val session: String? get() = linkId?.take(8)
    }

    /** Onto the BLE executor; after shutdown() late callbacks (binder threads) are dropped, never thrown. */
    private fun post(block: () -> Unit) {
        runCatching { executor.execute(block) }
    }

    private fun later(delayMs: Long, block: () -> Unit) {
        runCatching { executor.schedule(block, delayMs, TimeUnit.MILLISECONDS) }
    }

    private fun record(event: String, outcome: String = "ok", peer: String? = null, session: String? = null,
                       durationMs: Long? = null, data: Map<String, Any?> = emptyMap()) =
        diagnostics.record("ble", event, outcome, peer = peer, durationMs = durationMs, session = session, data = data)

    // region lifecycle

    fun start() = post {
        if (running) return@post
        running = true
        record("started")
        runCatching {
            val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(adapterReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            else @Suppress("UnspecifiedRegisterReceiverFlag") context.registerReceiver(adapterReceiver, filter)
        }.onSuccess { receiverRegistered = true }
        heartbeat = executor.scheduleWithFixedDelay({ runCatching(::checkLinks) }, LIVENESS_CHECK_MS, LIVENESS_CHECK_MS, TimeUnit.MILLISECONDS)
        startBle()
    }

    /**
     * D2: the "Nearby devices" permission was just granted - start BLE now if the transport runs, the
     * same way as when Bluetooth comes on (startBle does nothing when the GATT server is already up).
     */
    fun permissionGranted() = post {
        record("permission", "granted")
        if (running) startBle()
    }

    /** Ends everything BLE; TCP is not affected. Safe to call when not running. */
    fun stop() = post {
        if (!running) return@post
        running = false
        heartbeat?.cancel(false)
        heartbeat = null
        if (receiverRegistered) {
            runCatching { context.unregisterReceiver(adapterReceiver) }
            receiverRegistered = false
        }
        teardownBle("stopped")
        record("stopped")
    }

    /** The device was forgotten (unpaired): its link ends now. */
    fun closeDevice(deviceId: String) = post {
        links.get(deviceId)?.let { close(it, "forgotten") }
    }

    /** Trusted devices with an authenticated link right now. */
    fun linkedDeviceIds(): Set<String> = links.deviceIds()

    /**
     * P2 read-only status (any thread, never waits for the BLE thread): whether the transport runs,
     * whether the GATT server is up (Bluetooth usable), and every authenticated link's times.
     */
    fun status(): BleStatus = BleStatus(
        running = running,
        serving = gattServer != null,
        links = links.snapshot().mapValues { (_, c) ->
            BleLinkStatus(session = c.session ?: "", authenticatedAtMs = c.authenticatedAtMs, lastReceivedMs = c.lastReceivedMs)
        },
    )

    /**
     * Explicit hand-off of one small message to a device's link, for a later phase (no B1 feature
     * calls it). Runs on the BLE executor; never retried here and never on another transport.
     */
    fun send(deviceId: String, message: JSONObject, onResult: (BleSendResult) -> Unit = {}) = post {
        val link = links.get(deviceId)?.takeIf { it.cipher != null && !it.closed }
        onResult(
            when {
                link == null -> BleSendResult.NO_LINK
                enqueueSealed(link, message) -> BleSendResult.SENT
                else -> BleSendResult.QUEUE_FULL
            },
        )
    }

    /** PROD-57: Macs whose link is muted (Disconnected): only the control kinds go over it. Any thread. */
    @Volatile private var mutedDeviceIds: Set<String> = emptySet()

    fun setMuted(deviceIds: Set<String>) { mutedDeviceIds = deviceIds }

    /**
     * P5: one application message to [deviceId]'s authenticated link (async on the BLE thread). False
     * when that Mac has no link now or the message is too large - never another device.
     */
    fun sendMessage(deviceId: String, kind: String, plaintext: ByteArray): Boolean {
        if (deviceId in mutedDeviceIds && kind !in ConnectionModeSync.LINK_CONTROL_KINDS) return false
        if (links.get(deviceId) == null) return false
        val message = BleWire.appMessage(kind, plaintext) ?: return false
        post {
            val link = links.get(deviceId)?.takeIf { it.cipher != null && !it.closed }
            if (link == null) record("message_not_sent", "no_link", peer = deviceId, data = mapOf("kind" to kind))
            else if (!enqueueSealed(link, message)) record("message_not_sent", "queue_full", peer = deviceId, session = link.session, data = mapOf("kind" to kind))
        }
        return true
    }

    /** Chunks still waiting on this Mac's link; null without a link. A bulk sender paces itself by
     *  it, since a full queue closes the link (security review 2026-11-25, S2). */
    fun queuedChunks(deviceId: String): Int? = links.get(deviceId)?.takeIf { it.cipher != null && !it.closed }?.queue?.size()

    /** Terminal: stops and ends the BLE thread (the flag was turned off, or the app stops). */
    fun shutdown() {
        stop()
        runCatching { executor.shutdown() } // queued work (the stop) still runs
    }

    private val adapterReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1)
            post {
                when (radio.onAdapterState(state)) {
                    BleRadio.Action.TEARDOWN -> { record("bluetooth", "off"); teardownBle("bluetooth_off") }
                    BleRadio.Action.RESTART -> { record("bluetooth", "on"); if (running) startBle() }
                    BleRadio.Action.NONE -> Unit
                }
            }
        }
    }

    private fun missingPermission(): Boolean =
        blePermissionsMissing(Build.VERSION.SDK_INT) { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private fun startBle() {
        if (gattServer != null) return
        val manager = context.getSystemService(BluetoothManager::class.java)
        val adapter = manager?.adapter
        val unavailable = when {
            missingPermission() -> "missing_permission"
            adapter == null -> "no_adapter"
            !adapter.isEnabled -> "bluetooth_off" // the adapter receiver starts BLE when it comes on
            else -> null
        }
        if (unavailable != null) {
            record("unavailable", unavailable)
            return
        }
        val server = runCatching { manager!!.openGattServer(context, gattCallback) }.getOrNull() ?: run {
            record("unavailable", "gatt_server_unavailable")
            return
        }
        val service = BluetoothGattService(BleWire.SERVICE_UUID, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        val rx = BluetoothGattCharacteristic(
            BleWire.RX_UUID,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
            BluetoothGattCharacteristic.PERMISSION_WRITE,
        )
        val tx = BluetoothGattCharacteristic(BleWire.TX_UUID, BluetoothGattCharacteristic.PROPERTY_NOTIFY, BluetoothGattCharacteristic.PERMISSION_READ)
        tx.addDescriptor(BluetoothGattDescriptor(BleWire.CCCD_UUID, BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
        service.addCharacteristic(rx)
        service.addCharacteristic(tx)
        server.addService(service)
        gattServer = server
        txCharacteristic = tx
        radio.started()
        advertiseFailures = 0
        startAdvertising(server)
    }

    /**
     * Audit 2026-12-26 C-14: a failed start of advertising (no advertiser yet, an exception, `onStartFailure`) is retried with a
     * backoff for as long as this GATT server runs. It used to be only recorded, and since the server was already open no later
     * `startBle` got past its guard: the phone stayed invisible over Bluetooth until Bluetooth or the app restarted.
     */
    private fun startAdvertising(server: BluetoothGattServer) {
        if (!running || gattServer !== server) return
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .build()
        val data = AdvertiseData.Builder().setIncludeDeviceName(false).addServiceUuid(ParcelUuid(BleWire.SERVICE_UUID)).build()
        val advertiser = context.getSystemService(BluetoothManager::class.java)?.adapter?.bluetoothLeAdvertiser
            ?: return advertisingFailed(server, mapOf("reason" to "no_advertiser"))
        runCatching { advertiser.startAdvertising(settings, data, advertiseCallback) }
            .onFailure { advertisingFailed(server, mapOf("reason" to it.javaClass.simpleName)) }
    }

    private fun advertisingFailed(server: BluetoothGattServer, facts: Map<String, Any?>) {
        val delayMs = bleAdvertiseRetryDelayMs(advertiseFailures++)
        record("advertising", "failed", data = facts + ("retryInMs" to delayMs))
        later(delayMs) { startAdvertising(server) }
    }

    private var advertiseFailures = 0

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings) = post { advertiseFailures = 0; if (running) record("available") }
        override fun onStartFailure(errorCode: Int) = post {
            // Already advertising with this callback: nothing failed.
            if (errorCode == ADVERTISE_FAILED_ALREADY_STARTED) return@post
            gattServer?.let { advertisingFailed(it, mapOf("errorCode" to errorCode)) }
        }
    }

    /** Ends the BLE side: advertising, GATT server, every connection and link (on Bluetooth off or stop). */
    private fun teardownBle(reason: String) {
        val manager = context.getSystemService(BluetoothManager::class.java)
        runCatching { manager?.adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseCallback) }
        connections.values.toList().forEach { close(it, reason, cancel = false) }
        connections.clear()
        mtus.clear()
        ignored.clear()
        admission.clear()
        if (links.takeAll().isNotEmpty()) runCatching(onLinksChanged)
        runCatching { gattServer?.close() }
        gattServer = null
        txCharacteristic = null
        radio.stopped()
    }

    // endregion

    // region GATT callbacks (binder threads -> executor, in order)

    private val gattCallback = object : BluetoothGattServerCallback() {
        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) = post {
            when (newState) {
                BluetoothProfile.STATE_CONNECTED -> onConnected(device)
                BluetoothProfile.STATE_DISCONNECTED -> onDisconnected(device, status)
            }
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) = post {
            mtus[device.address] = mtu
            connections[device.address]?.mtu = mtu
        }

        override fun onDescriptorWriteRequest(
            device: BluetoothDevice, requestId: Int, descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            if (responseNeeded) runCatching { gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null) }
            if (descriptor.uuid != BleWire.CCCD_UUID) return
            val enabled = value?.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == true
            post {
                val connection = if (enabled) admit(device) else connections[device.address]
                connection?.notificationsEnabled = enabled
            }
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice, requestId: Int, characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            val ok = characteristic.uuid == BleWire.RX_UUID && !preparedWrite && offset == 0 && value != null
            if (responseNeeded) {
                runCatching {
                    gattServer?.sendResponse(device, requestId, if (ok) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, 0, null)
                }
            }
            if (!ok) return
            val bytes = value!!.copyOf()
            post { admit(device)?.let { onBytes(it, bytes) } }
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) = post {
            val connection = connections[device.address] ?: return@post
            connection.notifyStats.sent(status == BluetoothGatt.GATT_SUCCESS, SystemClock.elapsedRealtime())
            synchronized(connection) { connection.inFlight = false }
            pump(connection)
        }
    }

    /**
     * The stack reports EVERY LE connection of the phone to every GATT server (watch, earbuds, car).
     * Nothing is done to a device that never touches the Telun service: no slot, no auth timeout,
     * never a cancelConnection. A new connection of a central we track ends its old state only.
     */
    private fun onConnected(device: BluetoothDevice) {
        connections.remove(device.address)?.let { close(it, "replaced_by_reconnect", cancel = false) }
        ignored.remove(device.address)
    }

    /**
     * A central that subscribes to or writes our characteristics: its connection state, admitted
     * now (the 10 s to authenticate start here). At the limit it is refused and disconnected - it
     * is talking to the Telun service, so it is a Telun central or a stranger, never an accessory.
     */
    private fun admit(device: BluetoothDevice): Connection? {
        connections[device.address]?.let { return it }
        if (!running || gattServer == null || ignored.contains(device.address, SystemClock.elapsedRealtime())) return null
        val key = device.address
        val conn = ++ordinal
        val admitted = admission.onConnected(key, SystemClock.elapsedRealtime()) ?: run {
            // The newcomer is refused: no slot holds an unauthenticated connection old enough to evict.
            record("connection_limit", data = mapOf("conn" to conn, "max" to admission.maxConnections))
            ignored.add(key, SystemClock.elapsedRealtime())
            runCatching { gattServer?.cancelConnection(device) }
            return null
        }

        // The admission evicted the oldest unauthenticated connection to make room (SV2-F8).
        admitted.evicted?.let { evicted ->
            val evictedConn = connections[evicted.key]
            if (evictedConn != null && evictedConn.token == evicted.token) {
                close(evictedConn, "evicted_unauthenticated")
                record("connection_evicted", data = mapOf("conn" to evictedConn.ordinal), session = evictedConn.session)
            } else {
                // Defensive: admission and connections are kept in sync today; a mismatch would leave a stuck entry.
                record("connection_evicted", "not_found", data = mapOf("conn" to conn))
            }
        }

        val connection = Connection(device, key, admitted.token, conn).also { it.mtu = mtus[key] ?: 23 }
        connections[key] = connection
        record("connection_opened", data = mapOf("conn" to conn, "mtu" to connection.mtu))
        later(admission.authTimeoutMs) { onAuthTimeout(connection) }
        return connection
    }

    private fun onDisconnected(device: BluetoothDevice, status: Int) {
        mtus.remove(device.address)
        ignored.remove(device.address)
        val connection = connections[device.address] ?: return
        // The stack's own disconnect: separate from a close we requested (that one already recorded its reason).
        close(connection, "disconnected", cancel = false, status = status)
    }

    private fun onAuthTimeout(connection: Connection) {
        if (connection.closed || !admission.onAuthTimeout(connection.key, connection.token)) return
        record("auth_timeout", data = mapOf("conn" to connection.ordinal, "timeoutMs" to admission.authTimeoutMs))
        close(connection, "auth_timeout")
    }

    // endregion

    // region stream and handshake

    private fun onBytes(connection: Connection, bytes: ByteArray) {
        if (connection.closed || !admission.isActive(connection.key, connection.token)) return
        connection.lastReceivedMs = SystemClock.elapsedRealtime()
        val frames = try {
            connection.decoder.push(bytes)
        } catch (e: BleFrameException) {
            record("transport_error", e.reason, peer = connection.deviceId, session = connection.session, data = mapOf("conn" to connection.ordinal))
            close(connection, "protocol_error")
            return
        }
        for (frame in frames) {
            if (connection.closed) return
            onFrame(connection, frame)
        }
    }

    private fun onFrame(connection: Connection, frame: ByteArray) {
        val cipher = connection.cipher
        if (cipher == null) {
            if (frame[0] != BleWire.TYPE_HANDSHAKE) return failHandshake(connection, "unexpected_frame")
            val json = runCatching { JSONObject(String(frame, 1, frame.size - 1, Charsets.UTF_8)) }.getOrNull()
                ?: return failHandshake(connection, "bad_message")
            try {
                when (json.optString("k")) {
                    "ble.offer" -> {
                        if (connection.handshake != null) throw BleHandshakeException("unexpected_offer")
                        val handshake = BleResponderHandshake(identity, trustedKey)
                        connection.handshake = handshake
                        connection.authStartedAtMs = SystemClock.elapsedRealtime()
                        val answer = handshake.onOffer(json)
                        connection.linkId = handshake.currentLinkId
                        record("auth_started", session = connection.session, data = mapOf("conn" to connection.ordinal))
                        if (!enqueue(connection, BleWire.handshake(answer))) failHandshake(connection, "queue_full")
                    }
                    "ble.confirm" -> {
                        val handshake = connection.handshake ?: throw BleHandshakeException("unexpected_confirm")
                        val (deviceId, linkCipher) = handshake.onConfirm(json)
                        // A connection that timed out or was replaced must not come back to life.
                        if (!admission.onAuthenticated(connection.key, connection.token)) throw BleHandshakeException("connection_expired")
                        authenticated(connection, deviceId, linkCipher)
                    }
                    else -> throw BleHandshakeException("unexpected_message")
                }
            } catch (e: BleHandshakeException) {
                failHandshake(connection, e.reason)
            }
            return
        }
        val message = cipher.open(frame) ?: run {
            // Tampered, replayed, reordered or dropped: the stream cannot be trusted any more.
            record("transport_error", "bad_frame", peer = connection.deviceId, session = connection.session)
            close(connection, "protocol_error")
            return
        }
        when (message.optString("t")) {
            "ping" -> enqueueSealed(connection, JSONObject().put("t", "pong").put("n", message.optLong("n")))
            "msg" -> {
                val deviceId = connection.deviceId
                val parsed = BleWire.parseAppMessage(message, acceptedMessageKinds)
                if (deviceId == null || parsed == null) {
                    record("message_ignored", "not_accepted", peer = deviceId, session = connection.session)
                } else {
                    onMessage(deviceId, parsed.first, parsed.second, connection.session ?: "")
                }
            }
            else -> if (!connection.unknownReported) {
                // Forward compatible: an unknown message is ignored, reported once per link.
                connection.unknownReported = true
                record("message_ignored", "unknown_type", peer = connection.deviceId, session = connection.session)
            }
        }
    }

    private fun authenticated(connection: Connection, deviceId: String, cipher: BleLinkCipher) {
        connection.cipher = cipher
        connection.deviceId = deviceId
        connection.handshake = null
        connection.decoder.maxFrame = BleWire.MAX_FRAME
        connection.authenticatedAtMs = SystemClock.elapsedRealtime()
        links.put(deviceId, connection)?.let { old ->
            record("link_replaced", peer = deviceId, session = old.session)
            close(old, "replaced")
        }
        record("authenticated", peer = deviceId, session = connection.session,
            durationMs = connection.authenticatedAtMs - connection.authStartedAtMs,
            data = mapOf("conn" to connection.ordinal, "links" to links.deviceIds().size, "mtu" to connection.mtu,
                // SV2-F8: the margin against minEvictAgeMs, measured from admission (watch it on hardware).
                "sinceAdmitMs" to (connection.authenticatedAtMs - connection.openedAtMs)))
        enqueueSealed(connection, JSONObject().put("t", "ready"))
        runCatching(onLinksChanged)
    }

    private fun failHandshake(connection: Connection, reason: String) {
        if (reason == "not_trusted") {
            // An unknown device: nothing about it is recorded beyond the fact (its claimed id is not trusted input).
            record("peer_rejected", reason, data = mapOf("conn" to connection.ordinal))
        } else {
            record("auth_failed", reason, session = connection.session, data = mapOf("conn" to connection.ordinal))
        }
        close(connection, "auth_failed")
    }

    // endregion

    // region outgoing (bounded queue, one notification in flight)

    /**
     * A sealed frame uses up a sequence number, so a sealed frame that cannot be queued (or sealed)
     * would leave a gap the Mac rejects: the link is closed instead and found again.
     */
    private fun enqueueSealed(connection: Connection, message: JSONObject): Boolean {
        val cipher = connection.cipher ?: return false
        val frame = runCatching { cipher.seal(message) }.getOrNull()
        if (frame != null && enqueue(connection, frame)) return true
        close(connection, if (frame == null) "message_too_large" else "queue_full")
        return false
    }

    private fun enqueue(connection: Connection, frame: ByteArray): Boolean {
        if (connection.closed) return false
        val queued = connection.queue.offerFrame(frame, BleWire.chunkSize(connection.mtu))
        connection.notifyStats.queued(connection.queue.size())
        if (!queued && !connection.queueFullReported) {
            connection.queueFullReported = true // once per full episode, reset when the queue drains
            record("queue_full", peer = connection.deviceId, session = connection.session,
                data = mapOf("maxChunks" to connection.queue.maxChunks, "refusedFrames" to connection.queue.refusedFrames))
        }
        pump(connection)
        return queued
    }

    private fun pump(connection: Connection) {
        val server = gattServer ?: return
        val tx = txCharacteristic ?: return
        val next = synchronized(connection) {
            if (connection.inFlight && SystemClock.elapsedRealtime() - connection.inFlightSinceMs > NOTIFY_CALLBACK_TIMEOUT_MS) {
                connection.inFlight = false // onNotificationSent sometimes never comes (measured on the S23)
                connection.notifyStats.watchdogReleased()
            }
            if (connection.queue.size() == 0) connection.queueFullReported = false
            if (connection.closed || connection.inFlight || !connection.notificationsEnabled) return
            val chunk = connection.queue.poll() ?: return
            connection.inFlight = true
            connection.inFlightSinceMs = SystemClock.elapsedRealtime()
            chunk
        }
        val started = runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                server.notifyCharacteristicChanged(connection.device, tx, false, next) == android.bluetooth.BluetoothStatusCodes.SUCCESS
            } else {
                @Suppress("DEPRECATION")
                tx.value = next
                @Suppress("DEPRECATION")
                server.notifyCharacteristicChanged(connection.device, tx, false)
            }
        }.getOrDefault(false)
        if (started) {
            connection.notifyStats.started(connection.queue.size(), SystemClock.elapsedRealtime())
            synchronized(connection) { connection.busyRetries = 0 }
        }
        if (!started) {
            connection.notifyStats.busy()
            // Busy stack: put it back and retry - a stream chunk is never dropped. Audit C-25: one retry at a time per connection,
            // after 5, 10, 20 … 200 ms (it used to retry every 5 ms, ~200 times a second, until the link closed).
            val delayMs = synchronized(connection) {
                connection.queue.putBack(next)
                connection.inFlight = false
                if (connection.busyRetryScheduled) null
                else bleBusyRetryDelayMs(connection.busyRetries++).also { connection.busyRetryScheduled = true }
            }
            if (delayMs != null) later(delayMs) {
                synchronized(connection) { connection.busyRetryScheduled = false }
                pump(connection)
            }
        }
    }

    // endregion

    /** Liveness: an authenticated link with no frame for LINK_SILENCE_MS is closed (the Mac pings every 5 s). */
    private fun checkLinks() {
        val now = SystemClock.elapsedRealtime()
        connections.values.toList().forEach { connection ->
            pump(connection)
            if (connection.cipher != null && now - connection.lastReceivedMs > LINK_SILENCE_MS) {
                record("link_silent", peer = connection.deviceId, session = connection.session,
                    data = notifyDiagnostics(connection, now) + ("silenceMs" to now - connection.lastReceivedMs))
                close(connection, "silence")
            }
        }
    }

    /**
     * Ends one connection: its slot, its link (only if it is still the device's current one) and its
     * queue. [cancel] asks the stack to disconnect; the physical link may linger until the central
     * leaves (measured, test 7) - the slot is free regardless.
     */
    private fun close(connection: Connection, reason: String, cancel: Boolean = true, status: Int? = null) {
        if (connection.closed) return
        connection.closed = true
        connections.remove(connection.key, connection)
        admission.onDisconnected(connection.key, connection.token)
        connection.queue.clear()
        val deviceId = connection.deviceId
        if (deviceId != null && links.remove(deviceId, connection)) {
            record("link_lost", reason, peer = deviceId, session = connection.session,
                durationMs = SystemClock.elapsedRealtime() - connection.authenticatedAtMs,
                data = notifyDiagnostics(connection, SystemClock.elapsedRealtime()) + mapOf("conn" to connection.ordinal, "status" to status))
            runCatching(onLinksChanged)
        } else {
            record("connection_closed", reason, session = connection.session,
                durationMs = SystemClock.elapsedRealtime() - connection.openedAtMs,
                data = mapOf("conn" to connection.ordinal, "status" to status))
        }
        if (cancel) {
            ignored.add(connection.key, SystemClock.elapsedRealtime())
            runCatching { gattServer?.cancelConnection(connection.device) }
        }
    }

    /** Notify-path snapshot for link_silent / link_lost (diagnostics only). */
    private fun notifyDiagnostics(connection: Connection, nowMs: Long): Map<String, Any?> =
        connection.notifyStats.snapshot(nowMs, connection.lastReceivedMs, connection.queue.refusedFrames) +
            mapOf("inFlight" to synchronized(connection) { connection.inFlight }, "notificationsEnabled" to connection.notificationsEnabled)

    companion object {
        const val LIVENESS_CHECK_MS = 5_000L
        /** Three missed Mac pings (5 s each). */
        const val LINK_SILENCE_MS = 15_000L
        const val NOTIFY_CALLBACK_TIMEOUT_MS = 500L
    }
}
