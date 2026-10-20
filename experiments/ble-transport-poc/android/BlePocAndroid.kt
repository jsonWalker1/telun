package dev.bridgey.android

import android.Manifest
import android.annotation.SuppressLint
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
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.os.SystemClock
import org.json.JSONObject
import java.io.File
import java.net.ServerSocket
import java.net.Socket
import java.security.KeyStore
import java.security.Signature
import java.util.Base64
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

// BLE TRANSPORT POC (DEBUG builds only) - the phone side: BLE peripheral (GATT server +
// advertising of the POC service UUID only, no device name) and a POC TCP server on port 42459.
// It answers what the Mac test runner asks for. Read-only use of the production identity
// (AndroidKeyStore alias) and trust store (SharedPreferences "bridgey.trust"); nothing else of the
// production Core is touched. Diagnostics go to files/diagnostics-poc (the existing DiagnosticLog).
//
// Start / stop (shell only - the receiver requires the DUMP permission):
//   adb shell am broadcast -n dev.bridgey.android/.BlePocReceiver -a dev.bridgey.blepoc.START
//   adb shell am broadcast -n dev.bridgey.android/.BlePocReceiver -a dev.bridgey.blepoc.STOP

class BlePocReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            "dev.bridgey.blepoc.START" -> BlePocController.get(context).start()
            "dev.bridgey.blepoc.STOP" -> BlePocController.get(context).stop()
        }
    }
}

/** One authenticated (or authenticating) transport connection to the Mac. */
private class PocLink(
    val transport: String,
    val label: String,
    private val sendRaw: (ByteArray) -> Boolean,
    val close: () -> Unit,
    /** Phase A1: the admission entry of this connection (a stale link never authenticates). */
    val admission: PocAdmission,
    val admissionKey: String,
    val admissionToken: Long,
) {
    val decoder = PocFrameDecoder()
    var responder: PocResponder? = null
    /** Set once frames of an expired connection were refused (reported once, never processed). */
    @Volatile var expiredReported = false
    @Volatile var channel: PocChannel? = null
    @Volatile var lastReceivedMs = SystemClock.elapsedRealtime()
    val connectedAtMs = SystemClock.elapsedRealtime()

    /** False when the frame could not be queued (no channel, closed, or a full queue) - never silently dropped. */
    fun send(json: JSONObject): Boolean = channel?.let { sendRaw(it.seal(json.toString().toByteArray(Charsets.UTF_8))) } ?: false

    fun sendHandshake(json: JSONObject): Boolean = sendRaw(PocWire.handshake(json))
}

@SuppressLint("MissingPermission") // checked in start(); the POC refuses to run without the permissions
internal class BlePocController private constructor(private val context: Context) {
    companion object {
        @Volatile private var instance: BlePocController? = null
        fun get(context: Context): BlePocController =
            instance ?: synchronized(this) { instance ?: BlePocController(context.applicationContext).also { instance = it } }
    }

    private val diagnostics = BridgeyDiagnostics(
        limit = 50,
        log = DiagnosticLog(File(context.filesDir, "diagnostics-poc")),
        mono = SystemClock::elapsedRealtime,
    )
    private val executor = Executors.newSingleThreadScheduledExecutor { Thread(it, "bridgey-blepoc") }
    private val localId: String? = context.getSharedPreferences("bridgey", Context.MODE_PRIVATE).getString("device_id", null)
    private val trust = context.getSharedPreferences("bridgey.trust", Context.MODE_PRIVATE)
    private val states = ConcurrentHashMap<String, PocPeerState>()
    private val links = ConcurrentHashMap<String, PocLink>()
    private val uploads = ConcurrentHashMap<String, Long>()
    private var running = false
    private var gattServer: BluetoothGattServer? = null
    private var txCharacteristic: BluetoothGattCharacteristic? = null
    private var tcpServer: ServerSocket? = null
    private val bleDevices = ConcurrentHashMap<String, BleDeviceState>()
    @Volatile private var notifyCallbackTimeouts = 0
    @Volatile private var notifyBusy = 0
    // Phase A1: at most two connections per transport (two Macs), 10 s to authenticate.
    private val bleAdmission = PocAdmission(maxConnections = 2, authTimeoutMs = 10_000)
    private val tcpAdmission = PocAdmission(maxConnections = 2, authTimeoutMs = 10_000)
    private val radio = PocRadio()
    /** Per-run ordinal of BLE connections (tells the first, second, ... central apart without addresses). */
    private var connectionOrdinal = 0
    private var adapterReceiverRegistered = false

