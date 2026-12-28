package dev.telun.android

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.PixelFormat
import android.net.Uri
import android.provider.Settings
import android.view.DragEvent
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.View
import android.view.WindowManager
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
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
 * The camera ring's window: a `TYPE_ACCESSIBILITY_OVERLAY` owned by the existing
 * accessibility service, so it sits over the status bar and takes the tap (no new permission). It
 * is a small square around the punch hole; touches outside it pass through. A tap opens the island
 * (the window grows into a card under the camera); a tap outside or on the band closes it.
 * Shown only with the Labs switch on, a punch hole, portrait, and the phone unlocked.
 */
internal class CameraRingOverlay(private val service: AccessibilityService) {
    private val app = service.application as TelunApplication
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
    private var dropDeviceId: String? = null
    /** The app in front, from window changes (package names only, never content). */
    private var foregroundPackage: String? = null
    private val launcherPackage: String? by lazy {
        service.packageManager.resolveActivity(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME), android.content.pm.PackageManager.MATCH_DEFAULT_ONLY,
        )?.activityInfo?.packageName
    }

    /** Window changes tell which app is in front; the shade and Telun's own windows don't count. */
    fun onWindowChanged(packageName: String?) {
        if (packageName == null || packageName == service.packageName || packageName == "com.android.systemui") return
        foregroundPackage = packageName
    }

    fun start() {
        // Window metrics, the top cutout rect and the cutout mode it needs are Android 11+.
        if (!app.isPrimaryUser || android.os.Build.VERSION.SDK_INT < 30) return
        service.serviceInfo?.let { info ->
            info.eventTypes = info.eventTypes or android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
            service.serviceInfo = info
        }
        watch = scope.launch {
            app.settings.state.collect { refreshVisibility() }
        }
        scope.launch {
            val pairing = app.pairing
            val clipboard = combine(pairing.clipboardArrivals, pairing.clipboardDeliveries) { arrivals, deliveries -> arrivals to deliveries }
            combine(pairing.fileTransfers, clipboard, pairing.phoneRinging, pairing.recentFiles, pairing.state) { transfers, clips, ringing, files, _ ->
                val active = transfers.values.filter { it.active }
                RingInputs(
                    connectedIds = pairing.deviceDirectory().filter { it.connection == PeerConnectionState.CONNECTED }.map { it.deviceId }.toSet(),
                    transferPercent = active.maxByOrNull { it.startedAtMillis }?.let { it.progressPercent ?: -1 },
                    activeTransferIds = active.map { it.id }.toSet(),
                    clipboardArrivals = clips.first,
                    clipboardDeliveries = clips.second,
                    phoneRinging = ringing,
                    newestFile = files.firstOrNull()?.uri,
                    transferOutgoing = active.maxByOrNull { it.startedAtMillis }?.outgoing ?: true,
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

    private var moment: PillKind? = null
    private var momentJob: Job? = null

    private fun inputsChanged(inputs: RingInputs) {
        val fileArrived = lastInputs != null && inputs.newestFile != null && inputs.newestFile != lastInputs?.newestFile
        RingEvents.diff(lastInputs, inputs).lastOrNull()?.let { signal ->
            moment = RingPill.moment(signal, fileArrived)
            if (moment == PillKind.CONNECTED) ui.battery = SendToMac.target(AppStateStore(app.pairing, app.discovery, app.settings).current())?.battery?.current?.level
            momentJob?.cancel()
            momentJob = scope.launch {
                delay(RingPill.MOMENT_MS)
                moment = null
                lastInputs?.let(::showPill)
            }
        }
        lastInputs = inputs
        ui.percent = inputs.transferPercent
        ui.outgoing = inputs.transferOutgoing
        ui.newestFile = inputs.newestFile
        ui.pending = RingEvents.pending(inputs, seenFile)
        showPill(inputs)
    }

    /** The window grows to the pill while it shows and shrinks back to the camera square after. */
    private fun showPill(inputs: RingInputs) {
        val kind = RingPill.kind(inputs, moment)
        if (kind == ui.pill) return
        ui.pill = kind
        if (!ui.open) view?.let { runCatching { windowManager.updateViewLayout(it, params(open = false)) } }
    }

    private fun shouldShow(): Boolean {
        val keyguard = service.getSystemService(KeyguardManager::class.java)
        @Suppress("DEPRECATION") val display = windowManager.defaultDisplay
        return app.settings.state.value.cameraRingEnabled &&
            app.isTelunEnabled &&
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
                        onDropHidden = ::endDrop,
                        onIslandHidden = ::finishCollapse,
                        onTap = { if (ui.open) collapse() else expand() },
                        // ux 2026-11-21: the ring sits on the status bar; a pull down from it still
                        // opens the shade, as it would without the ring.
                        onPullDown = { service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS) },
                    )
                }
            }
            // A tap outside the open island closes it.
            setOnTouchListener { _, event ->
                if (event.action == MotionEvent.ACTION_OUTSIDE && ui.open) collapse()
                false
            }
            setOnDragListener { _, event -> onDrag(event) }
            // Back closes the open island (the window takes key focus only while it is open).
            isFocusableInTouchMode = true
            setOnKeyListener { _, keyCode, event ->
                if (keyCode == KeyEvent.KEYCODE_BACK && ui.open) {
                    if (event.action == KeyEvent.ACTION_UP) collapse()
                    true
                } else false
            }
        }
        view = compose
        runCatching { windowManager.addView(compose, params(open = false)) }
            .onFailure { view = null; android.util.Log.w("Telun", "RING overlay unavailable: ${it.message}") }
    }

    private fun remove() {
        view?.let { runCatching { windowManager.removeView(it) } }
        view = null
        ui.open = false
        endDrop()
        lifecycle.pause()
    }

    /**
     * Selected text dragged onto the camera goes to the Mac (user 2026-11-22), as a drop on the Mac's
     * notch does the other way: while any app drags text, the pill grows into a drop target.
     */
    private fun onDrag(event: DragEvent): Boolean = when (event.action) {
        DragEvent.ACTION_DRAG_STARTED -> {
            val description = event.clipDescription
            val mimes = description?.let { d -> (0 until d.mimeTypeCount).map { d.getMimeType(it) } }.orEmpty()
            android.util.Log.d("Telun", "RING drag started mimes=${mimes.size}")
            // Text and files of any type (user 2026-11-22: one PDF from My Files too); a file is sent
            // only if its app lets other apps read it.
            // Never an app, a shortcut or a task (user 2026-11-22: an app icon dragged on the home
            // screen must not grow the pill): those carry the launcher's own types only.
            // One UI's home screen drags an app icon as plain text: nothing is dropped while the
            // launcher is in front (user 2026-11-22: holding an app icon grew the pill).
            val accepted = mimes.any { it !in LAUNCHER_MIMES } && foregroundPackage != launcherPackage
            val target = if (accepted && !ui.open) {
                SendToMac.dropTarget(AppStateStore(app.pairing, app.discovery, app.settings).current(), app.settings.state.value.legacyFeaturesDeviceId)
            } else null
            if (target == null) false else {
                dropDeviceId = target.item.deviceId
                ui.dropTo = shownName(target.item.name)
                ui.dropAway = !target.item.isConnected
                ui.dropShown = true
                view?.let { runCatching { windowManager.updateViewLayout(it, params(open = false)) } }
                true
            }
        }
        DragEvent.ACTION_DRAG_ENTERED -> { ui.dropHover = true; true }
        DragEvent.ACTION_DRAG_EXITED -> { ui.dropHover = false; true }
        DragEvent.ACTION_DROP -> drop(event)
        DragEvent.ACTION_DRAG_ENDED -> { ui.dropShown = false; ui.dropHover = false; true }
        else -> true
    }

    private fun drop(event: DragEvent): Boolean {
        val clip = event.clipData ?: return false
        val deviceId = dropDeviceId ?: return false
        val context = service.applicationContext
        val items = (0 until clip.itemCount).map { clip.getItemAt(it) }
        // Only another app's content (review 2026-11-23, D1): never file:// and never Telun's own
        // provider, which Telun could read on another app's behalf.
        val uris = items.mapNotNull { it.uri }.filter { uri ->
            uri.scheme == android.content.ContentResolver.SCHEME_CONTENT && uri.authority?.startsWith(context.packageName) != true
        }
        val text = items.filter { it.uri == null }.mapNotNull { it.text?.toString()?.trim() }.filter { it.isNotEmpty() }.joinToString("\n")
        // Probe: a window without an Activity cannot ask for the drag's read grant, so only a source
        // that already lets anyone read its URIs works; the log says which.
        val readable = uris.filter { uri ->
            runCatching { context.contentResolver.openInputStream(uri)?.close(); true }
                .onFailure { android.util.Log.d("Telun", "RING drop uri unreadable ${it.javaClass.simpleName}") }
                .getOrDefault(false)
        }
        android.util.Log.d("Telun", "RING drop items=${items.size} uris=${uris.size} readable=${readable.size} text=${text.length}")
        readable.forEach { app.pairing.sendFile(deviceId, it) }
        if (uris.isNotEmpty() && readable.isEmpty()) {
            android.widget.Toast.makeText(context, "This app doesn't let ${ProductName.DISPLAY} read what you dropped", android.widget.Toast.LENGTH_SHORT).show()
        }
        if (uris.isEmpty() && text.isNotEmpty()) {
            app.pairing.sendText(deviceId, text) { result ->
                if (result != ClipboardSendResult.DELIVERED) scope.launch {
                    android.widget.Toast.makeText(context, ClipboardSensitivity.message(result, "Text"), android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        }
        return readable.isNotEmpty() || (uris.isEmpty() && text.isNotEmpty())
    }

    /** After the drop pill has gone back into the camera (or at once when the window goes). */
    private fun endDrop() {
        if (ui.dropTo == null) return
        ui.dropTo = null
        ui.dropShown = false
        ui.dropHover = false
        dropDeviceId = null
        view?.let { runCatching { windowManager.updateViewLayout(it, params(open = false)) } }
    }

    private fun expand() {
        ui.open = true
        ui.islandShown = true
        seenFile = lastInputs?.newestFile
        ui.pending = false
        view?.let {
            runCatching { windowManager.updateViewLayout(it, params(open = true)) }
            it.requestFocus()
        }
    }

    /** The island goes back into the camera first; the window shrinks once it has ([finishCollapse]). */
    private fun collapse() {
        if (!ui.open) return
        ui.islandShown = false
    }

    private fun finishCollapse() {
        if (ui.islandShown) return
        ui.open = false
        view?.let { runCatching { windowManager.updateViewLayout(it, params(open = false)) } }
    }

    private fun params(open: Boolean): WindowManager.LayoutParams {
        val ring = geometry!!
        val density = service.resources.displayMetrics.density
        val screenWidth = windowManager.currentWindowMetrics.bounds.width()
        // Wide enough to cover the status bar (clock, battery) under it: screen width − 2 × 8 dp.
        val islandWidth = screenWidth - (16 * density).toInt()
        val drop = !open && ui.dropTo != null
        val pill = !open && (ui.pill != null || drop)
        val pillWidth = ((if (drop) DROP_WIDTH_DP else PILL_WIDTH_DP) * density).toInt()
        return WindowManager.LayoutParams(
            if (open) islandWidth else if (pill) pillWidth else ring.windowSizePx,
            if (open) WindowManager.LayoutParams.WRAP_CONTENT
            else if (drop) ring.windowSizePx + (DROP_EXTRA_DP * density).toInt() else ring.windowSizePx,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            (if (open) 0 else WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE) or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            x = if (open) ring.centerX - islandWidth / 2 else if (pill) ring.centerX - pillWidth / 2 else ring.windowLeft
            // Open: a floating pill a little below the screen edge (as the iPhone's Dynamic Island),
            // still around the camera, which sits in its top band.
            y = if (open) (ISLAND_TOP_DP * density).toInt() else ring.windowTop
            title = "Telun camera ring"
        }
    }
}

/** The ring's state the window draws (Compose state, main thread only). */
internal class RingUi {
    var open by mutableStateOf(false)
    /** The island's target: grown out of the camera (true) or back in it (false, then the window shrinks). */
    var islandShown by mutableStateOf(false)
    var percent by mutableStateOf<Int?>(null)
    var pending by mutableStateOf(false)
    var pill by mutableStateOf<PillKind?>(null)
    var outgoing by mutableStateOf(true)
    var newestFile by mutableStateOf<String?>(null)
    /** The Mac's battery for the "connected" moment. */
    var battery by mutableStateOf<Int?>(null)
    /** The Mac a text drag would go to, while another app drags text; null otherwise. */
    var dropTo by mutableStateOf<String?>(null)
    var dropHover by mutableStateOf(false)
    /** The chosen Mac is away: files dropped now wait for it. */
    var dropAway by mutableStateOf(false)
    /** The drop pill's target: grown out of the camera (true) or back in it (then the window shrinks). */
    var dropShown by mutableStateOf(false)
}

/** No animation when the system has animations off (Reduce Motion): signals show statically. */
private fun animationsOff(context: Context): Boolean =
    Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f

@Composable
private fun RingContent(
    ui: RingUi,
    geometry: RingGeometry,
    island: @Composable () -> Unit,
    onIslandHidden: () -> Unit,
    onTap: () -> Unit,
    onPullDown: () -> Unit,
    onDropHidden: () -> Unit,
) {
    if (ui.open) {
        IslandReveal(ui, geometry, onIslandHidden, island)
        return
    }
    val density = LocalDensity.current
    val heightDp = with(density) { geometry.windowSizePx.toDp() }
    ui.dropTo?.let { DropPill(ui, it, geometry, heightDp, onDropHidden); return }
    val pill = ui.pill
    Box(
        Modifier
            .then(if (pill != null) Modifier.width(PILL_WIDTH_DP.dp) else Modifier.width(heightDp))
            .height(heightDp)
            .pointerInput(Unit) {
                val pull = 16.dp.toPx()
                awaitEachGesture {
                    val down = awaitFirstDown()
                    var pulled = false
                    while (true) {
                        val event = awaitPointerEvent()
                        val change = event.changes.firstOrNull { it.id == down.id } ?: break
                        if (!change.pressed) break
                        if (!pulled && change.position.y - down.position.y > pull) {
                            pulled = true
                            onPullDown()
                        }
                    }
                    if (!pulled) onTap()
                }
            }
            .semantics {
                contentDescription = pill?.let(::pillDescription) ?: "${ProductName.DISPLAY}: show your Mac"
                role = Role.Button
                onClick { onTap(); true }
            },
        contentAlignment = Alignment.Center,
    ) {
        if (pill != null) CameraPill(ui, pill, geometry)
        else if (ui.pending) PendingDot(geometry)
    }
}

/**
 * The island grows out of the camera (user 2026-11-21: never in from the screen's edge): a rounded
 * rect from the camera's circle to the whole island, the content revealed inside it; closing runs
 * it back into the camera, then [onHidden]. With animations off it just appears and goes.
 */
@Composable
private fun IslandReveal(ui: RingUi, geometry: RingGeometry, onHidden: () -> Unit, island: @Composable () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val staticOnly = remember { animationsOff(context) }
    val progress = remember { Animatable(if (staticOnly) 1f else 0f) }
    LaunchedEffect(ui.islandShown) {
        val target = if (ui.islandShown) 1f else 0f
        if (staticOnly) progress.snapTo(target)
        else progress.animateTo(target,
            if (ui.islandShown) androidx.compose.animation.core.spring(dampingRatio = 0.78f, stiffness = 380f)
            else tween(220, easing = androidx.compose.animation.core.FastOutLinearInEasing))
        if (!ui.islandShown) onHidden()
    }
    val density = LocalDensity.current
    // The camera in the island's own coordinates: centred across, its centre below the island's top.
    val cameraY = geometry.centerY - with(density) { ISLAND_TOP_DP.dp.toPx() }
    val radius = geometry.ringRadiusPx.toFloat()
    val corner = with(density) { 32.dp.toPx() }
    val shape = androidx.compose.foundation.shape.GenericShape { size, _ ->
        val p = progress.value.coerceIn(0f, 1f)
        val cx = size.width / 2
        fun lerp(a: Float, b: Float) = a + (b - a) * p
        val r = lerp(radius, corner)
        addRoundRect(androidx.compose.ui.geometry.RoundRect(
            left = lerp(cx - radius, 0f), top = lerp(cameraY - radius, 0f),
            right = lerp(cx + radius, size.width), bottom = lerp(cameraY + radius, size.height),
            radiusX = r, radiusY = r,
        ))
    }
    Box(
        Modifier
            .clip(shape)
            .graphicsLayer { alpha = (progress.value * 3f).coerceIn(0f, 1f) },
    ) { island() }
}

/** The open island's gap below the screen's top edge (and the pill's), as the iPhone's. */
internal const val ISLAND_TOP_DP = 6

/** At rest with something new to open: a small black disc round the camera with a cream dot on its rim. */
@Composable
private fun PendingDot(geometry: RingGeometry) {
    Canvas(Modifier.fillMaxSize()) {
        val disc = geometry.ringRadiusPx + 3.dp.toPx()
        val center = Offset(size.width / 2, size.height / 2)
        drawCircle(Color.Black, disc, center)
        val radius = disc - 4.dp.toPx()
        val angle = Math.toRadians(-45.0)
        drawCircle(Ink.filament, 2.5.dp.toPx(),
                   Offset(center.x + radius * kotlin.math.cos(angle).toFloat(), center.y + radius * kotlin.math.sin(angle).toFloat()))
    }
}

/** The pill's width (the camera in its middle); its height hugs the camera. */
private const val PILL_WIDTH_DP = 196
/** What the launcher drags (apps, shortcuts, tasks for split screen; the first three are hidden constants). */
private val LAUNCHER_MIMES = setOf(
    "application/vnd.android.activity",
    "application/vnd.android.shortcut",
    "application/vnd.android.task",
    android.content.ClipDescription.MIMETYPE_TEXT_INTENT,
)
/** The drop target while text is dragged: wider, and grown down by a line for its label. */
private const val DROP_WIDTH_DP = 260
private const val DROP_EXTRA_DP = 44

/**
 * The pill grown down into a drop target, as the Mac's notch grows for a drag. It grows out of the
 * camera and goes back into it exactly as the island does on a tap ([IslandReveal]).
 */
@Composable
private fun DropPill(ui: RingUi, macName: String, geometry: RingGeometry, windowHeight: androidx.compose.ui.unit.Dp, onHidden: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val staticOnly = remember { animationsOff(context) }
    val progress = remember { Animatable(if (staticOnly) 1f else 0f) }
    LaunchedEffect(ui.dropShown) {
        val target = if (ui.dropShown) 1f else 0f
        if (staticOnly) progress.snapTo(target)
        else progress.animateTo(target,
            if (ui.dropShown) androidx.compose.animation.core.spring(dampingRatio = 0.78f, stiffness = 380f)
            else tween(220, easing = androidx.compose.animation.core.FastOutLinearInEasing))
        if (!ui.dropShown) onHidden()
    }
    val density = LocalDensity.current
    val hover = ui.dropHover
    val pillHeight = with(density) { (2 * (geometry.centerY - ISLAND_TOP_DP.dp.toPx())).toDp() }.coerceAtLeast(20.dp)
    // The camera in the pill's own coordinates: centred across, its centre below the pill's top.
    val cameraY = geometry.centerY - geometry.windowTop - with(density) { ISLAND_TOP_DP.dp.toPx() }
    val radius = geometry.ringRadiusPx.toFloat()
    val corner = with(density) { (pillHeight / 2).toPx() }
    val shape = androidx.compose.foundation.shape.GenericShape { size, _ ->
        val p = progress.value.coerceIn(0f, 1f)
        val cx = size.width / 2
        fun lerp(a: Float, b: Float) = a + (b - a) * p
        val r = lerp(radius, corner)
        addRoundRect(androidx.compose.ui.geometry.RoundRect(
            left = lerp(cx - radius, 0f), top = lerp(cameraY - radius, 0f),
            right = lerp(cx + radius, size.width), bottom = lerp(cameraY + radius, size.height),
            radiusX = r, radiusY = r,
        ))
    }
    Box(Modifier.width(DROP_WIDTH_DP.dp).height(windowHeight + DROP_EXTRA_DP.dp), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier
                .padding(top = ISLAND_TOP_DP.dp)
                .width(if (hover) DROP_WIDTH_DP.dp else (DROP_WIDTH_DP - 16).dp)
                .clip(shape)
                .background(Color.Black, RoundedCornerShape(pillHeight / 2))
                .then(if (hover) Modifier.border(1.5.dp, Ink.filament, RoundedCornerShape(pillHeight / 2)) else Modifier)
                .padding(bottom = 10.dp)
                .semantics { contentDescription = if (ui.dropAway) "Drop to send to $macName when it's back" else "Drop to send to $macName" },
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            // The camera's own room on top, then the label under it.
            Spacer(Modifier.height(pillHeight - ISLAND_TOP_DP.dp))
            Text(
                // The chosen Mac is away: files wait for it in the queue (text cannot).
                if (ui.dropAway) "Queue for $macName" else "Drop to send · $macName",
                color = if (hover) Ink.filament else Ink.muted,
                fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false,
                modifier = Modifier.graphicsLayer { alpha = ((progress.value - 0.5f) * 2f).coerceIn(0f, 1f) },
            )
        }
    }
}


private fun pillDescription(kind: PillKind): String = when (kind) {
    PillKind.CONNECTED -> "Mac connected"
    PillKind.CLIPBOARD -> "Clipboard from your Mac"
    PillKind.CLIPBOARD_SENT -> "Clipboard sent to your Mac"
    PillKind.SENT -> "File sent"
    PillKind.RECEIVED -> "File received"
    PillKind.SENDING -> "Sending a file"
    PillKind.RECEIVING -> "Receiving a file"
    PillKind.RINGING -> "Your Mac is ringing this phone"
}

/**
 * The compact pill (iPhone's / Spotify's island): leading content left of the camera, trailing right.
 * It grows out of the camera when it appears (no growth with animations off).
 */
@Composable
private fun CameraPill(ui: RingUi, kind: PillKind, geometry: RingGeometry) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val staticOnly = remember { animationsOff(context) }
    val density = LocalDensity.current
    // Centred on the camera with the island's gap above it, so it never touches the screen's edge.
    val pillHeight = with(density) { (2 * (geometry.centerY - ISLAND_TOP_DP.dp.toPx())).toDp() }.coerceAtLeast(20.dp)
    val grow = remember { Animatable(if (staticOnly) 1f else 0f) }
    LaunchedEffect(Unit) { if (!staticOnly) grow.animateTo(1f, androidx.compose.animation.core.spring(dampingRatio = 0.75f, stiffness = 500f)) }
    val width = pillHeight + (PILL_WIDTH_DP.dp - pillHeight) * grow.value
    // A Mac ringing: the leading dot breathes.
    val breathe = remember { Animatable(1f) }
    LaunchedEffect(kind) {
        if (kind != PillKind.RINGING || staticOnly) { breathe.snapTo(1f); return@LaunchedEffect }
        while (true) { breathe.animateTo(0.3f, tween(450)); breathe.animateTo(1f, tween(450)) }
    }
    Row(
        Modifier
            .width(width)
            .height(pillHeight)
            .background(Color.Black, RoundedCornerShape(50))
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (grow.value < 0.6f) return@Row
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            when (kind) {
                PillKind.RECEIVED -> PillThumbnail(ui.newestFile, pillHeight - 6.dp)
                PillKind.RINGING -> Canvas(Modifier.size(10.dp)) { drawCircle(Ink.filament.copy(alpha = breathe.value)) }
                else -> PillGlyph(kind, ui.outgoing)
            }
        }
        // The camera's own room in the middle.
        Spacer(Modifier.width(with(density) { (geometry.ringRadiusPx * 2).toDp() }))
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
            when (kind) {
                PillKind.SENDING, PillKind.RECEIVING -> PillProgress(ui.percent)
                PillKind.CONNECTED -> ui.battery?.let { PillText("$it %") } ?: PillCheck()
                // As a transfer (user 2026-11-21): the progress ring fills, then the check.
                PillKind.CLIPBOARD, PillKind.CLIPBOARD_SENT -> PillFillThenCheck()
                PillKind.RINGING -> PillText("Ringing")
                PillKind.SENT, PillKind.RECEIVED -> PillCheck()
            }
        }
    }
}

