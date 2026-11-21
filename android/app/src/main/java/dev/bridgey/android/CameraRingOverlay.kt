package dev.bridgey.android

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.PixelFormat
import android.net.Uri
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.Surface
import android.view.View
import android.view.WindowManager
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.setViewTreeLifecycleOwner
import androidx.savedstate.SavedStateRegistry
import androidx.savedstate.SavedStateRegistryController
import androidx.savedstate.SavedStateRegistryOwner
import androidx.savedstate.setViewTreeSavedStateRegistryOwner
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

/**
 * The camera ring's window (reskin §5.4): a `TYPE_ACCESSIBILITY_OVERLAY` owned by the existing
 * accessibility service, so it sits over the status bar and takes the tap (no new permission). It
 * is a small square around the punch hole; touches outside it pass through. A tap opens the island
 * (the window grows into a card under the camera); a tap outside or on the band closes it.
 * Shown only with the Labs switch on, a punch hole, portrait, and the phone unlocked.
 */
internal class CameraRingOverlay(private val service: AccessibilityService) {
    private val app = service.application as BridgeyApplication
    private val windowManager = service.getSystemService(WindowManager::class.java)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val lifecycle = OverlayLifecycle()
    private var view: ComposeView? = null
    private var geometry: RingGeometry? = null
    private var screenReceiver: BroadcastReceiver? = null
    private val ui = RingUi()
    private var lastInputs: RingInputs? = null
    private var seenFile: String? = null
    private var watch: Job? = null

    fun start() {
        // Window metrics, the top cutout rect and the cutout mode it needs are Android 11+.
        if (!app.isPrimaryUser || android.os.Build.VERSION.SDK_INT < 30) return
        watch = scope.launch {
            app.settings.state.collect { refreshVisibility() }
        }
        scope.launch {
            val pairing = app.pairing
            combine(pairing.fileTransfers, pairing.clipboardArrivals, pairing.phoneRinging, pairing.recentFiles, pairing.state) { transfers, clips, ringing, files, _ ->
                val active = transfers.values.filter { it.active }
                RingInputs(
                    connectedIds = pairing.deviceDirectory().filter { it.connection == PeerConnectionState.CONNECTED }.map { it.deviceId }.toSet(),
                    transferPercent = active.maxByOrNull { it.startedAtMillis }?.let { it.progressPercent ?: -1 },
                    activeTransferIds = active.map { it.id }.toSet(),
                    clipboardArrivals = clips,
                    phoneRinging = ringing,
                    newestFile = files.firstOrNull()?.uri,
                )
            }.collect(::inputsChanged)
        }
        screenReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = refreshVisibility()
        }.also {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_USER_PRESENT)
                addAction(Intent.ACTION_CONFIGURATION_CHANGED)
            }
            service.registerReceiver(it, filter)
        }
    }

    fun stop() {
        screenReceiver?.let { runCatching { service.unregisterReceiver(it) } }
        screenReceiver = null
        remove()
        scope.cancel()
    }

    private fun inputsChanged(inputs: RingInputs) {
        RingEvents.diff(lastInputs, inputs).forEach { ui.signal(it) }
        lastInputs = inputs
        ui.percent = inputs.transferPercent
        ui.ringing = inputs.phoneRinging
        ui.pending = RingEvents.pending(inputs, seenFile)
    }

    private fun shouldShow(): Boolean {
        val keyguard = service.getSystemService(KeyguardManager::class.java)
        @Suppress("DEPRECATION") val display = windowManager.defaultDisplay
        return app.settings.state.value.cameraRingEnabled &&
            app.isBridgeyEnabled &&
            !keyguard.isKeyguardLocked &&
            display.rotation == Surface.ROTATION_0
    }

    private fun refreshVisibility() {
        if (shouldShow()) add() else remove()
    }

    private fun add() {
        if (view != null) return
        val metrics = windowManager.currentWindowMetrics
        val cutout = metrics.windowInsets.displayCutout?.boundingRectTop?.takeIf { !it.isEmpty }
        val density = service.resources.displayMetrics.density
        val ring = RingGeometry.from(cutout, metrics.bounds.width(), (5 * density).toInt(), (48 * density).toInt()) ?: return
        geometry = ring
        lifecycle.resume()
        val compose = ComposeView(service).apply {
            setViewTreeLifecycleOwner(lifecycle)
            setViewTreeSavedStateRegistryOwner(lifecycle)
            setContent {
                InkTheme {
                    RingContent(
                        ui = ui,
                        geometry = ring,
                        island = { IslandContent(app, onClose = ::collapse) },
                        onTap = { if (ui.open) collapse() else expand() },
                    )
                }
            }
            // A tap outside the open island closes it.
            setOnTouchListener { _, event ->
                if (event.action == MotionEvent.ACTION_OUTSIDE && ui.open) collapse()
                false
            }
        }
        view = compose
        runCatching { windowManager.addView(compose, params(open = false)) }
            .onFailure { view = null; android.util.Log.w("Bridgey", "RING overlay unavailable: ${it.message}") }
    }

    private fun remove() {
        view?.let { runCatching { windowManager.removeView(it) } }
        view = null
        ui.open = false
        lifecycle.pause()
    }

    private fun expand() {
        ui.open = true
        seenFile = lastInputs?.newestFile
        ui.pending = false
        view?.let { runCatching { windowManager.updateViewLayout(it, params(open = true)) } }
    }

    private fun collapse() {
        ui.open = false
        view?.let { runCatching { windowManager.updateViewLayout(it, params(open = false)) } }
    }

    private fun params(open: Boolean): WindowManager.LayoutParams {
        val ring = geometry!!
        val density = service.resources.displayMetrics.density
        val screenWidth = windowManager.currentWindowMetrics.bounds.width()
        val islandWidth = minOf(screenWidth - (24 * density).toInt(), (340 * density).toInt())
        return WindowManager.LayoutParams(
            if (open) islandWidth else ring.windowSizePx,
            if (open) WindowManager.LayoutParams.WRAP_CONTENT else ring.windowSizePx,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            x = if (open) ring.centerX - islandWidth / 2 else ring.windowLeft
            // Open: a floating pill a little below the screen edge (as the iPhone's Dynamic Island),
            // still around the camera, which sits in its top band.
            y = if (open) (6 * density).toInt() else ring.windowTop
            title = "Telun camera ring"
        }
    }
}

