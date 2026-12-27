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
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch

/**
 * TLN-0037: the Quick Settings tile "Telun", the main switch. On: Telun runs (subtitle: the connected Mac). Off: nothing runs,
 * nothing is shared, pairings are kept. A tap toggles, without a dialog (the tile itself turns it back). It is not Disconnect:
 * a Mac cannot wake a phone whose Telun is off.
 */
class TelunPowerTileService : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var listening: Job? = null

    override fun onStartListening() {
        super.onStartListening()
        val app = application as TelunApplication
        if (!app.isPrimaryUser) { qsTile?.apply { state = Tile.STATE_UNAVAILABLE; updateTile() }; return }
        listening?.cancel()
        listening = scope.launch { app.pairing.state.collect { show(app) } }
        show(app)
    }

    private fun show(app: TelunApplication) {
        qsTile?.apply {
            label = ProductName.DISPLAY
            state = if (app.isTelunEnabled) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
            if (Build.VERSION.SDK_INT >= 29) subtitle = when {
                !app.isTelunEnabled -> "Off"
                else -> (app.pairing.state.value as? PairingState.Connected)?.let { shownName(it.peerName) } ?: "On"
            }
            updateTile()
        }
    }

    @Suppress("DEPRECATION")
    @android.annotation.SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        super.onClick()
        val app = application as TelunApplication
        if (!app.isPrimaryUser) return
        if (app.isTelunEnabled) {
            // The same path as the notification's Turn off (disable, stop the service).
            runCatching { startService(Intent(this, TelunConnectionService::class.java).setAction(TelunConnectionService.ACTION_TURN_OFF)) }
                .onFailure { app.disableTelun() }
            app.disableTelun()
            show(app)
            return
        }
        app.enableTelun()
        // A foreground service may not be startable from a tile on every Android version: then the app opens and starts it.
        val started = runCatching { startForegroundService(Intent(this, TelunConnectionService::class.java)) }.isSuccess
        if (!started) {
            val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (Build.VERSION.SDK_INT >= 34) {
                startActivityAndCollapse(PendingIntent.getActivity(this, 772, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            } else startActivityAndCollapse(intent)
        }
        show(app)
    }

    override fun onStopListening() { listening?.cancel(); listening = null; super.onStopListening() }
    override fun onDestroy() { scope.cancel(); super.onDestroy() }
}
