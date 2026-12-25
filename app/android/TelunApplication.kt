package dev.telun.android

import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.UserManager
import android.provider.Settings
import dev.telun.core.discovery.LocalDiscoveryIdentity
import dev.telun.core.discovery.NsdDiscoveryService
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

class TelunApplication : Application() {
    var isPrimaryUser: Boolean = true
        private set
    lateinit var pairing: PairingCoordinator
        private set
    lateinit var discovery: NsdDiscoveryService
        private set
    lateinit var settings: TelunSettings
        private set
    internal lateinit var photoSync: PhotoSyncManager
        private set
    internal lateinit var pocketGuard: PocketGuard
        private set
    var isTelunEnabled: Boolean = false
        private set
    private val applicationScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var lastBatteryIntent: Intent? = null
    private var batteryReceiverRegistered = false
    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            intent ?: return
            lastBatteryIntent = intent
            publishBattery(intent)
        }
    }

    override fun onCreate() {
        super.onCreate()
        DebugLogRecorder.start(this) // debug builds only: the app's own log, kept across restarts
        isPrimaryUser = getSystemService(UserManager::class.java).isSystemUser
        if (!isPrimaryUser) return
        val preferences = getSharedPreferences("telun", MODE_PRIVATE)
        val deviceId = preferences.getString("device_id", null) ?: UUID.randomUUID().toString().also {
            preferences.edit().putString("device_id", it).apply()
        }
        val systemDeviceName = Settings.Global.getString(contentResolver, "device_name") ?: "Android device"
        settings = TelunSettings(this, systemDeviceName)
        val deviceName = settings.state.value.deviceName
        val local = LocalDevice(deviceId, deviceName, LocalDevice.deviceTypeFor(resources.configuration.smallestScreenWidthDp))
        pairing = PairingCoordinator(this, local.deviceId, local.name, settings = settings)
        discovery = NsdDiscoveryService(this, LocalDiscoveryIdentity(local.deviceId, local.name, local.deviceType))
        pairing.onDialFailed = { discovery.refresh() }
        photoSync = PhotoSyncManager(this, pairing, settings, applicationScope)
        pocketGuard = PocketGuard(this)
        applicationScope.launch {
            combine(pairing.screenCapture.isActive, settings.state) { active, state -> active to state }
                .collect { (active, state) ->
                    if (!active || !state.pocketModeEnabled) {
                        // Screen sharing stopped, or the feature was turned off - Pocket Mode must
                        // never outlive the stream it guards, and must never persist once the user
                        // has opted back out.
                        if (pocketGuard.isActive.value) {
                            pocketGuard.disengage(if (!active) "screen sharing stopped" else "Pocket Mode turned off")
                        }
                        pocketGuard.setAutoDetectionEnabled(false)
                    } else {
                        pocketGuard.setAutoDetectionEnabled(state.autoPocketDetectionEnabled)
                    }
                }
        }
        // Direct Share: the share sheet's per-Mac targets follow the trusted list, a connected Mac first.
        applicationScope.launch {
            kotlinx.coroutines.flow.combine(pairing.trustedDevices, pairing.deviceDirectoryRevision) { devices, _ ->
                devices to pairing.deviceDirectory().filter { it.connection == PeerConnectionState.CONNECTED }.map { it.deviceId }.toSet()
            }.distinctUntilChanged().collect { (devices, connected) -> DirectShareTargets.publish(this@TelunApplication, devices, connected) }
        }
        // Multi-device Core: the coordinator owns per-device reconnect; discovery only feeds presence.
        applicationScope.launch {
            discovery.peers.collect { peers -> if (isTelunEnabled) pairing.onDiscovery(peers) }
        }
        applicationScope.launch {
            pairing.state.collect { state ->
                if (state is PairingState.Connected) {
                    lastBatteryIntent?.let(::publishBattery)
                    photoSync.requestScan()
                }
            }
        }
        applicationScope.launch {
            settings.state.collect {
                lastBatteryIntent?.let(::publishBattery)
                photoSync.requestScan()
            }
        }
        // MD-8: a peer's capabilities or grants changed (e.g. the routed Mac turned Photo Sync on).
        applicationScope.launch { pairing.deviceDirectoryRevision.collect { photoSync.requestScan() } }
        applicationScope.launch {
            pairing.remoteFeatures.collect { features ->
                if (features[TelunFeature.BATTERY] != false) lastBatteryIntent?.let(::publishBattery)
            }
        }
        if (preferences.getBoolean(PREFERENCE_ENABLED, true)) enableTelun()
    }

    fun enableTelun() {
        if (!isPrimaryUser) return
        getSharedPreferences("telun", MODE_PRIVATE).edit().putBoolean(PREFERENCE_ENABLED, true).apply()
        if (isTelunEnabled) return
        isTelunEnabled = true
        pairing.start()
        discovery.start()
        photoSync.start()
        if (!batteryReceiverRegistered) {
            lastBatteryIntent = registerReceiver(batteryReceiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            batteryReceiverRegistered = true
        }
        lastBatteryIntent?.let(::publishBattery)
    }

    fun disableTelun() {
        if (!isPrimaryUser) return
        getSharedPreferences("telun", MODE_PRIVATE).edit().putBoolean(PREFERENCE_ENABLED, false).commit()
        if (!isTelunEnabled) return
        isTelunEnabled = false
        if (batteryReceiverRegistered) {
            runCatching { unregisterReceiver(batteryReceiver) }
            batteryReceiverRegistered = false
        }
        discovery.stop()
        pairing.pause()
        photoSync.stop()
    }

    fun updateDeviceName(value: String) {
        settings.setDeviceName(value)
        val name = settings.state.value.deviceName
        pairing.updateDeviceName(name)
        discovery.updateDeviceName(name)
    }

    private fun publishBattery(intent: Intent) {
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        if (level < 0 || scale <= 0) return
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN)
        val percent = (level * 100 / scale).coerceIn(0, 100)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        pairing.sendBattery(percent, charging)
    }

    companion object {
        private const val PREFERENCE_ENABLED = "telun_enabled"
    }
}