/** The ring's state the window draws (Compose state, main thread only). */
internal class RingUi {
    var open by mutableStateOf(false)
    var percent by mutableStateOf<Int?>(null)
    var ringing by mutableStateOf(false)
    var pending by mutableStateOf(false)
    /** The latest one-off signal and a counter, so the same signal twice runs twice. */
    var signal by mutableStateOf<Pair<RingSignal, Int>?>(null)
        private set

    fun signal(kind: RingSignal) {
        signal = kind to ((signal?.second ?: 0) + 1)
    }
}

/** No animation when the system has animations off (Reduce Motion): signals show statically. */
private fun animationsOff(context: Context): Boolean =
    Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f

@Composable
private fun RingContent(ui: RingUi, geometry: RingGeometry, island: @Composable () -> Unit, onTap: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val staticOnly = remember { animationsOff(context) }
    val sweep = remember { Animatable(0f) }
    val alpha = remember { Animatable(0f) }
    LaunchedEffect(ui.signal) {
        val (kind, _) = ui.signal ?: return@LaunchedEffect
        if (staticOnly) {
            sweep.snapTo(1f); alpha.snapTo(1f); delay(1_500); alpha.snapTo(0f); return@LaunchedEffect
        }
        when (kind) {
            RingSignal.CONNECT -> {
                alpha.snapTo(1f); sweep.snapTo(0f)
                sweep.animateTo(1f, tween(700, easing = LinearEasing))
                alpha.animateTo(0f, tween(400))
            }
            RingSignal.DONE -> {
                sweep.snapTo(1f)
                repeat(2) { alpha.animateTo(1f, tween(180)); alpha.animateTo(0.2f, tween(260)) }
                alpha.animateTo(0f, tween(300))
            }
            RingSignal.CLIPBOARD -> {
                sweep.snapTo(1f)
                repeat(2) { alpha.snapTo(1f); delay(140); alpha.snapTo(0f); delay(140) }
            }
        }
    }
    // A Mac ringing this phone: the ring blinks while it does (static under Reduce Motion).
    LaunchedEffect(ui.ringing) {
        while (ui.ringing) {
            sweep.snapTo(1f); alpha.snapTo(1f)
            if (staticOnly) { delay(500); continue }
            delay(400); alpha.snapTo(0.15f); delay(400)
        }
        if (!ui.ringing && ui.percent == null) alpha.snapTo(0f)
    }
    val density = LocalDensity.current
    val sizeDp = with(density) { geometry.windowSizePx.toDp() }
    if (ui.open) {
        island()
        return
    }
    Box(
        Modifier
            .size(sizeDp)
            .clickable(onClick = onTap)
            .semantics { contentDescription = "${ProductName.DISPLAY}: open the island" },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val radius = geometry.ringRadiusPx.toFloat()
            val center = Offset(size.width / 2, size.height / 2)
            val stroke = Stroke(width = 2.dp.toPx())
            val topLeft = Offset(center.x - radius, center.y - radius)
            val arcSize = androidx.compose.ui.geometry.Size(radius * 2, radius * 2)
            val percent = ui.percent
            // A black band under any signal, so the cream line reads on light wallpapers too and the
            // ring looks like a little notch around the camera.
            if (percent != null || alpha.value > 0f || ui.pending) {
                drawCircle(Color.Black, radius, center, style = Stroke(width = 6.dp.toPx()))
            }
            if (percent != null) {
                // Transfer: an arc from the top, clockwise (a faint full ring when the size is unknown).
                val fraction = if (percent < 0) 1f else percent / 100f
                drawArc(Ink.filament.copy(alpha = if (percent < 0) 0.35f else 1f), -90f, 360f * fraction, false,
                        topLeft, arcSize, style = stroke)
            }
            if (alpha.value > 0f) {
                drawArc(Ink.filament.copy(alpha = alpha.value), -90f, 360f * sweep.value, false, topLeft, arcSize, style = stroke)
            }
            if (ui.pending) {
                // Something new to open: a static dot top-right of the ring.
                val angle = Math.toRadians(-45.0)
                drawCircle(Color.Black, 5.dp.toPx(),
                           Offset(center.x + radius * kotlin.math.cos(Math.toRadians(-45.0)).toFloat(), center.y + radius * kotlin.math.sin(Math.toRadians(-45.0)).toFloat()))
                drawCircle(Ink.filament, 3.dp.toPx(),
                           Offset(center.x + radius * kotlin.math.cos(angle).toFloat(), center.y + radius * kotlin.math.sin(angle).toFloat()))
            }
        }
    }
}