    /** Bluetooth off tears the BLE side down; Bluetooth on starts it again (TCP is untouched). */
    private val adapterReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val state = intent.getIntExtra(android.bluetooth.BluetoothAdapter.EXTRA_STATE, -1)
            executor.execute {
                when (radio.onAdapterState(state)) {
                    PocRadio.Action.TEARDOWN -> { record("bt_off", "ble"); teardownBle() }
                    PocRadio.Action.RESTART -> { record("bt_on", "ble"); if (running) startBle() }
                    PocRadio.Action.NONE -> Unit
                }
            }
        }
    }

    /**
     * Application view of one BLE connection. NOT the Bluetooth stack's state: after auth_timeout the
     * slot is released and a disconnect is requested, but the physical link may stay until the central
     * leaves (observed in test 7) - `expiredAtMs` marks that period.
     */
    private class BleDeviceState(val device: BluetoothDevice, val token: Long, val ordinal: Int) {
        @Volatile var expiredAtMs: Long? = null
        var mtu = 23
        var notificationsEnabled = false
        /** Bounded (256 chunks, ~128 KB): a frame that does not fit is refused, not truncated. */
        val queue = PocNotifyQueue(maxChunks = 256)
        var queueFullReported = false
        var inFlight = false
        var inFlightSinceMs = 0L
        var link: PocLink? = null
    }

    private fun record(event: String, outcome: String = "ok", peer: String? = null, durationMs: Long? = null, data: Map<String, Any?> = emptyMap()) =
        diagnostics.record("poc", event, outcome, peer = peer, durationMs = durationMs, data = data)

    @Synchronized fun start() {
        if (running) return
        val missing = listOfNotNull(
            Manifest.permission.BLUETOOTH_ADVERTISE.takeIf { Build.VERSION.SDK_INT >= 31 },
            Manifest.permission.BLUETOOTH_CONNECT.takeIf { Build.VERSION.SDK_INT >= 31 },
        ).filter { context.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isNotEmpty() || localId == null) {
            record("start", "refused", data = mapOf("reason" to if (localId == null) "no_device_id" else "missing_permission"))
            return
        }
        running = true
        record("start")
        startTcp()
        startBle()
        runCatching {
            val filter = android.content.IntentFilter(android.bluetooth.BluetoothAdapter.ACTION_STATE_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(adapterReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            else @Suppress("UnspecifiedRegisterReceiverFlag") context.registerReceiver(adapterReceiver, filter)
        }.onSuccess { adapterReceiverRegistered = true }
        executor.scheduleWithFixedDelay({ runCatching(::heartbeat) }, 2, 2, TimeUnit.SECONDS)
    }

    @Synchronized fun stop() {
        if (!running) return
        running = false
        record("stop")
        runCatching { tcpServer?.close() }
        links.values.forEach { runCatching(it.close) }
        links.clear()
        if (adapterReceiverRegistered) {
            runCatching { context.unregisterReceiver(adapterReceiver) }
            adapterReceiverRegistered = false
        }
        teardownBle()
    }

    /** Ends the BLE side only: advertising, GATT server, every BLE connection's state and queue. */
    private fun teardownBle() {
        val manager = context.getSystemService(BluetoothManager::class.java)
        runCatching { manager?.adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseCallback) }
        runCatching { gattServer?.close() }
        gattServer = null
        txCharacteristic = null
        bleDevices.forEach { (key, state) ->
            bleAdmission.onDisconnected(key, state.token)
            state.queue.clear()
            state.link?.let { link -> links.entries.removeIf { it.value === link } }
        }
        bleDevices.clear()
    }

    // region identity and trust (read-only)

    private fun sign(data: ByteArray): String? = runCatching {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val key = store.getKey("bridgey.identity.p256.v1", null) as? java.security.PrivateKey ?: return null
        val signature = Signature.getInstance("SHA256withECDSA").apply { initSign(key); update(data) }.sign()
        Base64.getEncoder().encodeToString(signature)
    }.getOrNull()

    private fun trustedKey(deviceId: String): String? = trust.getString("peer.$deviceId.identityKey", null)

    // endregion

    // region TCP transport (port 42459)

    private fun startTcp() {
        val server = runCatching { ServerSocket(PocWire.TCP_PORT) }.getOrElse {
            record("tcp_listen", "failed", data = mapOf("error" to it.javaClass.simpleName))
            return
        }
        tcpServer = server
        record("tcp_listen")
        thread(name = "bridgey-blepoc-accept", isDaemon = true) {
            while (running && !server.isClosed) {
                val socket = runCatching { server.accept() }.getOrNull() ?: break
                socket.tcpNoDelay = true
                val output = socket.getOutputStream()
                val linkId = "tcp-${UUID.randomUUID()}"
                val admitted = tcpAdmission.onConnected(linkId) ?: run {
                    record("connection_limit", "tcp", data = mapOf("max" to tcpAdmission.maxConnections))
                    runCatching { socket.close() }
                    continue
                }
                val link = PocLink("tcp", linkId, sendRaw = { bytes ->
                    runCatching { synchronized(output) { output.write(bytes); output.flush() } }.isSuccess
                }, close = { runCatching { socket.close() } }, admission = tcpAdmission, admissionKey = linkId, admissionToken = admitted.token)
                links[linkId] = link
                record("transport_connected", "tcp")
                scheduleAuthTimeout(link)
                thread(name = "bridgey-blepoc-tcp", isDaemon = true) { readTcp(socket, link, linkId) }
            }
        }
    }

    private fun readTcp(socket: Socket, link: PocLink, linkId: String) {
        val buffer = ByteArray(16 * 1024)
        val input = socket.getInputStream()
        val result = runCatching {
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                onBytes(link, buffer.copyOf(n))
            }
        }
        links.remove(linkId)
        tcpAdmission.onDisconnected(linkId, link.admissionToken)
        runCatching { socket.close() }
        record("transport_disconnected", "tcp", peer = link.channel?.peerId,
            durationMs = SystemClock.elapsedRealtime() - link.connectedAtMs,
            data = mapOf("error" to result.exceptionOrNull()?.javaClass?.simpleName))
    }

    // endregion

    // region BLE transport (GATT server + advertising)

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings) = record("ble_advertising")
        override fun onStartFailure(errorCode: Int) = record("ble_advertising", "failed", data = mapOf("errorCode" to errorCode))
    }

    private fun startBle() {
        val manager = context.getSystemService(BluetoothManager::class.java)
        val adapter = manager?.adapter
        if (adapter == null || !adapter.isEnabled) {
            // Bluetooth off: the adapter receiver starts BLE when it comes on.
            record("ble_start", "failed", data = mapOf("reason" to if (adapter == null) "no_adapter" else "bluetooth_off"))
            return
        }
        if (gattServer != null) return
        val server = manager.openGattServer(context, gattCallback) ?: run {
            record("ble_start", "failed", data = mapOf("reason" to "gatt_server_unavailable"))
            return
        }
        val service = BluetoothGattService(PocWire.SERVICE_UUID, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        val rx = BluetoothGattCharacteristic(
            PocWire.RX_UUID,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
            BluetoothGattCharacteristic.PERMISSION_WRITE,
        )
        val tx = BluetoothGattCharacteristic(
            PocWire.TX_UUID, BluetoothGattCharacteristic.PROPERTY_NOTIFY, BluetoothGattCharacteristic.PERMISSION_READ,
        )
        tx.addDescriptor(BluetoothGattDescriptor(PocWire.CCCD_UUID, BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
        service.addCharacteristic(rx)
        service.addCharacteristic(tx)
        server.addService(service)
        gattServer = server
        radio.started()
        txCharacteristic = tx
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .build()
        val data = AdvertiseData.Builder().setIncludeDeviceName(false).addServiceUuid(ParcelUuid(PocWire.SERVICE_UUID)).build()
        adapter.bluetoothLeAdvertiser?.startAdvertising(settings, data, advertiseCallback)
            ?: record("ble_advertising", "failed", data = mapOf("reason" to "no_advertiser"))
    }

    private val gattCallback = object : BluetoothGattServerCallback() {
        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            val key = device.address
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                val ordinal = synchronized(this@BlePocController) { ++connectionOrdinal }
                val admitted = bleAdmission.onConnected(key) ?: run {
                    // Deterministic: the newcomer is refused, established connections are never evicted.
                    record("connection_limit", "ble", data = mapOf("conn" to ordinal, "max" to bleAdmission.maxConnections))
                    record("disconnect_requested", "ble", data = mapOf("conn" to ordinal, "reason" to "connection_limit"))
                    runCatching { gattServer?.cancelConnection(device) }
                    recordGattCounts("connection_limit")
                    return
                }
                bleDevices[key] = BleDeviceState(device, admitted.token, ordinal)
                record("transport_connected", "ble", data = mapOf("status" to status, "conn" to ordinal))
                recordGattCounts("connected")
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                val state = bleDevices.remove(key)
                state?.let { bleAdmission.onDisconnected(key, it.token); it.queue.clear() }
                state?.link?.let { link -> links.entries.removeIf { it.value === link } }
                // The real link-level disconnect (a callback from the stack), separate from auth_timeout.
                record("transport_disconnected", "ble", peer = state?.link?.channel?.peerId,
                    durationMs = state?.link?.let { SystemClock.elapsedRealtime() - it.connectedAtMs },
                    data = mapOf(
                        "status" to status,
                        "conn" to state?.ordinal,
                        "authenticated" to (state?.link?.channel != null && state.expiredAtMs == null),
                        "afterAuthTimeoutMs" to state?.expiredAtMs?.let { SystemClock.elapsedRealtime() - it },
                    ))
                recordGattCounts("disconnected")
            }
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) {
            bleDevices[device.address]?.mtu = mtu
            record("ble_mtu", data = mapOf("mtu" to mtu))
        }

        override fun onDescriptorWriteRequest(
            device: BluetoothDevice, requestId: Int, descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            if (descriptor.uuid == PocWire.CCCD_UUID) {
                val state = bleDevices[device.address]
                state?.notificationsEnabled = value?.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == true
                if (state != null && state.link == null && state.notificationsEnabled) {
                    val link = PocLink("ble", "ble-${device.address}", sendRaw = { bytes -> enqueueNotify(state, bytes) }, close = {
                        runCatching { gattServer?.cancelConnection(device) }
                    }, admission = bleAdmission, admissionKey = device.address, admissionToken = state.token)
                    state.link = link
                    links["ble-${device.address}"] = link
                    scheduleAuthTimeout(link)
                }
            }
            if (responseNeeded) gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
        }

        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice, requestId: Int, characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?,
        ) {
            val ok = characteristic.uuid == PocWire.RX_UUID && !preparedWrite && offset == 0 && value != null
            if (responseNeeded) {
                gattServer?.sendResponse(device, requestId, if (ok) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, 0, null)
            }
            if (!ok) return
            val link = bleDevices[device.address]?.link ?: return
            onBytes(link, value!!)
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) {
            val state = bleDevices[device.address] ?: return
            synchronized(state) { state.inFlight = false }
            pump(state)
        }
    }

    private fun enqueueNotify(state: BleDeviceState, frame: ByteArray): Boolean {
        // ATT payload is MTU - 3, but an attribute value is at most 512 bytes (Core spec): with the
        // 517-byte MTU macOS negotiates, 514-byte notifications are cut and the stream corrupts (measured).
        val queued = state.queue.offerFrame(frame, state.mtu - 3)
        if (!queued && !state.queueFullReported) {
            // Once per full episode (reset when the queue drains), with the running refusal count.
            state.queueFullReported = true
            record("queue_full", "ble", data = mapOf("maxChunks" to state.queue.maxChunks, "refusedFrames" to state.queue.refusedFrames))
        }
        pump(state)
        return queued
    }

    private fun pump(state: BleDeviceState) {
        val server = gattServer ?: return
        val tx = txCharacteristic ?: return
        val next = synchronized(state) {
            if (state.inFlight && SystemClock.elapsedRealtime() - state.inFlightSinceMs > 500) {
                // onNotificationSent never came for the last chunk (observed on the S23): without this
                // the whole outgoing stream stalls. Counted - it is a measured platform behaviour.
                state.inFlight = false
                notifyCallbackTimeouts++
            }
            if (state.queue.size() == 0) state.queueFullReported = false
            if (state.inFlight || state.queue.size() == 0 || !state.notificationsEnabled) return
            state.inFlight = true
            state.inFlightSinceMs = SystemClock.elapsedRealtime()
            state.queue.poll() ?: run { state.inFlight = false; return }
        }
        val started = if (Build.VERSION.SDK_INT >= 33) {
            server.notifyCharacteristicChanged(state.device, tx, false, next) == android.bluetooth.BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION")
            tx.value = next
            @Suppress("DEPRECATION")
            server.notifyCharacteristicChanged(state.device, tx, false)
        }
        if (!started) {
            // Busy stack: put it back and retry shortly (never drop a stream chunk).
            notifyBusy++
            synchronized(state) { state.queue.putBack(next); state.inFlight = false }
            executor.schedule({ pump(state) }, 5, TimeUnit.MILLISECONDS)
        }
    }

    // endregion

    // region protocol handling (one executor: state changes are serialized)

    private fun onBytes(link: PocLink, bytes: ByteArray) {
        link.lastReceivedMs = SystemClock.elapsedRealtime()
        val frames = runCatching { synchronized(link.decoder) { link.decoder.push(bytes) } }.getOrElse {
            record("frame_rejected", link.transport, data = mapOf("reason" to "oversized"))
            link.close()
            return
        }
        frames.forEach { frame -> executor.execute { runCatching { onFrame(link, frame) } } }
    }

    private fun onFrame(link: PocLink, frame: ByteArray) {
        if (frame.isEmpty()) return
        // A connection whose slot expired (auth_timeout) or was replaced is never processed again -
        // not even a fresh handshake - while its physical link may linger.
        if (!link.admission.isActive(link.admissionKey, link.admissionToken)) {
            if (!link.expiredReported) {
                link.expiredReported = true
                record("frame_rejected", link.transport, data = mapOf("reason" to "connection_expired"))
            }
            return
        }
        if (frame[0] == PocWire.TYPE_HANDSHAKE) {
            val json = JSONObject(String(frame, 1, frame.size - 1, Charsets.UTF_8))
            val started = SystemClock.elapsedRealtime()
            try {
                when (json.optString("t")) {
                    "hello" -> {
                        record("auth_started", link.transport)
                        link.channel = null
                        val responder = PocResponder(localId!!, ::sign, ::trustedKey, link.transport)
                        link.responder = responder
                        link.sendHandshake(responder.onHello(json))
                    }
                    "auth" -> {
                        val channel = (link.responder ?: throw PocHandshakeException("unexpected_auth")).onAuth(json)
                        // A connection that timed out (or was replaced) must not come back to life.
                        if (!link.admission.onAuthenticated(link.admissionKey, link.admissionToken)) {
                            throw PocHandshakeException("connection_expired")
                        }
                        link.channel = channel
                        record("authenticated", link.transport, peer = channel.peerId, durationMs = SystemClock.elapsedRealtime() - started)
                        link.send(JSONObject().put("k", "ready").put("ts", System.currentTimeMillis()))
                    }
                }
            } catch (e: PocHandshakeException) {
                record("auth_failed", link.transport, data = mapOf("reason" to e.reason))
                link.close()
            }
            return
        }
        val channel = link.channel ?: run {
            record("frame_rejected", link.transport, data = mapOf("reason" to "not_authenticated"))
            return
        }
        val plain = channel.open(frame) ?: run {
            record("frame_rejected", link.transport, peer = channel.peerId, data = mapOf("reason" to "replay_reorder_or_tamper"))
            return
        }
        handle(link, channel.peerId, JSONObject(String(plain, Charsets.UTF_8)))
    }

    private fun handle(link: PocLink, peer: String, m: JSONObject) {
        val state = states.getOrPut(peer) { PocPeerState() }
        val op = m.optString("op")
        when (m.optString("k")) {
            "hb" -> Unit
            "ping" -> link.send(JSONObject().put("k", "pong").put("op", op).put("ts", m.optLong("ts")).put("rts", System.currentTimeMillis()))
            "media.action" -> {
                // POC-internal state only: the real media session is never controlled.
                val key = m.optString("key", "media")
                val result = state.apply(op, key, m.optLong("ver"))
                link.send(JSONObject().put("k", "media.result").put("op", op).put("result", result).put("ver", state.version(key) ?: 0))
                record("op", result, peer = peer, data = mapOf("kind" to "media_action", "transport" to link.transport))
            }
            "emit.notif" -> emitNotifications(peer, m)
            "notif.ack" -> record("op_verified", m.optString("result"), peer = peer,
                data = mapOf("kind" to "notification", "transport" to link.transport, "latencyMs" to System.currentTimeMillis() - m.optLong("ts")))
            "bulk.request" -> {
                val total = m.optInt("bytes")
                val chunk = m.optInt("chunk", 2_048).coerceIn(64, 16_384)
                val payload = Base64.getEncoder().encodeToString(ByteArray(chunk) { (it % 251).toByte() })
                var sent = 0
                while (sent < total) {
                    if (!sendWaiting(link, JSONObject().put("k", "bulk.data").put("op", op).put("d", payload))) {
                        record("op_send", "queue_full", peer = peer, data = mapOf("kind" to "bulk", "transport" to link.transport))
                        break
                    }
                    sent += chunk
                }
                link.send(JSONObject().put("k", "bulk.done").put("op", op).put("bytes", sent))
            }
            "bulk.data" -> uploads.merge(op, Base64.getDecoder().decode(m.optString("d")).size.toLong(), Long::plus)
            "bulk.end" -> link.send(JSONObject().put("k", "bulk.result").put("op", op).put("bytes", uploads.remove(op) ?: 0))
            else -> record("frame_rejected", link.transport, peer = peer, data = mapOf("reason" to "unknown_kind"))
        }
    }

    /** Synthetic notification events (no real notification content), on the transport(s) the runner asked for. */
    private fun emitNotifications(peer: String, m: JSONObject) {
        val via = m.optString("via")
        val count = m.optInt("count", 1).coerceIn(1, 500)
        val key = m.optString("key", "poc")
        val firstVersion = m.optLong("ver", 1)
        val authenticated = links.values.filter { it.channel?.peerId == peer }
        repeat(count) { i ->
            val event = JSONObject().put("k", "notif.event").put("op", UUID.randomUUID().toString()).put("key", key)
                .put("ver", firstVersion + i).put("ts", System.currentTimeMillis())
            val targets = when (via) {
                "both" -> authenticated
                else -> authenticated.filter { it.transport == via }
            }
            if (targets.isEmpty()) record("op_send", "no_transport", peer = peer, data = mapOf("kind" to "notification", "via" to via))
            targets.forEach { target ->
                if (!target.send(event)) record("op_send", "not_queued", peer = peer, data = mapOf("kind" to "notification", "transport" to target.transport))
            }
        }
    }

    /** Phase A1: an unauthenticated connection is closed after the admission timeout (stale timers do nothing). */
    private fun scheduleAuthTimeout(link: PocLink) {
        executor.schedule({
            if (link.admission.onAuthTimeout(link.admissionKey, link.admissionToken)) {
                val device = if (link.transport == "ble") bleDevices[link.admissionKey]?.takeIf { it.token == link.admissionToken } else null
                val conn = device?.ordinal
                record("auth_timeout", link.transport, data = mapOf("conn" to conn, "timeoutMs" to link.admission.authTimeoutMs))
                // Three separate facts: the application slot is free, a disconnect was requested, and
                // (later, only if the stack reports it) transport_disconnected.
                record("slot_released", link.transport, data = mapOf("conn" to conn, "reason" to "auth_timeout"))
                links.entries.removeIf { it.value === link }
                device?.expiredAtMs = SystemClock.elapsedRealtime()
                record("disconnect_requested", link.transport, data = mapOf("conn" to conn, "reason" to "auth_timeout"))
                link.close()
                if (link.transport == "ble") recordGattCounts("auth_timeout")
            }
        }, link.admission.authTimeoutMs, TimeUnit.MILLISECONDS)
    }

    /**
     * Counts only (no addresses): `system` = devices the Bluetooth stack reports as connected to the
     * GATT server (BluetoothManager.getConnectedDevices(GATT_SERVER) - the stack's own view, which may
     * lag); `app` = connections holding an application slot; `expired` = app-tracked connections whose
     * slot was released by auth_timeout but whose link has not been reported as disconnected.
     */
    private fun recordGattCounts(reason: String) {
        val system = runCatching {
            context.getSystemService(BluetoothManager::class.java)?.getConnectedDevices(BluetoothProfile.GATT_SERVER)?.size
        }.getOrNull()
        record("gatt_connections", "ble", data = mapOf(
            "reason" to reason, "system" to system, "app" to bleAdmission.size(),
            "expired" to bleDevices.values.count { it.expiredAtMs != null },
        ))
    }

    /** Bulk data respects the bounded queue: waits for room (at most [maxWaitMs]) instead of dropping. */
    private fun sendWaiting(link: PocLink, json: JSONObject, maxWaitMs: Long = 5_000): Boolean {
        val deadline = SystemClock.elapsedRealtime() + maxWaitMs
        while (true) {
            if (link.send(json)) return true
            if (SystemClock.elapsedRealtime() > deadline || link.channel == null) return false
            Thread.sleep(10)
        }
    }

    /** POC liveness: every 2 s a heartbeat on each authenticated link; 6 s of silence ends that link only. */
    private fun heartbeat() {
        val now = SystemClock.elapsedRealtime()
        bleDevices.values.forEach { state ->
            pump(state)
            if (notifyCallbackTimeouts > 0 || notifyBusy > 0) {
                record("ble_notify_stats", data = mapOf("callbackTimeouts" to notifyCallbackTimeouts, "busyRetries" to notifyBusy,
                    "queued" to state.queue.size()))
            }
        }
        links.forEach { (id, link) ->
            if (link.channel == null) return@forEach
            if (now - link.lastReceivedMs > 6_000) {
                record("link_dead", link.transport, peer = link.channel?.peerId, data = mapOf("silenceMs" to now - link.lastReceivedMs))
                links.remove(id)
                link.close()
            } else {
                link.send(JSONObject().put("k", "hb").put("ts", System.currentTimeMillis()))
            }
        }
    }

    // endregion
}
