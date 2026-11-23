package dev.bridgey.android

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.display.DisplayManager
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.BatteryManager
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import android.util.Log
import android.util.Range
import android.view.Display
import android.view.Surface
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Webcam POC (ux 2026-11-22, step 1): the phone's camera to the Mac over the same encrypted video
 * channel and H.264 path as Screen Share (`ScreenCaptureManager`); the Mac shows it in its own
 * window, the virtual Mac camera is step 2. Camera2 straight into the encoder's input Surface,
 * 1920×1080 at 30 fps, landscape as the sensor delivers it (the phone on its side, on a stand).
 * The lens switches without dropping the stream (the encoder and channel stay; only the camera
 * changes). Which way up and mirrored the picture is goes in each frame's stream id
 * ([ORIENTATION_ROTATE_180], [ORIENTATION_MIRROR]) for the Mac to apply.
 * Guards (ux 2026-11-22): a low battery and a warm phone lower the bitrate and say so ([notice]),
 * a critical temperature stops the webcam, a phone call pauses it until the call ends.
 */
internal class CameraStreamManager(
    private val context: Context,
    private val videoChannel: VideoChannelManager,
) {
    /** A lens the user can pick: 0.6×, 1×, 3× (back) and Front, as this phone has them. */
    data class Lens(val id: String, val label: String, val front: Boolean)

    private val mutableActive = MutableStateFlow(false)
    val isActive: StateFlow<Boolean> = mutableActive.asStateFlow()
    private val mutableLens = MutableStateFlow<Lens?>(null)
    val lens: StateFlow<Lens?> = mutableLens.asStateFlow()
    private val mutablePaused = MutableStateFlow(false)
    val paused: StateFlow<Boolean> = mutablePaused.asStateFlow()
    /** What the user should know now (battery, heat, a call); null when all is well. */
    private val mutableNotice = MutableStateFlow<String?>(null)
    val notice: StateFlow<String?> = mutableNotice.asStateFlow()
    /** Why the last webcam ended, when it was not the user's Stop. */
    @Volatile private var endReason: String? = null

    /** Why the last webcam ended (reported to the Mac once), when it was not the user's Stop. */
    fun takeEndReason(): String? = endReason.also { endReason = null }

    @Volatile private var running = false
    @Volatile private var encoder: MediaCodec? = null
    @Volatile private var input: Surface? = null
    @Volatile private var lastConfigFrame: EncodedVideoFrame? = null
    /** Orientation bits sent as each frame's stream id. */
    @Volatile private var orientation = 0L
    @Volatile private var camera: CameraDevice? = null
    @Volatile private var session: CameraCaptureSession? = null
    private var request: CaptureRequest? = null
    private var cameraThread: HandlerThread? = null
    private var handler: Handler? = null
    @Volatile private var width = 1920
    @Volatile private var height = 1080
    @Volatile private var bitrate = BITRATE
    /** Paused by a phone call (not by the user): resumes when the call ends. */
    /** Who paused (review 2026-11-23, W2): the Mac may lift only its own pause. */
    enum class PauseBy { USER, CALL, MAC }
    @Volatile private var pausedBy: PauseBy? = null
    @Volatile private var batteryLevel = 100
    @Volatile private var charging = true
    @Volatile private var thermal = PowerManager.THERMAL_STATUS_NONE
    private val power = context.getSystemService(PowerManager::class.java)
    private val thermalListener = PowerManager.OnThermalStatusChangedListener { status -> thermal = status; guard() }
    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            if (level >= 0 && scale > 0) batteryLevel = level * 100 / scale
            charging = intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
            guard()
        }
    }
    private var callCallback: TelephonyCallback? = null
    private val manager = context.getSystemService(CameraManager::class.java)
    private val displays = context.getSystemService(DisplayManager::class.java)
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) { mutableLens.value?.let { orientation = orientationFor(it) } }
    }

    init {
        // Screen Share registered first; each answers the Mac's keyframe request for its own stream.
        val previous = videoChannel.onVideoFrame
        videoChannel.onVideoFrame = { frame ->
            previous(frame)
            if (running && frame.type == VideoFrameType.KEYFRAME_REQUEST) resendConfigAndRequestKeyframe()
        }
    }

    /** The phone's lenses: the main back camera (1×), the widest (0.6×), the longest (3×), the front. */
    fun lenses(): List<Lens> = runCatching {
        fun focal(id: String) = manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.minOrNull() ?: 0f
        val ids = manager.cameraIdList.toList()
        val facing = ids.associateWith { manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) }
        val back = ids.filter { facing[it] == CameraCharacteristics.LENS_FACING_BACK }
        val main = back.firstOrNull() ?: return@runCatching emptyList()
        val wide = back.minByOrNull(::focal)?.takeIf { focal(it) < focal(main) }
        val tele = back.maxByOrNull(::focal)?.takeIf { focal(it) > focal(main) }
        val front = ids.firstOrNull { facing[it] == CameraCharacteristics.LENS_FACING_FRONT }
        listOfNotNull(
            wide?.let { Lens(it, "0.6×", false) },
            Lens(main, "1×", false),
            tele?.let { Lens(it, "3×", false) },
            front?.let { Lens(it, "Front", true) },
        )
    }.getOrDefault(emptyList())

    /**
     * False when there is no camera or a stream already runs. CAMERA is checked by the caller.
     * [lensLabel] and [quality] ("1080p" / "720p") come from the Mac's request, if any.
     */
    fun start(lensLabel: String? = null, quality: String? = null): Boolean {
        if (running) return false
        val all = lenses()
        val first = all.firstOrNull { it.label == lensLabel } ?: all.firstOrNull { it.label == "1×" } ?: return false
        if (quality == "720p") { width = 1280; height = 720; bitrate = 5_000_000 } else { width = 1920; height = 1080; bitrate = BITRATE }
        running = true
        endReason = null
        pausedBy = null
        mutableNotice.value = null
        mutableActive.value = true
        mutablePaused.value = false
        context.registerReceiver(batteryReceiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        runCatching { power.addThermalStatusListener(context.mainExecutor, thermalListener) }
        listenForCalls()
        val thread = HandlerThread("bridgey-camera").apply { start() }
        cameraThread = thread
        handler = Handler(thread.looper)
        displays.registerDisplayListener(displayListener, Handler(Looper.getMainLooper()))
        Thread({ runPipeline(first) }, "bridgey-camera-encode").apply { isDaemon = true; start() }
        return true
    }

    fun stop() {
        if (!running) return
        running = false
        Log.i(TAG, "webcam stop requested")
        videoChannel.stopVideo()
    }

    /** Another lens, mid-stream: the camera changes, the encoder and the channel stay. */
    fun switchTo(lens: Lens) {
        val handler = handler ?: return
        if (!running || lens == mutableLens.value) return
        handler.post { openCamera(lens) }
    }

    /** Pause: the camera stops feeding the encoder (the Mac keeps the last picture); resume restarts it. */
    fun setPaused(pause: Boolean, by: PauseBy = PauseBy.USER) {
        if (!pause && by == PauseBy.MAC && pausedBy != PauseBy.MAC) return
        if (pause && pausedBy != null) return
        pausedBy = if (pause) by else null
        applyPaused(pause)
        guard()
    }

    private fun applyPaused(pause: Boolean) {
        val handler = handler ?: return
        handler.post {
            val s = session ?: return@post
            if (pause) runCatching { s.stopRepeating() } else request?.let { r -> runCatching { s.setRepeatingRequest(r, null, handler) } }
            mutablePaused.value = pause
        }
    }

    private fun runPipeline(first: Lens) {
        val startedAt = System.currentTimeMillis()
        videoChannel.offerVideo("android_to_mac", width, height, bitrateKbps = bitrate / 1000, fps = FPS, source = "camera")
        while (running && videoChannel.currentVideoState != ChannelState.ACTIVE && System.currentTimeMillis() - startedAt < 10_000) {
            Thread.sleep(50)
        }
        if (!running || videoChannel.currentVideoState != ChannelState.ACTIVE) {
            Log.e(TAG, "video channel did not become active in time")
            finish()
            return
        }
        val codec = runCatching {
            MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC).apply {
                configure(MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
                    setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                    setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
                    setInteger(MediaFormat.KEY_FRAME_RATE, FPS)
                    setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
                }, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            }
        }.getOrElse { Log.e(TAG, "encoder configure failed: ${it.message}"); finish(); return }
        input = codec.createInputSurface()
        codec.start()
        encoder = codec
        handler?.post { openCamera(first) }
        guard()
        Log.i(TAG, "webcam encoder ready ${width}x$height@$FPS after ${System.currentTimeMillis() - startedAt} ms")

        val info = MediaCodec.BufferInfo()
        while (running) {
            // The Mac closed its window (or the session ended): the camera stops; it never re-offers.
            if (videoChannel.currentVideoState == ChannelState.IDLE) { running = false; break }
            val index = runCatching { codec.dequeueOutputBuffer(info, 10_000) }.getOrElse { break }
            if (index < 0) continue
            val buffer = codec.getOutputBuffer(index)
            if (buffer != null && info.size > 0) {
                val bytes = ByteArray(info.size)
                buffer.position(info.offset)
                buffer.limit(info.offset + info.size)
                buffer.get(bytes)
                val type = when {
                    info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0 -> VideoFrameType.CONFIG
                    info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0 -> VideoFrameType.KEYFRAME
                    else -> VideoFrameType.DELTA
                }
                val frame = EncodedVideoFrame(type, streamId = orientation, captureTimestampMs = System.currentTimeMillis(), payload = bytes)
                if (type == VideoFrameType.CONFIG) lastConfigFrame = frame
                videoChannel.sendVideoFrame(frame, droppable = type == VideoFrameType.DELTA)
            }
            codec.releaseOutputBuffer(index, false)
        }
        finish()
    }

    /** On the camera thread: closes the current camera (if any) and opens [lens] into the encoder. */
    @SuppressLint("MissingPermission")
    private fun openCamera(lens: Lens) {
        val target = input ?: return
        val handler = handler ?: return
        runCatching { session?.close() }
        runCatching { camera?.close() }
        session = null
        camera = null
        orientation = orientationFor(lens)
        mutableLens.value = lens
        runCatching {
            manager.openCamera(lens.id, object : CameraDevice.StateCallback() {
                override fun onOpened(device: CameraDevice) {
                    if (!running) { device.close(); return }
                    camera = device
                    @Suppress("DEPRECATION")
                    device.createCaptureSession(listOf(target), object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(s: CameraCaptureSession) {
                            session = s
                            val r = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                                addTarget(target)
                                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(FPS, FPS))
                                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                            }.build()
                            request = r
                            if (!mutablePaused.value) runCatching { s.setRepeatingRequest(r, null, handler) }
                                .onFailure { Log.e(TAG, "repeating request failed: ${it.message}"); stop() }
                            // A fresh keyframe, so the Mac shows the new lens at once.
                            runCatching { encoder?.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }) }
                            Log.i(TAG, "webcam lens ${lens.label} (camera ${lens.id}) orientation=$orientation")
                        }
                        override fun onConfigureFailed(s: CameraCaptureSession) { Log.e(TAG, "camera session failed"); stop() }
                    }, handler)
                }
                // Android took the camera (background, another app): the webcam ends instead of freezing (W4).
                override fun onDisconnected(device: CameraDevice) { Log.w(TAG, "camera disconnected"); device.close(); stop() }
                override fun onError(device: CameraDevice, error: Int) { Log.e(TAG, "camera error $error"); device.close(); stop() }
            }, handler)
        }.onFailure { Log.e(TAG, "openCamera failed: ${it.message}"); stop() }
    }

    /**
     * Which way up the sensor's landscape picture is with the phone on its side: the back camera is
     * upright one way round, the front the other, so either may need half a turn; the front camera
     * is also mirrored, as a self-view.
     */
    private fun orientationFor(lens: Lens): Long {
        val sensor = runCatching { manager.getCameraCharacteristics(lens.id).get(CameraCharacteristics.SENSOR_ORIENTATION) }.getOrNull() ?: 90
        val rotation = when (displays.getDisplay(Display.DEFAULT_DISPLAY)?.rotation) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        val needed = if (lens.front) (sensor + rotation) % 360 else (sensor - rotation + 360) % 360
        return (if (needed == 180) ORIENTATION_ROTATE_180 else 0L) or (if (lens.front) ORIENTATION_MIRROR else 0L)
    }

    /**
     * Releases everything on the pipeline thread, the one that used the encoder. The camera closes on
     * its own thread first, and that thread is joined, so a later start never shares it (review W3).
     */
    private fun finish() {
        val thread = cameraThread
        val cameraHandler = handler
        this.handler = null
        cameraThread = null
        cameraHandler?.post {
            runCatching { session?.close() }
            runCatching { camera?.close() }
            session = null
            camera = null
            thread?.quitSafely()
        } ?: thread?.quitSafely()
        runCatching { thread?.join(2_000) }
        runCatching { displays.unregisterDisplayListener(displayListener) }
        runCatching { context.unregisterReceiver(batteryReceiver) }
        runCatching { power.removeThermalStatusListener(thermalListener) }
        callCallback?.let { cb -> runCatching { context.getSystemService(TelephonyManager::class.java).unregisterTelephonyCallback(cb) } }
        callCallback = null
        runCatching { encoder?.stop() }
        runCatching { encoder?.release() }
        encoder = null
        input = null
        lastConfigFrame = null
        running = false
        mutableLens.value = null
        mutablePaused.value = false
        mutableNotice.value = null
        mutableActive.value = false
        Log.i(TAG, "webcam ended")
    }

    /**
     * Battery and heat (ux 2026-11-22): at 20 % without a charger, a warning; at 10 %, or when the
     * phone is severely warm, a lower bitrate; at a critical temperature the webcam stops.
     */
    private fun guard() {
        if (!running) return
        if (thermal >= PowerManager.THERMAL_STATUS_CRITICAL) {
            endReason = "Webcam stopped: phone too warm"
            Log.w(TAG, "webcam stopped: thermal status $thermal")
            stop()
            return
        }
        val low = !charging && batteryLevel <= 10
        val hot = thermal >= PowerManager.THERMAL_STATUS_SEVERE
        val target = if (low || hot) bitrate / 2 else bitrate
        runCatching { encoder?.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, target) }) }
        mutableNotice.value = when {
            pausedBy == PauseBy.CALL -> "Paused — call on this phone"
            hot -> "Lower quality to cool the phone"
            !charging && batteryLevel <= 20 -> "Phone is at $batteryLevel%. Connect a charger to keep the webcam on."
            else -> null
        }
    }

    /** A phone call pauses the webcam (the camera and the call would fight); it resumes after. */
    private fun listenForCalls() {
        val telephony = context.getSystemService(TelephonyManager::class.java) ?: return
        val callback = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
            override fun onCallStateChanged(state: Int) {
                val inCall = state != TelephonyManager.CALL_STATE_IDLE
                if (inCall && pausedBy == null) { pausedBy = PauseBy.CALL; applyPaused(true) }
                if (!inCall && pausedBy == PauseBy.CALL) { pausedBy = null; applyPaused(false) }
                guard()
            }
        }
        // Needs READ_PHONE_STATE (Calls); without it the webcam simply does not pause for calls.
        if (runCatching { telephony.registerTelephonyCallback(context.mainExecutor, callback) }.isSuccess) callCallback = callback
    }

    private fun resendConfigAndRequestKeyframe() {
        lastConfigFrame?.let { videoChannel.sendVideoFrame(it.copy(streamId = orientation), droppable = false) }
        runCatching { encoder?.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }) }
    }

    companion object {
        private const val TAG = "BridgeyWebcam"
        private const val FPS = 30
        private const val BITRATE = 8_000_000
        /** Stream id bits the Mac applies to the picture (Screen Share always sends 0). */
        const val ORIENTATION_ROTATE_180 = 1L
        const val ORIENTATION_MIRROR = 2L
    }
}