/** The island: the Mac (name, battery), one live item, the Mac's commands; the camera in the band. */
@Composable
private fun IslandContent(app: BridgeyApplication, onClose: () -> Unit) {
    val store = remember { AppStateStore(app.pairing, app.discovery, app.settings) }
    var state by remember { mutableStateOf(store.current()) }
    LaunchedEffect(store) { store.states.collect { state = it } }
    val context = androidx.compose.ui.platform.LocalContext.current
    val device = state.connectedDevices.firstOrNull { it.isRouted } ?: state.connectedDevices.firstOrNull()
    Column(
        Modifier
            .fillMaxWidth()
            .background(Color.Black, RoundedCornerShape(32.dp))
            .padding(horizontal = 18.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Top band around the camera: the state left of it, the battery right; a tap here closes the island.
        Row(Modifier.fillMaxWidth().height(28.dp).clickable(onClick = onClose), verticalAlignment = Alignment.CenterVertically) {
            Text(if (device == null) "Not connected" else if (device.item.bluetoothOnly) "Bluetooth" else "Connected",
                 color = Ink.muted, fontSize = 13.sp, maxLines = 1, modifier = Modifier.weight(1f))
            Text(device?.battery?.current?.let { "${it.level} %" } ?: "", color = Ink.muted, fontSize = 13.sp, maxLines = 1)
        }
        // The Mac's full name gets its own line under the camera.
        Text(device?.item?.name ?: ProductName.DISPLAY, color = Ink.ink, fontWeight = FontWeight.SemiBold, fontSize = 16.sp,
             maxLines = 1, overflow = TextOverflow.Ellipsis)
        // One live item: the running transfer, else the newest received file.
        val transfer = state.transfers.firstOrNull { it.active }
        val file = state.recentFiles.firstOrNull()
        when {
            transfer != null -> Text("${if (transfer.outgoing) "↑" else "↓"} ${transfer.name}  ${transfer.progressPercent?.let { "$it %" } ?: ""}",
                                     color = Ink.ink, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            file != null -> Text("Last received: ${file.name}", color = Ink.ink, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                 modifier = Modifier.fillMaxWidth().clickable {
                                     onClose()
                                     runCatching {
                                         context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse(file.uri), file.mimeType)
                                             .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
                                     }
                                 })
        }
        if (device != null) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                device.commands.take(4).forEach { command ->
                    val (title, label) = DeviceBand.look(command, device.item.name)
                    Box(
                        Modifier
                            .weight(1f)
                            .height(52.dp)
                            .background(Ink.chip, RoundedCornerShape(14.dp))
                            .clickable { onClose(); RingActions.run(context, app, command, device.id) }
                            .semantics { contentDescription = label },
                        contentAlignment = Alignment.Center,
                    ) { Text(title, color = Ink.ink, fontSize = 12.sp, maxLines = 1) }
                }
            }
        }
        Spacer(Modifier.height(2.dp))
    }
}

/** The island's commands: those that need this app in front (clipboard, file picker) open a small activity. */
internal object RingActions {
    fun run(context: Context, app: BridgeyApplication, command: DeviceCommand, deviceId: String) {
        when (command) {
            // Android lets an app read the clipboard only while it is in front.
            DeviceCommand.CLIPBOARD -> context.startActivity(
                Intent(context, ClipboardCaptureActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
            )
            DeviceCommand.SEND_FILE -> if (app.pairing.requireNetwork(deviceId)) context.startActivity(
                Intent(context, PickAndSendActivity::class.java)
                    .putExtra(PickAndSendActivity.EXTRA_DEVICE_ID, deviceId)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            else -> PairingActions(app.pairing).perform(command, deviceId)
        }
    }
}

/** Lifecycle + saved state for a ComposeView in a window that has no Activity. */
private class OverlayLifecycle : LifecycleOwner, SavedStateRegistryOwner {
    private val registry = LifecycleRegistry(this)
    private val savedState = SavedStateRegistryController.create(this).apply { performRestore(null) }
    override val lifecycle: Lifecycle get() = registry
    override val savedStateRegistry: SavedStateRegistry get() = savedState.savedStateRegistry

    fun resume() { registry.currentState = Lifecycle.State.RESUMED }
    fun pause() { if (registry.currentState.isAtLeast(Lifecycle.State.CREATED)) registry.currentState = Lifecycle.State.CREATED }
}
