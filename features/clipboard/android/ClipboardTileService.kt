package dev.telun.android

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

/**
 * "Send to Mac" (ux 2026-11-21; was "Telun clipboard"): subtitle = the Mac it sends to; a tap opens
 * a small sheet (Clipboard · Files · Link). Nothing connected: unavailable, a tap opens Telun.
 */
class ClipboardTileService : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var listening: Job? = null
    override fun onStartListening() {
        super.onStartListening()
        val app = application as TelunApplication
        if (!app.isPrimaryUser) { qsTile?.apply { state = Tile.STATE_UNAVAILABLE; updateTile() }; return }
        listening?.cancel()
        listening = scope.launch {
            combine(app.pairing.state, app.pairing.remoteFeatures, app.settings.state, app.pairing.deviceDirectoryRevision) { _, _, _, _ -> Unit }.collect {
                qsTile?.apply {
                    val target = target(app)
                    state = if (target != null) Tile.STATE_ACTIVE else Tile.STATE_UNAVAILABLE
                    label = "Send to Mac"
                    // TLN-0037: while Telun is off a tap opens the off screen, never turns it on.
                    if (Build.VERSION.SDK_INT >= 29) subtitle = if (!app.isTelunEnabled) "${ProductName.DISPLAY} is off" else target?.item?.name?.let(::shownName) ?: "Not connected"
                    updateTile()
                }
            }
        }
    }
    private fun target(app: TelunApplication): DeviceState? =
        if (!app.isTelunEnabled) null
        else SendToMac.target(AppStateStore(app.pairing, app.discovery, app.settings).current())

    override fun onStopListening() { listening?.cancel(); listening = null; super.onStopListening() }
    override fun onDestroy() { scope.cancel(); super.onDestroy() }
    @Suppress("DEPRECATION")
    // PendingIntent overload exists only on API 34+. The legacy call is unreachable there.
    @android.annotation.SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        super.onClick()
        unlockAndRun {
            val app = application as TelunApplication
            if (!app.isPrimaryUser) return@unlockAndRun
            val activity = if (target(app) != null) SendToMacActivity::class.java else MainActivity::class.java
            val intent = Intent(this, activity).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (Build.VERSION.SDK_INT >= 34) {
                startActivityAndCollapse(PendingIntent.getActivity(this, 771, intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            } else startActivityAndCollapse(intent)
        }
    }
}
