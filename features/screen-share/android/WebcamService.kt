package dev.bridgey.android

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.widget.Toast
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * Webcam POC: the camera-type foreground service the stream runs in. Started from a tap in Telun
 * (Android lets a camera service start only from the foreground); its notification stops it.
 */
class WebcamService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val app = application as BridgeyApplication
        if (intent?.action == ACTION_DECLINE) {
            app.pairing.clearWebcamRequest(declined = true)
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_STOP) {
            app.pairing.webcam.stop()
            stopSelf()
            return START_NOT_STICKY
        }
        // Already streaming: this Start changes nothing, and the running stream keeps its service (W4).
        if (app.pairing.webcam.isActive.value) return START_NOT_STICKY
        startForegroundNotification()
        val fromRequest = intent?.getBooleanExtra(EXTRA_FROM_REQUEST, false) == true
        val request = if (fromRequest) app.pairing.takeWebcamRequest() else null
        val reason = when {
            // From the Mac's notification: only that Mac, still routed, still fresh (review W1).
            fromRequest && request == null -> "The Mac's request is no longer valid. Ask again from your Mac."
            checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED -> "Telun needs camera access"
            app.pairing.screenCapture.isActive.value -> "Screen sharing is on. Stop it to use the webcam."
            !app.pairing.webcam.start(request?.lens, request?.quality) -> "The webcam is already on, or there is no back camera"
            else -> null
        }
        if (reason != null) {
            Toast.makeText(this, reason, Toast.LENGTH_LONG).show()
            app.pairing.clearWebcamRequest(declined = true)
            stopSelf()
            return START_NOT_STICKY
        }
        // The black screen with the lens chips, Pause and Stop (ux 2026-11-22).
        if (intent?.getBooleanExtra(EXTRA_FROM_SCREEN, false) != true) {
            startActivity(Intent(this, WebcamActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        // The service lives as long as the stream: it ends when the Mac closes its window too.
        scope.launch {
            app.pairing.webcam.isActive.drop(1).first { !it }
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun startForegroundNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Webcam", NotificationManager.IMPORTANCE_LOW))
        val stop = PendingIntent.getService(this, 0, Intent(this, WebcamService::class.java).setAction(ACTION_STOP),
                                            PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_bridgey_notification)
            .setColor(Ink.FILAMENT.toInt())
            .setContentTitle("Webcam on")
            .setContentText("Your Mac is using this phone's camera")
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, "Stop", stop).build())
            .build()
        if (Build.VERSION.SDK_INT >= 30) startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA)
        else startForeground(NOTIFICATION_ID, notification)
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "bridgey_webcam_v1"
        private const val NOTIFICATION_ID = 7301
        const val ACTION_STOP = "dev.bridgey.android.WEBCAM_STOP"
        const val ACTION_DECLINE = "dev.bridgey.android.WEBCAM_DECLINE"
        const val EXTRA_FROM_SCREEN = "fromScreen"
        private const val EXTRA_FROM_REQUEST = "fromRequest"

        fun start(context: Context, fromScreen: Boolean = false, fromRequest: Boolean = false) =
            context.startForegroundService(Intent(context, WebcamService::class.java)
                .putExtra(EXTRA_FROM_SCREEN, fromScreen).putExtra(EXTRA_FROM_REQUEST, fromRequest))
        fun stop(context: Context) = context.startService(Intent(context, WebcamService::class.java).setAction(ACTION_STOP))
    }
}
