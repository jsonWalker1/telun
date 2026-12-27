package dev.telun.android

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ComponentName
import android.content.Intent
import android.os.IBinder
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

class TelunConnectionService : Service() {
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private lateinit var notificationManager: NotificationManager
    private var supportedProfile = true
    private var lastStatus = "Not connected · waiting for paired device"
    // Telun only reaches the Mac over the local network: with no Wi-Fi at all the status line says
    // so and offers the system Wi-Fi panel, instead of a generic "Not connected".
    private val wifiAvailable = MutableStateFlow(true)
    private val wifiNetworks = mutableSetOf<android.net.Network>()
    private var wifiCallback: android.net.ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        val telun = application as TelunApplication
        if (!shouldStartConnectionService(telun.isPrimaryUser, telun.isTelunEnabled)) {
            supportedProfile = false
            stopSelf()
            return
        }
        notificationManager = getSystemService(NotificationManager::class.java)
        notificationManager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "${ProductName.DISPLAY} clipboard", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Keeps paired ${ProductName.DISPLAY} devices connected"
                setSound(null, null)
                enableVibration(false)
            },
        )
        notificationManager.createNotificationChannel(
            NotificationChannel(TRANSFER_CHANNEL_ID, "File transfers", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shows active ${ProductName.DISPLAY} file transfers and cancellation"
                setSound(null, null)
                enableVibration(false)
            },
        )
        notificationManager.createNotificationChannel(
            NotificationChannel(FIND_CHANNEL_ID, "Find device", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Shows when another ${ProductName.DISPLAY} device is finding this phone"
                setSound(null, null)
                enableVibration(false)
            },
        )
        notificationManager.createNotificationChannel(
            NotificationChannel(REMOTE_START_CHANNEL_ID, "Remote Screen Share", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Shows when a trusted Mac asks to start Screen Share"
                // Only takes effect once the user has separately granted Do Not Disturb access
                // (Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS, requested from the Remote
                // Start toggle in MainActivity) - the same legitimate mechanism alarms/calls use to
                // ring through DND, not a bypass of the user's own DND choice.
                setBypassDnd(true)
            },
        )
        watchWifi()
        lastStatus = currentStatus()
        startForeground(NOTIFICATION_ID, buildNotification(lastStatus))
        serviceScope.launch {
            (application as TelunApplication).pairing.state.collect {
                lastStatus = currentStatus()
                notificationManager.notify(NOTIFICATION_ID, buildNotification(lastStatus))
            }
        }
        serviceScope.launch {
            telun.pairing.connectionModesRevision.collect { // PROD-57: "Disconnected from <Mac>" and its Connect action
                lastStatus = currentStatus()
                notificationManager.notify(NOTIFICATION_ID, buildNotification(lastStatus))
            }
        }
        serviceScope.launch {
            telun.pairing.bluetoothLinkedDeviceIds.collect {
                lastStatus = currentStatus()
                notificationManager.notify(NOTIFICATION_ID, buildNotification(lastStatus))
            }
        }
        serviceScope.launch {
            wifiAvailable.collect {
                lastStatus = currentStatus()
                notificationManager.notify(NOTIFICATION_ID, buildNotification(lastStatus))
            }
        }
        serviceScope.launch {
            telun.pairing.fileTransferActive.collect {
                notificationManager.notify(NOTIFICATION_ID, buildNotification(lastStatus))
            }
        }
        serviceScope.launch {
            telun.settings.state.collect {
                notificationManager.notify(NOTIFICATION_ID, buildNotification(lastStatus))
            }
        }
        serviceScope.launch {
            telun.pairing.remoteFeatures.collect {
                notificationManager.notify(NOTIFICATION_ID, buildNotification(lastStatus))
            }
        }
        serviceScope.launch { telun.pairing.fileTransfers.collect(::updateTransferNotifications) }
        serviceScope.launch {
            telun.pairing.queuedFiles.collect {
                updateQueuedNotifications(it)
                updateTransferNotifications(telun.pairing.fileTransfers.value)
            }
        }
        serviceScope.launch {
            telun.pairing.phoneRinging.collect { ringing ->
                if (ringing) notificationManager.notify(FIND_NOTIFICATION_ID, buildFindNotification())
                else notificationManager.cancel(FIND_NOTIFICATION_ID)
            }
        }
        serviceScope.launch {
            telun.pairing.webcamRequest.collect { request ->
                if (request != null) notificationManager.notify(WEBCAM_REQUEST_NOTIFICATION_ID, buildWebcamRequestNotification(request.peerName))
                else notificationManager.cancel(WEBCAM_REQUEST_NOTIFICATION_ID)
            }
        }
        serviceScope.launch {
            telun.pairing.remoteScreenShareRequest.collect { peerName ->
                if (peerName != null) notificationManager.notify(REMOTE_START_NOTIFICATION_ID, buildRemoteStartNotification(peerName))
                else notificationManager.cancel(REMOTE_START_NOTIFICATION_ID)
            }
        }
    }

    /** Webcam (ux 2026-11-22): the Mac asked; Start opens the webcam screen, which turns the camera
     *  on from the foreground (the only way Android allows); Not now tells the Mac. */
    private fun buildWebcamRequestNotification(peerName: String): android.app.Notification {
        val start = PendingIntent.getActivity(this, 7, WebcamActivity.startIntent(this),
                                              PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val decline = PendingIntent.getService(this, 8, Intent(this, WebcamService::class.java).setAction(WebcamService.ACTION_DECLINE),
                                               PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return android.app.Notification.Builder(this, REMOTE_START_CHANNEL_ID)
            .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
            .setContentTitle("$peerName wants to use this phone's camera")
            .setContentText("Tap Start to use it as a webcam")
            .setCategory(android.app.Notification.CATEGORY_CALL)
            .setVisibility(android.app.Notification.VISIBILITY_PUBLIC)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            // Only the Start button starts the camera; a tap on the body does nothing (review W3).
            .addAction(android.R.drawable.ic_media_play, "Start", start)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Not now", decline)
            .build()
    }

    /** Advanced Screen Continuity - Remote Start, Case B (no MediaProjection session currently
     *  alive): the minimum legitimate user interaction is one tap here, which brings MainActivity to
     *  the foreground and immediately triggers the same unmodified system MediaProjection consent
     *  flow a manual "Start" tap would - Android's mandatory permission dialog still requires its
     *  own separate tap, which this cannot and must not bypass. */
    private fun buildRemoteStartNotification(peerName: String): android.app.Notification {
        val startIntent = Intent()
            .setComponent(ComponentName(this, MainActivity::class.java))
            .putExtra(MainActivity.EXTRA_REMOTE_START, true)
            .apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
        val pendingStart = PendingIntent.getActivity(
            this,
            6,
            startIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return android.app.Notification.Builder(this, REMOTE_START_CHANNEL_ID)
            .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
            .setContentTitle("$peerName wants to start Screen Share")
            .setContentText("Tap Start, then confirm the system screen-sharing prompt")
            .setCategory(android.app.Notification.CATEGORY_CALL)
            .setVisibility(android.app.Notification.VISIBILITY_PUBLIC)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .setContentIntent(pendingStart)
            .addAction(android.R.drawable.ic_media_play, "Start", pendingStart)
            .build()
    }

    /** ux 2026-11-21: one Live Update per Mac and direction; the rows of its current batch. */
    private val transferBatches = mutableMapOf<TransferBatchKey, MutableSet<String>>()
    private val transferNotificationUpdatedAt = mutableMapOf<TransferBatchKey, Long>()

    private fun updateTransferNotifications(transfers: Map<String, FileTransferState>) {
        transfers.values.filter { it.active }.forEach { transferBatches.getOrPut(TransferBatchKey.of(it)) { mutableSetOf() } += it.id }
        transferBatches.entries.toList().forEach { (key, ids) ->
            val rows = ids.mapNotNull(transfers::get).sortedBy { it.startedAtMillis }
            val batch = TransferBatch(rows)
            val notificationId = key.notificationId
            // Queued files go one after another: the batch stays one notification until the queue
            // for that (still connected) Mac is empty.
            if (batch.active.isEmpty() && key.outgoing && queueStillSending(key.deviceId)) return@forEach
            if (batch.active.isEmpty()) {
                transferBatches.remove(key)
                transferNotificationUpdatedAt.remove(key)
                notificationManager.cancel(notificationId)
                // Its own id: the next batch to this Mac doesn't overwrite a "Couldn't send · Try again".
                TransferNotificationText.ended(batch)?.let { notificationManager.notify(key.endedNotificationId, endedTransferNotification(batch, it)) }
                return@forEach
            }
            val now = SystemClock.elapsedRealtime()
            val previous = transferNotificationUpdatedAt[key] ?: 0L
            if (now - previous < 1_000) return@forEach
            transferNotificationUpdatedAt[key] = now
            notificationManager.notify(notificationId, activeTransferNotification(batch, notificationId))
        }
    }

    private fun queueStillSending(deviceId: String): Boolean {
        val pairing = (application as TelunApplication).pairing
        return (pairing.queuedFiles.value[deviceId] ?: 0) > 0 &&
            pairing.deviceDirectory().any { it.deviceId == deviceId && it.connection == PeerConnectionState.CONNECTED }
    }

    private fun transferIntent(action: String, requestCode: Int, ids: List<String>) = PendingIntent.getService(
        this,
        requestCode,
        Intent()
            .setComponent(ComponentName(this, TelunConnectionService::class.java))
            .setAction(action)
            .putExtra(EXTRA_TRANSFER_IDS, ids.toTypedArray()),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun activeTransferNotification(batch: TransferBatch, notificationId: Int): android.app.Notification {
        val (title, text) = TransferNotificationText.active(batch)
        val percent = batch.percent
        val builder = android.app.Notification.Builder(this, TRANSFER_CHANNEL_ID)
            .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
            .setContentTitle(title)
            .setContentText(text)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setCategory(android.app.Notification.CATEGORY_PROGRESS)
            .setContentIntent(openAppIntent())
            .setPublicVersion(
                android.app.Notification.Builder(this, TRANSFER_CHANNEL_ID)
                    .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
                    .setContentTitle(TransferNotificationText.publicTitle(batch))
                    .build(),
            )
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Cancel",
                       transferIntent(ACTION_CANCEL_TRANSFER, notificationId, batch.active.map { it.id }))
        if (android.os.Build.VERSION.SDK_INT >= 36) {
            // Android 16 Live Update (status-bar chip, Samsung Now Bar where supported): a
            // ProgressStyle notification that asks to be promoted; not colorized (a promoted one can't be).
            val style = android.app.Notification.ProgressStyle()
                .setProgressSegments(batch.rows.map { android.app.Notification.ProgressStyle.Segment(100) })
            percent?.let { style.setProgress(it * batch.rows.size) } ?: style.setProgressIndeterminate(true)
            builder.setStyle(style)
            percent?.let { builder.setShortCriticalText("$it%") }
            builder.addExtras(android.os.Bundle().apply { putBoolean(EXTRA_REQUEST_PROMOTED_ONGOING, true) })
        } else {
            builder.setColor(Ink.FILAMENT.toInt())
            percent?.let { builder.setProgress(100, it, false) } ?: builder.setProgress(0, 0, true)
        }
        return builder.build()
    }

    /** Sent: a short confirmation that goes away by itself. Failed: says why, offers Try again. */
    private fun endedTransferNotification(batch: TransferBatch, text: Pair<String, String>): android.app.Notification {
        val builder = android.app.Notification.Builder(this, TRANSFER_CHANNEL_ID)
            .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
            .setContentTitle(text.first)
            .setContentText(text.second)
            .setColor(Ink.FILAMENT.toInt())
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .setContentIntent(openAppIntent())
        if (batch.failed.isEmpty()) builder.setTimeoutAfter(4_000)
        val retry = batch.failed.filter { it.retryable }.map { it.id }
        if (retry.isNotEmpty()) {
            builder.addAction(android.R.drawable.ic_popup_sync, "Try again",
                              transferIntent(ACTION_RETRY_TRANSFER, retry.hashCode(), retry))
        }
        return builder.build()
    }

    private val shownQueued = mutableSetOf<String>()

    /** Files waiting for a Mac that is away: "Waiting for MacBook Pro · 2 files", Don't Send. */
    private fun updateQueuedNotifications(queued: Map<String, Int>) {
        val pairing = (application as TelunApplication).pairing
        (shownQueued - queued.keys).forEach { notificationManager.cancel(queuedNotificationId(it)) }
        shownQueued.clear()
        shownQueued.addAll(queued.keys)
        queued.forEach { (deviceId, count) ->
            val name = pairing.deviceDirectory().firstOrNull { it.deviceId == deviceId }?.name ?: "your Mac"
            val clear = PendingIntent.getService(
                this, queuedNotificationId(deviceId),
                Intent().setComponent(ComponentName(this, TelunConnectionService::class.java))
                    .setAction(ACTION_CLEAR_QUEUED).putExtra(EXTRA_DEVICE_ID, deviceId),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            notificationManager.notify(
                queuedNotificationId(deviceId),
                android.app.Notification.Builder(this, TRANSFER_CHANNEL_ID)
                    .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
                    .setColor(Ink.FILAMENT.toInt())
                    .setContentTitle("Waiting for $name")
                    .setContentText(if (count == 1) "1 file · sends when $name is back" else "$count files · send when $name is back")
                    .setOnlyAlertOnce(true)
                    .setContentIntent(openAppIntent())
                    .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Don't Send", clear)
                    .build(),
            )
        }
    }

    private fun queuedNotificationId(deviceId: String) = 44_000 + (deviceId.hashCode() and 0x0fff)

    private fun openAppIntent(): PendingIntent = PendingIntent.getActivity(
        this, 0,
        Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    /** PROD-57: the Mac the user (or the Mac) disconnected, when nothing is connected: the notification names it and offers Connect. */
    private fun disconnectedMac(): Pair<String, String>? {
        val pairing = (application as TelunApplication).pairing
        if (pairing.state.value is PairingState.Connected) return null
        return pairing.trustedDevices.value.firstOrNull { pairing.connectionModes.mode(it.id) == ConnectionMode.DISCONNECTED }?.let { it.id to it.name }
    }

    private fun currentStatus(): String {
        val pairing = (application as TelunApplication).pairing
        disconnectedMac()?.let { (_, name) -> return "Disconnected from $name" }
        val bluetoothMac = pairing.bluetoothLinkedDeviceIds.value.firstNotNullOfOrNull { id ->
            pairing.deviceDirectory().firstOrNull { it.deviceId == id && it.connection != PeerConnectionState.CONNECTED }
        }
        // Chosen Bluetooth only: the Wi-Fi hint would read as a fault, so name the mode instead. A live session to another
        // Mac is never hidden by it (review N1).
        if (bluetoothMac != null && pairing.state.value !is PairingState.Connected &&
            pairing.connectionModes.mode(bluetoothMac.deviceId) == ConnectionMode.BLUETOOTH_ONLY
        ) {
            return chosenBluetoothOnlyStatus(bluetoothMac.name)
        }
        return connectionStatusText(pairing.state.value, wifiAvailable.value, pairing.trustedDevices.value.isNotEmpty(), bluetoothMac?.name)
    }

    /** Event-driven (no polling): Wi-Fi networks appearing/disappearing, delivered on the main thread. */
    private fun watchWifi() {
        val connectivity = getSystemService(android.net.ConnectivityManager::class.java) ?: return
        wifiAvailable.value = connectivity.activeNetwork
            ?.let(connectivity::getNetworkCapabilities)
            ?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) ?: false
        val callback = object : android.net.ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: android.net.Network) {
                wifiNetworks += network; wifiAvailable.value = true
            }
            override fun onLost(network: android.net.Network) {
                wifiNetworks -= network; wifiAvailable.value = wifiNetworks.isNotEmpty()
            }
        }
        val request = android.net.NetworkRequest.Builder()
            .addTransportType(android.net.NetworkCapabilities.TRANSPORT_WIFI)
            .build()
        runCatching { connectivity.registerNetworkCallback(request, callback, Handler(Looper.getMainLooper())) }
            .onSuccess { wifiCallback = callback }
            .onFailure { android.util.Log.w("Telun", "WIFI status callback unavailable: ${it.message}") }
    }

    private fun buildNotification(status: String): android.app.Notification {
        val openAppIntent = Intent()
            .setComponent(ComponentName(this, MainActivity::class.java)).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingOpenApp = PendingIntent.getActivity(
            this,
            0,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val captureIntent = Intent()
            .setComponent(ComponentName(this, ClipboardCaptureActivity::class.java)).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_NEW_DOCUMENT or
                Intent.FLAG_ACTIVITY_MULTIPLE_TASK or
                Intent.FLAG_ACTIVITY_NO_ANIMATION
        }
        val pendingCapture = PendingIntent.getActivity(
            this,
            1,
            captureIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val restoreNotification = PendingIntent.getService(
            this,
            3,
            Intent()
                .setComponent(ComponentName(this, TelunConnectionService::class.java))
                .setAction(ACTION_RESTORE_NOTIFICATION),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val turnOff = PendingIntent.getService(
            this,
            4,
            Intent()
                .setComponent(ComponentName(this, TelunConnectionService::class.java))
                .setAction(ACTION_TURN_OFF),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val pairing = (application as TelunApplication).pairing
        val connectedDeviceId = (pairing.state.value as? PairingState.Connected)?.deviceId
        // Reskin §5.3: the Mac's name and one useful action ("Telun" only while no Mac is there).
        val (title, text) = ongoingNotificationText(pairing.state.value, status)
        val notification = android.app.Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
            .setColor(Ink.FILAMENT.toInt())
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(android.app.Notification.CATEGORY_SERVICE)
            .setVisibility(android.app.Notification.VISIBILITY_PUBLIC)
            .setOnlyAlertOnce(true)
            .setContentIntent(pendingOpenApp)
            .setDeleteIntent(restoreNotification)
            .setAutoCancel(false)
            .setOngoing(true)
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.S) {
            notification.setForegroundServiceBehavior(android.app.Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        if (connectedDeviceId != null && pairing.isFeatureAvailable(TelunFeature.CLIPBOARD)) {
            notification.addAction(android.R.drawable.ic_menu_send, "Send clipboard", pendingCapture)
        }
        if (status == NO_WIFI_STATUS) {
            val wifiSettings = Intent(
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) android.provider.Settings.Panel.ACTION_WIFI
                else android.provider.Settings.ACTION_WIFI_SETTINGS,
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            notification.addAction(
                android.R.drawable.ic_menu_manage,
                "Wi-Fi",
                PendingIntent.getActivity(this, 5, wifiSettings, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE),
            )
        }
        disconnectedMac()?.let { (id, _) ->
            notification.addAction(android.R.drawable.ic_menu_rotate, "Connect", PendingIntent.getService(
                this, 6,
                Intent().setComponent(ComponentName(this, TelunConnectionService::class.java)).setAction(ACTION_CONNECT).putExtra(EXTRA_DEVICE_ID, id),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            ))
        }
        // TLN-0037: Turn off is always there, also while a Mac is connected (it used to vanish exactly then).
        notification.addAction(android.R.drawable.ic_menu_close_clear_cancel, "Turn off", turnOff)
        return notification.build()
    }

    private fun buildFindNotification(): android.app.Notification {
        val stop = PendingIntent.getService(
            this,
            5,
            Intent()
                .setComponent(ComponentName(this, TelunConnectionService::class.java))
                .setAction(ACTION_STOP_FINDING),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return android.app.Notification.Builder(this, FIND_CHANNEL_ID)
            .setSmallIcon(dev.telun.android.R.drawable.ic_telun_notification)
            .setContentTitle("${ProductName.DISPLAY} is finding this phone")
            .setContentText("Your Mac requested a sound")
            .setCategory(android.app.Notification.CATEGORY_ALARM)
            .setVisibility(android.app.Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop", stop)
            .build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!supportedProfile) return START_NOT_STICKY
        if (intent?.action == ACTION_TURN_OFF) {
            (application as TelunApplication).disableTelun()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            Handler(Looper.getMainLooper()).postDelayed({
                android.os.Process.killProcess(android.os.Process.myPid())
            }, 250)
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_CONNECT) {
            intent.getStringExtra(EXTRA_DEVICE_ID)?.let((application as TelunApplication).pairing::connect) // PROD-57
            return START_STICKY
        }
        if (intent?.action == ACTION_CLEAR_QUEUED) {
            intent.getStringExtra(EXTRA_DEVICE_ID)?.let((application as TelunApplication).pairing::clearQueuedFiles)
            return START_STICKY
        }
        if (intent?.action == ACTION_RETRY_TRANSFER) {
            intent.getStringArrayExtra(EXTRA_TRANSFER_IDS)?.forEach((application as TelunApplication).pairing::retryFileTransfer)
            return START_STICKY
        }
        if (intent?.action == ACTION_CANCEL_TRANSFER) {
            val transferIds = intent.getStringArrayExtra(EXTRA_TRANSFER_IDS)
            if (transferIds != null) transferIds.forEach((application as TelunApplication).pairing::cancelFileTransfer)
            else (application as TelunApplication).pairing.cancelFileTransfer()
            updateTransferNotifications((application as TelunApplication).pairing.fileTransfers.value)
            startForeground(NOTIFICATION_ID, buildNotification(lastStatus))
            return START_STICKY
        }
        if (intent?.action == ACTION_STOP_FINDING) {
            (application as TelunApplication).pairing.stopFinding()
            notificationManager.cancel(FIND_NOTIFICATION_ID)
            return START_STICKY
        }
        // Re-post even when the service is already alive: Android 13+ and some
        // Samsung builds allow users to dismiss foreground-service cards.
        startForeground(NOTIFICATION_ID, buildNotification(lastStatus))
        return START_STICKY
    }
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        wifiCallback?.let { callback ->
            runCatching { getSystemService(android.net.ConnectivityManager::class.java).unregisterNetworkCallback(callback) }
        }
        serviceScope.cancel()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_ID = "telun_clipboard_v2"
        private const val NOTIFICATION_ID = 42_458
        private const val TRANSFER_CHANNEL_ID = "telun_file_transfers_v1"
        private const val FIND_CHANNEL_ID = "telun_find_device_v1"
        private const val FIND_NOTIFICATION_ID = 42_459
        private const val REMOTE_START_CHANNEL_ID = "telun_remote_start_v1"
        private const val REMOTE_START_NOTIFICATION_ID = 42_461
        private const val WEBCAM_REQUEST_NOTIFICATION_ID = 42_462
        private const val ACTION_RESTORE_NOTIFICATION = "dev.telun.android.RESTORE_NOTIFICATION"
        const val ACTION_TURN_OFF = "dev.telun.android.TURN_OFF"
        private const val ACTION_CANCEL_TRANSFER = "dev.telun.android.CANCEL_TRANSFER"
        private const val ACTION_STOP_FINDING = "dev.telun.android.STOP_FINDING"
        private const val ACTION_RETRY_TRANSFER = "dev.telun.android.RETRY_TRANSFER"
        private const val ACTION_CLEAR_QUEUED = "dev.telun.android.CLEAR_QUEUED"
        private const val ACTION_CONNECT = "dev.telun.android.CONNECT"
        private const val EXTRA_DEVICE_ID = "dev.telun.android.extra.DEVICE_ID"
        private const val EXTRA_TRANSFER_IDS = "dev.telun.android.extra.TRANSFER_IDS"
    }
}

internal data class TransferBatchKey(val deviceId: String, val outgoing: Boolean) {
    /** Ids: queued 44 000–48 095, active 50 000–54 095, ended 56 000–60 095 (no overlaps). */
    val notificationId get() = 50_000 + slot
    val endedNotificationId get() = 56_000 + slot
    private val slot get() = (deviceId.hashCode() * 2 + if (outgoing) 1 else 0) and 0x0fff

    companion object {
        fun of(transfer: FileTransferState) = TransferBatchKey(transfer.deviceId, transfer.outgoing)
    }
}

/** The rows of one batch (one Mac, one direction), oldest first. */
internal class TransferBatch(val rows: List<FileTransferState>) {
    val active = rows.filter { it.active }
    val failed = rows.filter { !it.active && !it.succeeded && !it.status.contains("cancelled", ignoreCase = true) }
    private val cancelled = rows.count { !it.active && !it.succeeded && it.status.contains("cancelled", ignoreCase = true) }
    val outgoing = rows.firstOrNull()?.outgoing ?: true
    val peer = rows.firstOrNull()?.peerName.orEmpty()
    val allCancelled = rows.isNotEmpty() && cancelled == rows.size

    /** The whole batch's progress: finished files count as 100; null while the current one has none yet. */
    val percent: Int?
        get() {
            if (rows.isEmpty()) return null
            val parts = rows.map { if (it.active) it.progressPercent else 100 }
            if (parts.all { it == null }) return null
            return parts.sumOf { it ?: 0 } / rows.size
        }
}

/** Copy of the transfer notifications (ux 2026-11-21): no arrows, the bar carries the percent. */
internal object TransferNotificationText {
    fun active(batch: TransferBatch): Pair<String, String> {
        val verb = if (batch.outgoing) "Sending" else "Receiving"
        val current = batch.active.first()
        val title = if (batch.rows.size == 1) "$verb ${current.name}" else "$verb ${batch.rows.size} files"
        val position = batch.rows.indexOf(current) + 1
        val peer = if (batch.peer.isEmpty()) "" else "${if (batch.outgoing) "To" else "From"} ${batch.peer}"
        val count = if (batch.rows.size > 1) "$position of ${batch.rows.size}" else ""
        return title to listOf(peer, count).filter { it.isNotEmpty() }.joinToString(" · ")
    }

    fun publicTitle(batch: TransferBatch): String {
        val what = if (batch.rows.size == 1) "a file" else "${batch.rows.size} files"
        val percent = batch.percent?.let { " · $it%" } ?: ""
        return "${if (batch.outgoing) "Sending" else "Receiving"} $what$percent"
    }

    /** What a finished batch says, or null when nothing is left to say (received: its own notification). */
    fun ended(batch: TransferBatch): Pair<String, String>? {
        if (batch.rows.isEmpty() || batch.allCancelled) return null
        val failed = batch.failed
        if (failed.isEmpty()) {
            if (!batch.outgoing) return null
            val what = if (batch.rows.size == 1) batch.rows.first().name else "${batch.rows.size} files"
            return "Sent to ${batch.peer.ifEmpty { "your Mac" }}" to what
        }
        val verb = if (batch.outgoing) "send" else "receive"
        val title = if (failed.size == 1) "Couldn't $verb ${failed.first().name}" else "Couldn't $verb ${failed.size} files"
        return title to failed.first().status
    }
}

internal const val NO_WIFI_STATUS = "No Wi-Fi · connect to the same Wi-Fi as your Mac"

/** Android 16 key asking for a promoted (Live Update) notification; a plain extra on older SDK stubs. */
internal const val EXTRA_REQUEST_PROMOTED_ONGOING = "android.requestPromotedOngoing"

/** The ongoing notification: title = the connected Mac (else the product), text = the rest of the status. */
internal fun ongoingNotificationText(state: PairingState, status: String): Pair<String, String> =
    if (state is PairingState.Connected) state.peerName to "Connected"
    else ProductName.DISPLAY to status

internal fun bluetoothOnlyStatus(macName: String) = "Connected to $macName over Bluetooth · same Wi-Fi needed for files"
internal fun chosenBluetoothOnlyStatus(macName: String) = "Connected to $macName · Bluetooth only"

/** Status line of the persistent notification. "No Wi-Fi" wins over a plain "Not connected" only
 *  when there is a paired Mac to reach and no Wi-Fi network at all; a live session is never hidden.
 *  BLE CONTROL PLANE: a Mac reachable over its BLE link alone ([bluetoothMacName]) is still connected. */
internal fun connectionStatusText(
    state: PairingState,
    wifiAvailable: Boolean,
    hasTrustedMac: Boolean,
    bluetoothMacName: String? = null,
): String = when (state) {
    is PairingState.Connected -> "Connected to ${state.peerName}"
    else -> if (bluetoothMacName != null) bluetoothOnlyStatus(bluetoothMacName)
    else if (!wifiAvailable && hasTrustedMac) NO_WIFI_STATUS else when (state) {
        is PairingState.Connecting -> "Connecting to ${state.peerName}…"
        is PairingState.Failed -> "Not connected"
        else -> "Not connected · waiting for paired device"
    }
}

/**
 * Whether the connection foreground service may run. Callers that start it from the background
 * must check this first: the service stops itself when this is false, and a service started with
 * startForegroundService() that stops before startForeground() crashes the process.
 */
internal fun shouldStartConnectionService(isPrimaryUser: Boolean, isTelunEnabled: Boolean): Boolean =
    isPrimaryUser && isTelunEnabled