@Composable
private fun PillText(text: String) {
    Text(text, color = Ink.filament, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
}

/** Progress as a small ring (unknown size: a quarter turning). */
@Composable
private fun PillProgress(percent: Int?) {
    val spin = remember { Animatable(0f) }
    LaunchedEffect(percent == null || percent < 0) {
        if (percent == null || percent < 0) while (true) { spin.snapTo(0f); spin.animateTo(360f, tween(1_000, easing = LinearEasing)) }
    }
    Canvas(Modifier.size(18.dp)) {
        val stroke = Stroke(width = 2.5.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round)
        drawCircle(Ink.filament.copy(alpha = 0.25f), style = stroke)
        if (percent == null || percent < 0) drawArc(Ink.filament, spin.value - 90f, 90f, false, style = stroke)
        else drawArc(Ink.filament, -90f, maxOf(8f, 360f * percent / 100f), false, style = stroke)
    }
}

/** A quick progress ring (as a transfer's) that turns into the check. */
@Composable
private fun PillFillThenCheck() {
    val context = androidx.compose.ui.platform.LocalContext.current
    val staticOnly = remember { animationsOff(context) }
    val fill = remember { Animatable(if (staticOnly) 1f else 0f) }
    LaunchedEffect(Unit) { fill.animateTo(1f, tween(650, easing = androidx.compose.animation.core.FastOutSlowInEasing)) }
    if (fill.value >= 1f) PillCheck() else PillProgress((fill.value * 100).toInt())
}

@Composable
private fun PillCheck() {
    Canvas(Modifier.size(16.dp)) {
        val path = androidx.compose.ui.graphics.Path().apply {
            moveTo(size.width * 0.15f, size.height * 0.55f)
            lineTo(size.width * 0.42f, size.height * 0.8f)
            lineTo(size.width * 0.88f, size.height * 0.22f)
        }
        drawPath(path, Ink.filament, style = Stroke(width = 2.5.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round,
                                                    join = androidx.compose.ui.graphics.StrokeJoin.Round))
    }
}

/** Leading glyphs, drawn (no icon font): an arrow up/down, a laptop, two clipboard sheets. */
@Composable
private fun PillGlyph(kind: PillKind, outgoing: Boolean) {
    Canvas(Modifier.size(18.dp)) {
        val stroke = Stroke(width = 2.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round,
                            join = androidx.compose.ui.graphics.StrokeJoin.Round)
        val w = size.width
        val h = size.height
        when (kind) {
            PillKind.CONNECTED -> {
                drawRoundRect(Ink.filament, Offset(w * 0.18f, h * 0.2f), androidx.compose.ui.geometry.Size(w * 0.64f, h * 0.46f),
                              androidx.compose.ui.geometry.CornerRadius(2.dp.toPx()), style = stroke)
                drawLine(Ink.filament, Offset(w * 0.05f, h * 0.8f), Offset(w * 0.95f, h * 0.8f), 2.dp.toPx(),
                         androidx.compose.ui.graphics.StrokeCap.Round)
            }
            PillKind.CLIPBOARD, PillKind.CLIPBOARD_SENT -> {
                drawRoundRect(Ink.filament.copy(alpha = 0.5f), Offset(w * 0.1f, h * 0.1f), androidx.compose.ui.geometry.Size(w * 0.55f, h * 0.62f),
                              androidx.compose.ui.geometry.CornerRadius(2.dp.toPx()), style = stroke)
                drawRoundRect(Ink.filament, Offset(w * 0.35f, h * 0.3f), androidx.compose.ui.geometry.Size(w * 0.55f, h * 0.62f),
                              androidx.compose.ui.geometry.CornerRadius(2.dp.toPx()), style = stroke)
            }
            else -> {
                val up = if (kind == PillKind.SENT || kind == PillKind.SENDING) true else if (kind == PillKind.RECEIVING) false else outgoing
                val top = h * 0.12f
                val bottom = h * 0.88f
                drawLine(Ink.filament, Offset(w / 2, top), Offset(w / 2, bottom), 2.dp.toPx(), androidx.compose.ui.graphics.StrokeCap.Round)
                val tip = if (up) top else bottom
                val back = if (up) top + h * 0.3f else bottom - h * 0.3f
                val path = androidx.compose.ui.graphics.Path().apply {
                    moveTo(w * 0.2f, back); lineTo(w / 2, tip); lineTo(w * 0.8f, back)
                }
                drawPath(path, Ink.filament, style = stroke)
            }
        }
    }
}

/** The received file's own thumbnail (a photo shows itself), else the down arrow. */
@Composable
private fun PillThumbnail(uri: String?, size: androidx.compose.ui.unit.Dp) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val bitmap by androidx.compose.runtime.produceState<android.graphics.Bitmap?>(null, uri) {
        value = if (uri == null || android.os.Build.VERSION.SDK_INT < 29) null else kotlinx.coroutines.withContext(Dispatchers.IO) {
            runCatching { context.contentResolver.loadThumbnail(Uri.parse(uri), android.util.Size(96, 96), null) }.getOrNull()
        }
    }
    val image = bitmap
    if (image != null) {
        androidx.compose.foundation.Image(image.asImageBitmap(), contentDescription = null,
            contentScale = androidx.compose.ui.layout.ContentScale.Crop,
            modifier = Modifier.size(size).clip(RoundedCornerShape(50)))
    } else PillGlyph(PillKind.RECEIVING, outgoing = false)
}

/** The island's tiles: Clipboard · Send files · Link to Mac · Ring Mac. */
internal enum class IslandTile(val title: String) {
    CLIPBOARD("Clipboard"), SEND_FILES("Send files"), LINK("Link to Mac"), RING("Ring Mac"), STOP_RING("Stop ringing");

    companion object {
        /** What this Mac offers now, in the spec's order. */
        fun of(device: DeviceState): List<IslandTile> = buildList {
            if (DeviceCommand.CLIPBOARD in device.commands) add(CLIPBOARD)
            if (DeviceCommand.SEND_FILE in device.commands) add(SEND_FILES)
            if (device.takesWebLinks) add(LINK)
            if (DeviceCommand.STOP_RING in device.commands) add(STOP_RING)
            else if (DeviceCommand.RING in device.commands) add(RING)
        }
    }
}

/** A name as it is shown (runs of spaces collapsed). */
internal fun shownName(name: String): String = name.trim().replace(Regex("\\s+"), " ")

/** The island: state + Mac battery around the camera, the Mac's name, one live item, the tiles. */
@Composable
private fun IslandContent(app: TelunApplication, onClose: () -> Unit) {
    val store = remember { AppStateStore(app.pairing, app.discovery, app.settings) }
    var state by remember { mutableStateOf(store.current()) }
    LaunchedEffect(store) { store.states.collect { state = it } }
    val context = androidx.compose.ui.platform.LocalContext.current
    val device = state.connectedDevices.firstOrNull { it.isRouted } ?: state.connectedDevices.firstOrNull()
    Column(
        Modifier
            .fillMaxWidth()
            .background(Color.Black, RoundedCornerShape(32.dp))
            .padding(horizontal = 20.dp, vertical = 12.dp),
    ) {
        // Top band around the camera: the state left of it, the Mac's battery right; a tap here closes.
        Row(
            Modifier.fillMaxWidth().height(28.dp).clickable(onClickLabel = "Close", onClick = onClose),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(if (device == null) "Not connected" else if (device.item.bluetoothOnly) "Bluetooth" else "Connected",
                 color = Ink.muted, fontSize = 13.sp, maxLines = 1, modifier = Modifier.weight(1f))
            device?.battery?.current?.let { battery ->
                Row(verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.semantics(mergeDescendants = true) { contentDescription = "Mac battery ${battery.level} percent" }) {
                    BatteryGlyph(battery.level)
                    Spacer(Modifier.width(6.dp))
                    Text("${battery.level} %", color = Ink.muted, fontSize = 13.sp)
                }
            }
        }
        Spacer(Modifier.height(4.dp))
        // The Mac's name; a tap opens Telun.
        Text(
            device?.item?.name?.let(::shownName) ?: ProductName.DISPLAY,
            color = Ink.ink, fontWeight = FontWeight.SemiBold, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().clickable(onClickLabel = "Open ${ProductName.DISPLAY}") {
                onClose()
                context.startActivity(Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            },
        )
        Spacer(Modifier.height(12.dp))
        // One live item: the running transfer (a thin bar), else the newest received file ("Open").
        val transfer = state.transfers.firstOrNull { it.active }
        val file = state.recentFiles.firstOrNull()
        when {
            transfer != null -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("${if (transfer.outgoing) "Sending" else "Receiving"} · ${transfer.name}", color = Ink.ink, fontSize = 13.sp,
                     maxLines = 1, overflow = TextOverflow.Ellipsis)
                val percent = transfer.progressPercent
                if (percent != null) {
                    androidx.compose.material3.LinearProgressIndicator(progress = { percent / 100f }, color = Ink.filament,
                        trackColor = Ink.chip, modifier = Modifier.fillMaxWidth().height(2.dp))
                } else {
                    androidx.compose.material3.LinearProgressIndicator(color = Ink.filament, trackColor = Ink.chip,
                        modifier = Modifier.fillMaxWidth().height(2.dp))
                }
            }
            file != null -> {
                // ux 2026-11-22: a batch says its count; "Open" opens the newest, "Show All" the batch.
                val batch = state.recentFiles.filter { it.batch.isNotEmpty() && it.batch == file.batch }
                fun openNewest() {
                    onClose()
                    val result = ReceivedFileActions.open(context, file, app.settings.state.value.openDocumentsInGoogleApps)
                    if (result != ReceivedFileActions.Opened.OPENED) context.startActivity(ReceivedActivity.intent(context, file.uri))
                }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(if (batch.size > 1) "Received ${batch.size} files · From ${file.from}" else "Received · ${file.name}",
                         color = Ink.ink, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Spacer(Modifier.width(12.dp))
                    Text("Open", color = Ink.filament, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                         modifier = Modifier.clickable(onClickLabel = "Open ${file.name}") { openNewest() }.padding(4.dp))
                    if (batch.size > 1) {
                        Spacer(Modifier.width(8.dp))
                        Text("Show All", color = Ink.filament, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                             modifier = Modifier.clickable(onClickLabel = "Show all ${batch.size} files") {
                                 onClose()
                                 context.startActivity(ReceivedActivity.intent(context, file.uri))
                             }.padding(4.dp))
                    }
                }
            }
        }
        if (device != null) {
            Spacer(Modifier.height(12.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                IslandTile.of(device).forEach { tile ->
                    Box(
                        Modifier
                            .weight(1f)
                            .height(64.dp)
                            .background(Ink.chip, RoundedCornerShape(16.dp))
                            .clickable { onClose(); RingActions.run(context, app, tile, device.id) }
                            .semantics { contentDescription = RingActions.label(tile, shownName(device.item.name)) },
                        contentAlignment = Alignment.Center,
                    ) { Text(tile.title, color = Ink.ink, fontSize = 14.sp, maxLines = 1, softWrap = false) }
                }
            }
        }
        Spacer(Modifier.height(4.dp))
    }
}

/** A small battery outline filled to [level] (the Mac's, beside its percent). */
@Composable
private fun BatteryGlyph(level: Int) {
    Canvas(Modifier.size(width = 20.dp, height = 10.dp)) {
        val body = androidx.compose.ui.geometry.Size(size.width - 2.dp.toPx(), size.height)
        drawRoundRect(Ink.muted, size = body, cornerRadius = androidx.compose.ui.geometry.CornerRadius(2.dp.toPx()),
                      style = Stroke(width = 1.dp.toPx()))
        val inset = 2.dp.toPx()
        drawRect(Ink.muted, Offset(inset, inset),
                 androidx.compose.ui.geometry.Size((body.width - inset * 2) * level.coerceIn(0, 100) / 100f, body.height - inset * 2))
        drawRect(Ink.muted, Offset(body.width + 0.5.dp.toPx(), size.height * 0.3f),
                 androidx.compose.ui.geometry.Size(1.5.dp.toPx(), size.height * 0.4f))
    }
}

/** The island's tiles: those that need this app in front (clipboard, a link, the file picker) open a small activity. */
internal object RingActions {
    fun label(tile: IslandTile, macName: String): String = when (tile) {
        IslandTile.CLIPBOARD -> "Send clipboard to $macName"
        IslandTile.SEND_FILES -> "Send files to $macName"
        IslandTile.LINK -> "Send the copied link to $macName"
        IslandTile.RING -> "Ring $macName"
        IslandTile.STOP_RING -> "Stop ringing $macName"
    }

    fun run(context: Context, app: TelunApplication, tile: IslandTile, deviceId: String) {
        when (tile) {
            // Android lets an app read the clipboard only while it is in front.
            // The Mac its label named, never another one (code review 2026-12-28).
            IslandTile.CLIPBOARD -> context.startActivity(
                Intent(context, ClipboardCaptureActivity::class.java)
                    .putExtra(ClipboardCaptureActivity.EXTRA_CLIPBOARD_TO, deviceId)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
            )
            IslandTile.LINK -> context.startActivity(
                Intent(context, ClipboardCaptureActivity::class.java)
                    .putExtra(ClipboardCaptureActivity.EXTRA_LINK_TO, deviceId)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
            )
            IslandTile.SEND_FILES -> if (app.pairing.requireNetwork(deviceId)) context.startActivity(
                Intent(context, PickAndSendActivity::class.java)
                    .putExtra(PickAndSendActivity.EXTRA_DEVICE_ID, deviceId)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            IslandTile.RING -> PairingActions(app.pairing).perform(DeviceCommand.RING, deviceId)
            IslandTile.STOP_RING -> PairingActions(app.pairing).perform(DeviceCommand.STOP_RING, deviceId)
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
