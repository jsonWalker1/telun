package dev.telun.android

import android.content.Context
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.OpenableColumns
import android.provider.MediaStore
import android.os.SystemClock
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.util.Base64
import java.io.BufferedWriter
import java.io.BufferedInputStream
import java.io.OutputStreamWriter
import java.io.OutputStream
import java.math.BigInteger
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.CompletableDeferred
import java.io.File
import kotlinx.coroutines.CoroutineStart
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.ensureActive
import kotlin.coroutines.coroutineContext
import org.json.JSONObject
import org.json.JSONArray

sealed interface PairingState {
    data object Idle : PairingState
    data class Connecting(val peerName: String) : PairingState
    data class Connected(val deviceId: String, val peerName: String) : PairingState
    data class Failed(val message: String) : PairingState
}

enum class ClipboardSendResult {
    DELIVERED,
    EMPTY,
    DISABLED,
    NOT_CONNECTED,
    CONNECTION_LOST,
    NO_ACKNOWLEDGEMENT,
    TOO_LARGE,
    /** MD-5: several peers can receive the clipboard and none was chosen (never a fallback peer). */
    NO_TARGET,
    /** A password (marked sensitive) and "Don't send passwords" is on. */
    REFUSED_PASSWORD,
    /** A 2FA code and "Allow 2FA codes" is off. */
    REFUSED_CODE,
    /** A code or password for a Mac that does not protect it yet ([ClipboardSensitivity.MAC_CAPABILITY]). */
    MAC_TOO_OLD,
}

data class FileTransferState(
    val id: String,
    val name: String,
    val status: String,
    val active: Boolean,
    val progressPercent: Int?,
    val startedAtMillis: Long = System.currentTimeMillis(),
    val retryable: Boolean = false,
    /** MD-6: the peer the transfer belongs to, and which way it goes. */
    val deviceId: String = "",
    val peerName: String = "",
    val outgoing: Boolean = true,
    /** The file arrived (saved on the Mac / saved here), as opposed to failed or cancelled. */
    val succeeded: Boolean = false,
)

data class TrustedDevice(val id: String, val name: String)

data class RemoteBatteryStatus(val level: Int, val isCharging: Boolean)

data class RemoteStorageStatus(val usedBytes: Long, val totalBytes: Long)

data class RemoteMemoryStatus(val usedBytes: Long, val totalBytes: Long)

sealed class RemoteCpuStatus {
    data class Available(val percent: Int) : RemoteCpuStatus()
    object Unavailable : RemoteCpuStatus()
}

sealed class RemoteTemperatureStatus {
    data class Known(val thermalState: String, val celsius: Int?) : RemoteTemperatureStatus()
    object Unavailable : RemoteTemperatureStatus()
}

class PairingCoordinator(
    context: Context,
    private val localDeviceId: String,
    localDeviceName: String,
    private val settings: TelunSettings,
) {
    private val appContext = context.applicationContext
    internal val phoneAppsRequests = PhoneAppsRequests(appContext.getSharedPreferences(PhoneAppsRequests.PREFS, Context.MODE_PRIVATE))
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // TELUN NOTIFICATION++ RECONCILIATION: notification messages are sent strictly in the order
    // they were issued (a plain Dispatchers.IO launch per message can reorder them). A
    // notifications.sync snapshot must never overtake a post issued after it, or the Mac would
    // remove a notification that is actually still live on Android.
    private val notificationSendDispatcher = java.util.concurrent.Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "telun-notification-send").apply { isDaemon = true }
    }.asCoroutineDispatcher()
    // MD-9: which Mac was last reconciled as the notification target and which other Macs were
    // cleared. See refreshNotificationTarget().
    private val notificationTargets = NotificationTargetTracker()
    // BLE CONTROL PLANE: one stable target token per BLE link of the attention Mac (NotificationBle.kt).
    private val notificationLinkTokens = NotificationLinkTokens()
    // MULTI-MAC ATTENTION (Attention.kt): the one Mac notifications, calls and Now Playing go to.
    // Notification and media targets are derived from it in refreshAttention().
    private val attention = AttentionTracker().also { it.setAutoSwitching(settings.attentionAutoSwitching, 0) }
    /** The notification of the call that holds the attention lock (spec 4.4); its removal ends the lock. */
    @Volatile private var callNotificationId: String? = null
    @Volatile private var callLockGeneration = 0
    /** Phase 2: what each Mac reports about itself, its epoch ledger and the challenges (AttentionReports.kt). Memory only. */
    private val attentionReports = AttentionReports()
    /** Macs waiting for this phone to confirm turning automatic switching off (R-SET1, OD-29). */
    private val attentionSettingRequests = AttentionSettingRequests()
    private val attentionRandom = java.security.SecureRandom()
    @Volatile private var attentionGraceRefresh: Job? = null
    // MD-10: the same one-target bookkeeping for Media Continuity (reconcile = fresh state to the
    // new target, clear = "no session" to every other eligible Mac). See refreshMediaTarget().
    private val mediaTargets = NotificationTargetTracker()
    // MD-7: Web links / book handoff per peer; Mac media stays with the routed peer.
    val quickActions = QuickActions(
        appContext, scope, ::isFeatureAvailable, ::sendQuickPayload,
        sendTo = { kind, payload, deviceId -> send(deviceId, kind, payload.toString().toByteArray(Charsets.UTF_8)) },
        sendable = { applicability(FeatureApplicability.Feature.WEB_HANDOFF, it, localIsSource = true) == FeatureApplicabilityResult.OFFERED },
        receivable = { applicability(FeatureApplicability.Feature.LINK_TO_PHONE, it, localIsSource = false) == FeatureApplicabilityResult.OFFERED },
        granted = { settings.isEnabled(TelunFeature.LINKS, it) },
        peerName = { displayName(it) },
        networkReady = { requireNetwork(it) },
    )
    val mediaRemote = MediaContinuityManager(
        appContext,
        target = { mediaTargets.target },
        // P5: media.remote.state is a versioned small control message (BLE when the session is gone).
        send = { deviceId, kind, payload ->
            send(deviceId, kind, payload.toString().toByteArray(Charsets.UTF_8), deliveryClass = DeliveryClass.SMALL_CONTROL)
        },
    )
    // M1: transport/security/lifecycle foundation only - no TelunFeature gate yet (that's M3),
    // no encoder/decoder/KVM consumer wired up yet (M2/M4/M5).
    internal val videoChannel = VideoChannelManager(
        available = { mutableState.value is PairingState.Connected },
        send = ::sendQuickPayload,
        // Video, KVM and screen streaming are off for the first release (owner 2026-12-13): their sockets were keyed by the V1
        // session key, which is gone (TLS step 5). A key from the TLS session (exporter) is a later step; until then no channel opens.
        channelKeyProvider = { null },
        sessionIdProvider = { activeSession?.id },
        remoteHostProvider = { activeSession?.remoteHost },
    )
    // M2: adapts the verified screen-capture PoC onto the M1 video channel above.
    internal val screenCapture = ScreenCaptureManager(appContext, videoChannel)
    /** Webcam POC (ux 2026-11-22): the back camera on the same video channel, one stream at a time. */
    internal val webcam = CameraStreamManager(appContext, videoChannel)
    /** The routed Mac asked for the webcam (who, lens, quality, when); the phone asks the user. */
    data class WebcamRequest(val deviceId: String, val peerName: String, val lens: String?, val quality: String?,
                             val atMillis: Long = System.currentTimeMillis())
    /** After "Not now", that Mac's next requests wait this long (security review 2026-11-23, W3). */
    private val webcamDeclinedAt = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val mutableWebcamRequest = MutableStateFlow<WebcamRequest?>(null)
    val webcamRequest: StateFlow<WebcamRequest?> = mutableWebcamRequest.asStateFlow()
    /** UP-3 POC: feature messages checked in one place (see FeatureRouter). Registered in init. */
    private val features = FeatureRouter()
    /** Labs: this phone's Phone and Messages apps on the routed Mac (PhoneAppsProtocol). */
    private val phoneApps = PhoneAppsData(appContext)

    /** The router's view of one session; Phone & Messages handlers get the session back from it (R1). */
    private inner class RouterSession(val current: Session) : FeatureRouter.SessionView {
        override val id get() = current.id
        override val connected get() = mutableState.value is PairingState.Connected
        override val peerConnected get() = peers.phase(current) == PeerSessionPhase.CONNECTED
        override val routed get() = current === activeSession
        override val senderDeviceId get() = peers.connectedDeviceId(current)
        override fun acceptMessageId(id: String) = current.acceptMessageId(id)
    }

    private fun routerView(current: Session): FeatureRouter.SessionView = RouterSession(current)

    private fun registerFeatureRoutes() {
        features.register("webcam.request", "webcam.control", maxBytes = 4_096, handle = ::receiveWebcamMessage)
        features.register("video.offer", "video.accept", "video.reject", "video.stop",
                          "input.offer", "input.accept", "input.reject", "input.stop", handle = ::receiveVideoChannelMessage)
        // REL-29: Remote Start is Labs only (not registered in a release build).
        if (LabsBuild.ENABLED) {
            features.register("screenshare.remoteStart", invalid = FeatureRouter.Invalid.END_SESSION, handle = ::receiveRemoteScreenShareStart)
            features.register("screenshare.remoteStop", invalid = FeatureRouter.Invalid.END_SESSION, handle = ::receiveRemoteScreenShareStop)
        }
        // Review 2026-11-24 (P1, F4): Phone & Messages answers every Mac the user allowed, routed or not;
        // the handler checks the grant. 16 KiB: a 2,000-unit text of 4-byte characters, escaped (F6).
        features.register("phone.request", "sms.send", maxBytes = 16_384, anyPeer = true, handle = ::receivePhoneAppsMessage)
        // MMS from the Mac: the header, then the attachment in pieces (base64), over the session only.
        features.register("mms.send", "mms.chunk", maxBytes = 48_000, anyPeer = true, handle = ::receivePhoneAppsMessage)
        // A Mac asks to use Phone & Messages: only ever a request; the user decides on this phone.
        features.register("phone.enable", maxBytes = 1_024, anyPeer = true, handle = ::receivePhoneEnable)
        // The Mac turned it off for this phone: the grant ends here too (taking access away needs no consent).
        features.register("phone.disable", maxBytes = 1_024, anyPeer = true) { inbound ->
            if (inbound.sender in settings.state.value.phoneAppsMacs) revokePhoneApps(inbound.sender)
            phoneAppsRequests.clear(inbound.sender)
        }
        registerDeviceAddressedRoutes()
    }

    /** The session a routed message came on (R1: handlers never re-read the routed one). */
    private val FeatureRouter.Inbound.current: Session get() = (session as RouterSession).current

    /** MD-9: the Mac that is this phone's notification target may dismiss its notifications or act on them; the feature
     *  must be on (else the Mac is told our feature state), and nobody else is answered. */
    private fun registerNotificationCommandRoutes() {
        val mayCommand: (FeatureRouter.SessionView) -> Boolean = { view ->
            val current = (view as RouterSession).current
            if (!settings.isEnabled(TelunFeature.NOTIFICATIONS, current.remoteDeviceId)) {
                sendFeatureState()
                false
            } else {
                acceptsNotificationCommandFrom(current)
            }
        }
        features.register("notifications.dismiss", anyPeer = true, requireVersion = false, gate = mayCommand) { inbound ->
            val notificationId = inbound.payload.optString("notificationId").takeIf { it.isNotBlank() && it.length <= 512 }
                ?: throw FeatureRouter.Rejected("notification command")
            releaseAttentionCallLock(notificationId)
            TelunNotificationListenerService.dismiss(notificationId)
            diagnostics.record("notification", "dismiss_requested")
        }
        // TELUN NOTIFICATION++ macOS CLEAR ALL (docs/protocol.md): the Mac inferred that the user cleared the whole
        // Telun stack in Notification Center (macOS reports no per-notification callbacks for that). Each id goes
        // through the single-dismiss path, so every Android key of a logical notification is cancelled and the
        // resulting removals are not echoed back. Unknown ids are ignored; ids forwarded within the last minute are
        // kept. 256 ids of 64 characters: about 18 KB (parseNotificationDismissManyPayload bounds the rest).
        features.register("notifications.dismissMany", maxBytes = 24_576, anyPeer = true, gate = mayCommand) { inbound ->
            val ids = parseNotificationDismissManyPayload(inbound.raw.toString(Charsets.UTF_8))
                ?: throw FeatureRouter.Rejected("notification command")
            ids.forEach(::releaseAttentionCallLock)
            val outcomes = ids.map(TelunNotificationListenerService::dismissFromMacClearAll)
            android.util.Log.i(
                "${ProductName.DISPLAY}",
                "PLUGIN notification dismissMany received=${ids.size} " +
                    "dismissed=${outcomes.count { it == MacClearAllDismissOutcome.DISMISSED }} " +
                    "unknown=${outcomes.count { it == MacClearAllDismissOutcome.UNKNOWN }} " +
                    "tooRecent=${outcomes.count { it == MacClearAllDismissOutcome.TOO_RECENT }}",
            )
            diagnostics.record("notification", "dismiss_many_received")
        }
        // A reply carries up to 4,096 characters, escaped: the frame bound is the limit.
        features.register("notifications.action", maxBytes = 65_536, anyPeer = true, requireVersion = false, gate = mayCommand) { inbound ->
            val payload = inbound.payload
            val notificationId = payload.optString("notificationId")
            val actionToken = payload.optString("actionToken")
            val replyText = payload.optString("replyText").takeIf { payload.has("replyText") }
            val route = payload.optString("route").takeIf { payload.has("route") }
            if (!isValidNotificationActionPayload(notificationId, actionToken, replyText) || !isValidAudioRoute(route)) {
                throw FeatureRouter.Rejected("notification action")
            }
            TelunNotificationListenerService.perform(notificationId, actionToken, replyText, route)
            diagnostics.record("notification", if (replyText == null) "action_requested" else "reply_requested")
        }
    }

    /** What the target Mac may ask this phone to do besides notifications: answer a call, drive the media player,
     *  switch the keyboard. Each from the one Mac it is meant for, with the feature on. */
    private fun registerMacCommandRoutes() {
        // BCS-2: like every notification command, a call command only from the MD-9 target Mac - another paired Mac
        // must not answer, decline or hang up this phone's call.
        features.register("calls.action", requireVersion = false,
            gate = { view ->
                val current = (view as RouterSession).current
                acceptsNotificationCommandFrom(current) &&
                    (settings.isEnabled(TelunFeature.CALLS, current.remoteDeviceId) || run { sendFeatureState(); false })
            }) { inbound ->
            val current = inbound.current
            val payload = inbound.payload
            val callId = payload.optString("callId")
            val action = payload.optString("action")
            val route = payload.optString("route").takeIf { payload.has("route") }
            if (runCatching { UUID.fromString(callId) }.isFailure || action !in setOf("answer", "decline", "hangup") || !isValidAudioRoute(route)) {
                throw FeatureRouter.Rejected("call action")
            }
            // There is no per-call tracking without InCallService (see sendCallState's doc comment),
            // so this always acts on whatever call is currently ringing or active rather than
            // looking up this specific callId.
            val accepted = TelunNotificationListenerService.performCallAction(action, route)
            val ackPayload = JSONObject()
                .put("version", 1)
                .put("callId", callId)
                .put("action", action)
                .put("accepted", accepted)
                .toString()
                .toByteArray()
            current.send(featureMessage(current, "calls.action.ack", ackPayload) ?: return@register)
            diagnostics.record("calls", "action_received", outcome = "$action:${if (accepted) "accepted" else "rejected"}")
        }

        // MD-10: Media Continuity commands, accepted only from the media target Mac, the feature on for it.
        features.register("media.remote.action", maxBytes = MEDIA_REMOTE_ACTION_MAX_BYTES, anyPeer = true, requireVersion = false,
            gate = { view ->
                val current = (view as RouterSession).current
                val sender = peers.connectedDeviceId(current)
                when {
                    sender == null || !acceptsMediaRemoteAction(sender, mediaTargets.target) -> {
                        android.util.Log.i("Telun", "MEDIA action ignored: sender is not the media target Mac")
                        false
                    }
                    !settings.isEnabled(TelunFeature.MEDIA, sender) -> { sendFeatureState(); false }
                    else -> true
                }
            }) { inbound ->
            val (payload, requestId) = parseMediaRemoteAction(inbound.raw) ?: throw FeatureRouter.Rejected("media action")
            val sender = inbound.sender
            executeMediaRemoteAction(sender, payload, requestId) { ack ->
                // MD-10: the ack goes back to the session the action came from, never to another peer.
                if (peers.connectedSession(sender) === inbound.current) {
                    send(sender, "media.remote.action.ack", ack, deliveryClass = DeliveryClass.SMALL_CONTROL)
                }
            }
        }

        // REL-29: KVM is Labs only; a release build does not register the route, so the kind is unknown to it.
        if (LabsBuild.ENABLED) features.register("kvm.switchKeyboard", maxBytes = 4_096) { inbound ->
            android.util.Log.i("Telun", "KVM switchKeyboard request received from trusted peer=${inbound.current.deviceIdForLog()}")
            KvmKeyboardSwitcher.toggle(appContext)
        }
    }

    /** MD-3 / MD-4c: ping, find and telemetry address a device explicitly, so they come from any connected peer. */
    private fun registerDeviceAddressedRoutes() {
        // Phase 2 attention: a Mac reports its state and, when the user acts on it, a claim (spec 6.1, OD-1).
        features.register("attention.report", anyPeer = true, maxBytes = 512, requireVersion = false) { inbound ->
            receiveAttentionReport(inbound.sender, inbound.payload, inbound.current)
        }
        features.register("attention.setting", anyPeer = true, maxBytes = 512, requireVersion = false) { inbound ->
            receiveAttentionSetting(inbound.sender, inbound.payload, inbound.current)
        }
        features.register("ping.request", anyPeer = true,
            gate = { view ->
                val current = (view as RouterSession).current
                featureEnabled(TelunFeature.PING, current).also { if (!it) sendFeatureState() }
            }) { inbound ->
            val current = inbound.current
            Handler(Looper.getMainLooper()).post {
                android.widget.Toast.makeText(appContext, "Ping from ${current.peerName}", android.widget.Toast.LENGTH_SHORT).show()
                RingtoneManager.getRingtone(appContext, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION))?.play()
            }
            current.send(Message(kind = "ping.ack", sessionId = current.id, messageId = inbound.messageId))
            android.util.Log.i("Telun", "PLUGIN ping received")
            userActedOn(inbound.sender, current) // a Ping is a user action on that Mac
        }
        features.register("ping.ack", anyPeer = true, delivery = FeatureRouter.Delivery.SIGNAL) { inbound ->
            if (inbound.messageId.isNotEmpty() && pings.acknowledge(inbound.messageId, inbound.sender)) {
                mutablePingStatus.value = "Ping delivered to ${displayName(inbound.sender)}"
            }
        }

        val findAllowed: (FeatureRouter.SessionView) -> Boolean =
            { settings.isEnabled(TelunFeature.FIND_DEVICE, (it as RouterSession).current.remoteDeviceId) }
        features.register("find.start", anyPeer = true, requireVersion = false, gate = findAllowed) { inbound ->
            findAlertId(inbound.raw) ?: throw FeatureRouter.Rejected("find-device alertId")
            handleFindCommand(inbound.sender, inbound.raw, start = true, session = inbound.current)
        }
        features.register("find.stop", anyPeer = true, requireVersion = false) { inbound ->
            findAlertId(inbound.raw) ?: throw FeatureRouter.Rejected("find-device alertId")
            handleFindCommand(inbound.sender, inbound.raw, start = false, session = inbound.current)
        }
        features.register("find.started", "find.stopped", anyPeer = true, requireVersion = false) { inbound ->
            if (inbound.payload.optString("alertId") != "active") throw FeatureRouter.Rejected("find-device acknowledgement")
            val sender = inbound.sender
            synchronized(findLock) {
                if (peers.connectedSession(sender) !== inbound.current) return@register
                find.remoteReported(sender, inbound.kind == "find.started")
                mutableRemoteRinging.value = find.remoteRinging()
            }
        }

        features.register("battery.update", anyPeer = true, requireVersion = false,
            gate = { featureEnabled(TelunFeature.BATTERY, (it as RouterSession).current) }) { inbound ->
            val level = inbound.payload.optInt("level", -1)
            if (level !in 0..100 || inbound.payload.opt("isCharging") !is Boolean) throw FeatureRouter.Rejected("battery status")
            val battery = RemoteBatteryStatus(level, inbound.payload.getBoolean("isCharging"))
            mutableTelemetry.update { DeviceTelemetryStore.update(it, inbound.sender) { values -> values.copy(battery = battery) } }
            android.util.Log.i("Telun", "PLUGIN battery received level=$level")
        }
        // Not gated by one telemetry feature: each field block checks its own toggle (MD-4c: values belong to the sender).
        features.register("telemetry.update", maxBytes = 65_536, anyPeer = true, requireVersion = false) { inbound ->
            val current = inbound.current
            if (!applyTelemetryUpdate(inbound.sender, inbound.raw) { featureEnabled(it, current) }) throw FeatureRouter.Rejected("telemetry status")
        }
        registerNotificationCommandRoutes()
        registerMacCommandRoutes()
        features.register("telemetry.subscribe", anyPeer = true, delivery = FeatureRouter.Delivery.SIGNAL) { telemetrySubscribed(it.sender) }
        features.register("telemetry.unsubscribe", anyPeer = true, delivery = FeatureRouter.Delivery.SIGNAL) { removeTelemetrySubscriber(it.sender) }
    }

    /**
     * Labs, Phone & Messages on the Mac: answers an allowed Mac's `phone.request` in pages and sends
     * an SMS on `sms.send`. Off, not allowed, or without the permissions, the Mac is told why and
     * nothing is read.
     */
    /** Where a Phone & Messages request came from, and where its answers go: that session, or the
     *  attention Mac's BLE link while there is no session (Labs 2026-11-24). */
    private sealed interface PhoneAppsOrigin {
        val deviceId: String
        data class OverSession(val session: Session, override val deviceId: String) : PhoneAppsOrigin
        data class OverLink(override val deviceId: String) : PhoneAppsOrigin
    }

    private fun receivePhoneAppsMessage(inbound: FeatureRouter.Inbound) {
        // R1: the session the router checked, never a re-read of the routed one. Every answer is bound
        // to it and dropped once that Mac's session ends or its grant goes (QA D1).
        val session = (inbound.session as? RouterSession)?.current ?: return
        handlePhoneApps(PhoneAppsOrigin.OverSession(session, inbound.sender), inbound.kind, inbound.payload)
    }

    /** Mac -> phone `phone.enable`: records the request and tells the user; enables nothing by itself. */
    private fun receivePhoneEnable(inbound: FeatureRouter.Inbound) {
        val session = (inbound.session as? RouterSession)?.current ?: return
        val deviceId = inbound.sender
        val mac = registry.device(deviceId) ?: return // only a paired Mac
        if (phoneAppsAllowed(deviceId) && phoneApps.hasPermissions()) {
            // Already on: just tell the Mac so its status is right.
            sendPhoneApps(PhoneAppsOrigin.OverSession(session, deviceId), "phone.enable.result", JSONObject().put("version", 1).put("state", "granted"))
            return
        }
        if (phoneAppsRequests.offer(deviceId)) {
            diagnostics.record("phone_apps", "enable_requested", outcome = "asked", peer = deviceId)
            PhoneAppsRequestNotification.show(appContext, mac.name, deviceId)
        }
    }

    /** The user's answer to a request, or a change made on this phone, goes back to that Mac. */
    private fun answerPhoneEnable(deviceId: String, state: String) {
        val session = peers.connectedSession(deviceId) ?: return
        val body = JSONObject().put("version", 1).put("state", state)
        if (state != "granted") body.put("error", state)
        sendPhoneApps(PhoneAppsOrigin.OverSession(session, deviceId), "phone.enable.result", body)
    }

    /** Allow on this phone (the permissions are granted by now): this Mac may use Phone & Messages. */
    internal fun allowPhoneApps(deviceId: String) {
        phoneAppsRequests.clear(deviceId)
        if (registry.device(deviceId) == null) return // forgotten meanwhile: nothing is granted to an unknown id
        PhoneAppsRequestNotification.cancel(appContext)
        settings.setPhoneAppsMac(deviceId, true)
        answerPhoneEnable(deviceId, "granted")
    }

    /** "Not now", or the system permission was refused: nothing is enabled and the Mac is told. */
    internal fun declinePhoneApps(deviceId: String, permissionRefused: Boolean) {
        phoneAppsRequests.decline(deviceId)
        PhoneAppsRequestNotification.cancel(appContext)
        answerPhoneEnable(deviceId, if (permissionRefused) "permission" else "declined")
    }

    /** Turn off, from this phone's list: the grant ends and the Mac sees "off". */
    internal fun revokePhoneApps(deviceId: String) {
        settings.setPhoneAppsMac(deviceId, false)
        answerPhoneEnable(deviceId, "off")
    }

    /** S2: still on and still allowed, checked again for every answer that goes out. */
    private fun phoneAppsServes(deviceId: String): Boolean = settings.state.value.phoneAppsEnabled && phoneAppsAllowed(deviceId)

    /** P1: the user allowed this Mac (Settings ▸ Phone & Messages). */
    private fun phoneAppsAllowed(deviceId: String): Boolean = deviceId in settings.state.value.phoneAppsMacs

    /** User 2026-11-25: over BLE every allowed Mac, as over Wi-Fi (the per-Mac grant decides, not the
     *  notification target); one that isn't allowed is told so. */
    private fun receiveLinkPhoneApps(sender: String, kind: String, plaintext: ByteArray) {
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull() ?: return
        handlePhoneApps(PhoneAppsOrigin.OverLink(sender), kind, payload)
    }

    /** P2: texts already sent by clientId (inside the AEAD), so a replayed envelope sends nothing twice.
     *  Over the BLE link (no session object) for 10 minutes on the monotonic clock; on a session for
     *  that session's whole life too (S3). */
    private val phoneAppsSent = PhoneAppsSentIds(now = android.os.SystemClock::elapsedRealtime)

    private fun phoneAppsAlreadySent(origin: PhoneAppsOrigin, clientId: String): Boolean =
        phoneAppsSent.contains(origin.deviceId, clientId) ||
            (origin is PhoneAppsOrigin.OverSession && origin.session.sentClientIds.contains(origin.deviceId, clientId))

    /** True the first time this text is sent; false for a repeat. */
    private fun phoneAppsClaimSend(origin: PhoneAppsOrigin, clientId: String): Boolean {
        if (phoneAppsAlreadySent(origin, clientId)) return false
        phoneAppsSent.claim(origin.deviceId, clientId)
        if (origin is PhoneAppsOrigin.OverSession) origin.session.sentClientIds.claim(origin.deviceId, clientId)
        return true
    }
    /** P3/F9: one attachment read at a time per Mac. */
    private val phoneAppsMediaBusy = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    /** S2: one paged list answer over the link at a time per Mac. */
    private val phoneAppsLinkBusy = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    /** S2: waits (up to 20 s) until this Mac's link queue is at most a quarter full; false when the
     *  link went away or stayed full, and the rest of the answer is not sent. */
    private suspend fun awaitLinkRoom(deviceId: String): Boolean {
        kotlinx.coroutines.delay(100) // the page before is queued on the BLE thread first
        repeat(200) {
            val queued = synchronized(bleLock) { blePeripheral }?.queuedChunks(deviceId) ?: return false
            if (queued <= BleNotifyQueue().maxChunks / 4) return true
            kotlinx.coroutines.delay(100)
        }
        return false
    }

    /** S1 (security review 2026-11-25): who may have this phone place a call (CallRequestGate.kt).
     *  S3: 3 s between requests per Mac, 1 s overall. */
    private val callRequestTimes = HashMap<String, Long>()
    private var lastAnyCallRequestAt = 0L

    private fun callRequestGate(sender: String): CallGate {
        if (!settings.isEnabled(TelunFeature.CALLS, sender)) return CallGate.REFUSE
        val gate = callRequestGate(sender, activePeerId, settings.state.value.directCallDeviceId, phoneAppsServes(sender))
        if (gate == CallGate.REFUSE) return gate
        val now = SystemClock.elapsedRealtime()
        synchronized(callRequestTimes) {
            val last = callRequestTimes[sender]
            if ((last != null && now - last < 3_000) || (lastAnyCallRequestAt != 0L && now - lastAnyCallRequestAt < 1_000)) return CallGate.REFUSE
            callRequestTimes[sender] = now
            lastAnyCallRequestAt = now
        }
        return gate
    }

    private fun handlePhoneApps(origin: PhoneAppsOrigin, kind: String, payload: JSONObject) {
        val overLink = origin is PhoneAppsOrigin.OverLink
        val request = if (kind == "phone.request") PhoneAppsProtocol.parseRequest(payload) else null
        val refusal = when {
            !settings.state.value.phoneAppsEnabled -> "off"
            !phoneAppsAllowed(origin.deviceId) -> "not_allowed"
            !phoneApps.hasPermissions() -> "permission"
            else -> null
        }
        if (kind == "mms.send" || kind == "mms.chunk") {
            if (origin is PhoneAppsOrigin.OverSession) receiveMms(origin, kind, payload, refusal)
            return
        }
        if (kind == "sms.send") {
            val send = PhoneAppsProtocol.parseSend(payload)
            val clientId = send?.clientId ?: payload.optString("clientId").take(64)
            fun answer(ok: Boolean, error: String?) = sendPhoneApps(origin, "sms.sent",
                JSONObject().put("version", 1).put("clientId", clientId).put("ok", ok).apply { error?.let { put("error", it) } })
            when {
                refusal != null -> answer(false, refusal)
                send == null -> answer(false, if (payload.optString("body").length > PhoneAppsProtocol.MAX_BODY_CHARS) "too_long" else "invalid")
                send.subId != null && !phoneApps.isActiveSim(send.subId) -> answer(false, "sim")
                !phoneAppsClaimSend(origin, send.clientId) -> answer(false, "duplicate")
                else -> {
                    android.util.Log.i("Telun", "PHONE_APPS sms send parts=${send.body.length / 153 + 1} link=$overLink")
                    phoneApps.sendSms(send.address, send.body, send.subId) { ok, error -> answer(ok, error) }
                }
            }
            return
        }
        if (refusal != null || request == null) {
            sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.errorPayload(request, refusal ?: "invalid", payload))
            return
        }
        if (overLink && !PhoneAppsProtocol.fitsLink(request.what)) {
            sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.errorPayload(request, "wifi"))
            return
        }
        if (request.what == PhoneAppsProtocol.What.MEDIA) {
            if (!phoneAppsMediaBusy.add(origin.deviceId)) {
                sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.errorPayload(request, "busy"))
                return
            }
            scope.launch {
                try {
                    val media = phoneApps.mediaPart(request.part!!)
                    if (media == null) {
                        sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.errorPayload(request, "media_unavailable"))
                        return@launch
                    }
                    val (type, bytes) = media
                    val count = maxOf(1, (bytes.size + MmsOutgoing.CHUNK_BYTES - 1) / MmsOutgoing.CHUNK_BYTES)
                    for (index in 0 until count) {
                        val piece = bytes.copyOfRange(index * MmsOutgoing.CHUNK_BYTES, minOf(bytes.size, (index + 1) * MmsOutgoing.CHUNK_BYTES))
                        sendPhoneApps(origin, "phone.media", PhoneAppsProtocol.mediaPayload(request, type, index, count, piece))
                    }
                    android.util.Log.i("Telun", "PHONE_APPS media sent bytes=${bytes.size} pieces=$count")
                } finally {
                    phoneAppsMediaBusy.remove(origin.deviceId)
                }
            }
            return
        }
        scope.launch {
            val (items, more) = runCatching {
                when (request.what) {
                    PhoneAppsProtocol.What.CONTACTS -> phoneApps.contacts() to false
                    PhoneAppsProtocol.What.CALLS -> phoneApps.calls() to false
                    PhoneAppsProtocol.What.THREADS -> phoneApps.threads() to false
                    PhoneAppsProtocol.What.MESSAGES -> phoneApps.messages(request.threadId!!, request.before)
                    PhoneAppsProtocol.What.MEDIA -> emptyList<JSONObject>() to false
                    PhoneAppsProtocol.What.SIMS -> phoneApps.sims() to false
                    PhoneAppsProtocol.What.CONTACT -> listOfNotNull(phoneApps.contactCard(request.contactId!!)) to false
                }
            }.getOrElse {
                android.util.Log.w("Telun", "PHONE_APPS read failed what=${request.what.wire} error=${it.javaClass.simpleName}")
                sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.errorPayload(request, "read_failed"))
                return@launch
            }
            val hidden = if (request.what == PhoneAppsProtocol.What.MESSAGES && request.before == null) phoneApps.hiddenInThread(request.threadId!!) else 0
            if (overLink) {
                val (linkPages, cut) = PhoneAppsProtocol.linkPages(items, PhoneAppsProtocol.linkMaxPages(request.what))
                // S2: one list answer per Mac at a time, page by page as its link's queue drains.
                if (linkPages.size > 1 && !phoneAppsLinkBusy.add(origin.deviceId)) {
                    sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.errorPayload(request, "busy"))
                    return@launch
                }
                try {
                    for ((index, page) in linkPages.withIndex()) {
                        if (index > 0 && !awaitLinkRoom(origin.deviceId)) {
                            android.util.Log.i("Telun", "PHONE_APPS link answer stopped what=${request.what.wire} page=$index")
                            return@launch
                        }
                        sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.pagePayload(request, index, linkPages.size, page,
                            more = (more || cut) && index == linkPages.lastIndex, hidden = if (index == 0) hidden else 0))
                    }
                } finally {
                    if (linkPages.size > 1) phoneAppsLinkBusy.remove(origin.deviceId)
                }
                android.util.Log.i("Telun", "PHONE_APPS answered over link what=${request.what.wire} items=${linkPages.sumOf { it.size }} of=${items.size} pages=${linkPages.size}")
                return@launch
            }
            val pages = PhoneAppsProtocol.pages(items)
            pages.forEachIndexed { index, page ->
                sendPhoneApps(origin, "phone.page", PhoneAppsProtocol.pagePayload(request, index, pages.size, page, more = more && index == pages.lastIndex,
                                                                                  hidden = if (index == 0) hidden else 0))
            }
            android.util.Log.i("Telun", "PHONE_APPS answered what=${request.what.wire} items=${items.size} pages=${pages.size}")
        }
    }

    /** The MMS a Mac is sending right now (one at a time; a new one replaces it), and from whom. */
    private var mmsIncoming: MmsOutgoing? = null
    private var mmsIncomingFrom: Session? = null
    private val mmsLock = Any()

    /** F8: the slot goes with its session, with the feature off and when its time is up. */
    private fun clearMmsIncoming(session: Session? = null) = synchronized(mmsLock) {
        if (session == null || mmsIncomingFrom === session) { mmsIncoming = null; mmsIncomingFrom = null }
    }

    private fun receiveMms(origin: PhoneAppsOrigin.OverSession, kind: String, payload: JSONObject, refusal: String?) {
        val clientId = payload.optString("clientId").take(64)
        fun answer(ok: Boolean, error: String?, max: Int? = null) = sendPhoneApps(origin, "sms.sent",
            JSONObject().put("version", 1).put("clientId", clientId).put("ok", ok)
                .apply { error?.let { put("error", it) }; max?.let { put("max", it) } })
        // F8: a refusal answers the header once, never each of its pieces.
        if (refusal != null) { if (kind == "mms.send") answer(false, refusal); return }
        val ready: MmsOutgoing = synchronized(mmsLock) {
            if (kind == "mms.send") {
                val mms = MmsOutgoing.parse(payload) ?: run { answer(false, "invalid"); return }
                if (mms.subId != null && !phoneApps.isActiveSim(mms.subId)) { answer(false, "sim"); return }
                if (phoneAppsAlreadySent(origin, mms.clientId)) { answer(false, "duplicate"); return }
                val max = phoneApps.maxMmsBytes()
                // The SMIL, headers and text take about a kilobyte besides the attachment.
                if (mms.size + mms.body.toByteArray().size + 1_024 > max) { answer(false, "too_large", max); return }
                mmsIncoming = mms
                mmsIncomingFrom = origin.session
                return
            }
            val current = mmsIncoming
            if (current != null && System.currentTimeMillis() - current.createdAt >= 180_000) { mmsIncoming = null; mmsIncomingFrom = null }
            val mms = mmsIncoming?.takeIf { it.clientId == clientId && mmsIncomingFrom === origin.session } ?: return
            val bytes = runCatching { android.util.Base64.decode(payload.optString("data"), android.util.Base64.NO_WRAP) }.getOrNull()
            if (bytes == null || bytes.size > MmsOutgoing.CHUNK_BYTES || !mms.add(payload.optInt("index", -1), bytes)) {
                mmsIncoming = null
                mmsIncomingFrom = null
                answer(false, "invalid")
                return
            }
            if (!mms.complete) return
            mmsIncoming = null
            mmsIncomingFrom = null
            // P2: a replayed header and pieces after this one send nothing.
            if (!phoneAppsClaimSend(origin, mms.clientId)) { answer(false, "duplicate"); return }
            mms
        }
        val pdu = MmsPdu.sendRequest(ready.address, ready.body, listOf(ready.part()))
        android.util.Log.i("Telun", "PHONE_APPS mms send type=${ready.contentType} bytes=${pdu.size}")
        phoneApps.sendMms(pdu, ready.subId) { ok, error ->
            android.util.Log.i("Telun", "PHONE_APPS mms sent ok=$ok error=${error ?: "-"}")
            answer(ok, error)
        }
    }

    /** Where a change hint goes: every allowed Mac's session, and the attention Mac's BLE link when it
     *  has no session (the grant is checked here; attention only picks the link). */
    private fun phoneAppsWatchOrigins(): List<PhoneAppsOrigin> {
        val allowed = settings.state.value.phoneAppsMacs
        val sessions = allowed.mapNotNull { id -> peers.connectedSession(id)?.let { PhoneAppsOrigin.OverSession(it, id) } }
        val attentionMac = attention.target
        val linked = attentionMac != null && attentionMac in allowed && sessions.none { it.deviceId == attentionMac } &&
            synchronized(bleLock) { blePeripheral }?.status()?.links?.containsKey(attentionMac) == true
        return if (linked) sessions + PhoneAppsOrigin.OverLink(attentionMac!!) else sessions
    }

    /** Session: in order on its outbox (pages must arrive in sequence), only while that Mac is still
     *  connected on it and allowed. Link: one message to the attention Mac, within the link's size. */
    private fun sendPhoneApps(origin: PhoneAppsOrigin?, kind: String, payload: JSONObject) {
        val bytes = payload.toString().toByteArray(Charsets.UTF_8)
        when (origin) {
            null -> return
            is PhoneAppsOrigin.OverLink -> {
                // A refusal still reaches the Mac, so it can say why; data only while it is allowed and
                // the feature on (S2: also for answers queued before a revoke).
                if (!payload.has("error") && !phoneAppsServes(origin.deviceId)) return
                if (bytes.size > BleWire.MAX_MESSAGE_PLAINTEXT) {
                    diagnostics.record("phone_apps", "ble_message_not_sent", outcome = "too_large", peer = origin.deviceId)
                    return
                }
                synchronized(bleLock) { blePeripheral }?.sendMessage(origin.deviceId, kind, bytes)
            }
            is PhoneAppsOrigin.OverSession -> {
                val current = origin.session
                // S2: a revoked grant or the feature turned off stops what is still queued, except a refusal.
                fun stillThere() = peers.connectedDeviceId(current) == origin.deviceId &&
                    (payload.has("error") || phoneAppsServes(origin.deviceId))
                if (!stillThere()) return
                current.outbox.enqueue {
                    if (!stillThere()) return@enqueue
                    featureMessage(current, kind, bytes)?.let(current::send)
                }
            }
        }
    }

    fun clearWebcamRequest(declined: Boolean) {
        val request = mutableWebcamRequest.value
        mutableWebcamRequest.value = null
        if (declined) {
            request?.let { webcamDeclinedAt[it.deviceId] = System.currentTimeMillis() }
            sendWebcamState()
        }
    }

    /**
     * Start from the request's notification (review 2026-11-23, W1): the request must still be the
     * routed Mac's own, fresh, with Webcam on in Labs; otherwise null and the camera does not start.
     * The stream always goes to the routed Mac, so a request from a Mac that is no longer routed is void.
     */
    fun takeWebcamRequest(): WebcamRequest? {
        val request = mutableWebcamRequest.value ?: return null
        mutableWebcamRequest.value = null
        val routed = activeSession?.let { peers.connectedDeviceId(it) }
        val fresh = System.currentTimeMillis() - request.atMillis < WEBCAM_REQUEST_TTL_MS
        return request.takeIf { it.deviceId == routed && fresh && settings.state.value.webcamEnabled }
    }
    // Part 3 KVM POC: binds the same-frozen input channel to real Android input injection -
    // independent of screenCapture above (see KvmInputInjector's doc comment).
    internal val kvmInput = KvmInputInjector(appContext, videoChannel)
    private val mutableState = MutableStateFlow<PairingState>(PairingState.Idle)
    val state: StateFlow<PairingState> = mutableState.asStateFlow()
    private val identityPrefs = context.applicationContext.getSharedPreferences("telun.identity", Context.MODE_PRIVATE)
    /** Null while this phone's own key is lost ([IdentityLifecycle]); only Reset identity sets it again. */
    @Volatile private var identity: TelunIdentityKey? =
        AndroidKeystoreIdentityKey.open(hadIdentity = identityPrefs.getBoolean(KEY_IDENTITY_CREATED, false)).also { key ->
            if (key == null) {
                android.util.Log.w("Telun", "IDENTITY key missing for this installation's identity; recovery needed, not creating one")
            } else {
                identityPrefs.edit().putBoolean(KEY_IDENTITY_CREATED, true).commit()
                android.util.Log.i("Telun", "IDENTITY loaded securityLevel=${key.securityLevel()} created=${key.created}")
            }
        }
    private val mutableIdentityLost = MutableStateFlow(identity == null)
    private val resetting = java.util.concurrent.atomic.AtomicBoolean(false)
    /** Set when this phone's own key is lost: only then is Reset identity offered. Never set by a peer. */
    val identityLost: StateFlow<Boolean> = mutableIdentityLost.asStateFlow()

    /** Where this phone's identity key lives, as Android reports it; null while there is no key. */
    internal fun identitySecurityLevel(): IdentitySecurityLevel? = identity?.securityLevel()
    private val mutableBlockedDeviceIds = MutableStateFlow<Set<String>>(emptySet())
    /**
     * Paired devices whose last authenticated confirm proved a key other than their pin. Shown in the
     * device list; nothing is offered for them except Forget (a pin never changes over the network).
     */
    val blockedDeviceIds: StateFlow<Set<String>> = mutableBlockedDeviceIds.asStateFlow()
    private val mutablePeerIdentityLost = MutableStateFlow<Set<String>>(emptySet())
    /** Paired here, but the device says it lost its own security key (`identity_lost`): a hint only. */
    val peerIdentityLostDeviceIds: StateFlow<Set<String>> = mutablePeerIdentityLost.asStateFlow()
    /** TLS-30: Macs that forgot this phone (said so) or may have (keep refusing it); guarded by itself. See [ForgottenThere]. */
    private val forgottenThere = ForgottenThere()
    /** TLS-30: Forgets waiting for their notice (see [PendingForgets]). */
    private val pendingForgets = PendingForgets(
        scope, { registry.trustGeneration(it) }, { forgetDevice(it) }, { id, outcome -> diagnostics.record("trust", "forget_notice", outcome, peer = id) },
    )
    private val mutableForgottenThere = MutableStateFlow<Set<String>>(emptySet())
    /** TLS-30: paired here, but the Mac may no longer have the pairing (its dials were refused again and again). A hint only; the dials go on. */
    val forgottenThereDeviceIds: StateFlow<Set<String>> = mutableForgottenThere.asStateFlow()
    private val mutableForgotThisPhone = MutableStateFlow<Set<String>>(emptySet())
    /** TLS-30: the Mac said over its own authenticated session that it forgot this phone; not dialled again until it authenticates again. */
    val forgotThisPhoneDeviceIds: StateFlow<Set<String>> = mutableForgotThisPhone.asStateFlow()
    private val mutableStillPairedThere = MutableStateFlow<Map<String, String>>(emptyMap())
    /** Unknown here, but the device still has an old pairing with this phone (deviceId → name). */
    val stillPairedThere: StateFlow<Map<String, String>> = mutableStillPairedThere.asStateFlow()
    private val pairAgain = PairAgainList()
    private val mutableDevicesToPairAgain = MutableStateFlow<List<String>>(emptyList())
    /** Names of the Macs this phone was paired with before Reset identity (in memory only, no trust). */
    val devicesToPairAgain: StateFlow<List<String>> = mutableDevicesToPairAgain.asStateFlow()
    // MULTI-DEVICE CORE (DeviceCore.kt): trust + presence per deviceId and one independent
    // PeerSession per device. Nothing below the routing seam is limited to a single peer.
    // N4: a Forget that has begun and is not verified complete keeps the device untrusted (RevocationLedger).
    private val trustPrefs = context.applicationContext.getSharedPreferences("telun.trust", Context.MODE_PRIVATE)
    // The marker that proves the ledger file was not lost lives in the trust file, another file (RevocationLedger, C2.3 L4).
    private val revocations = RevocationLedger(context.applicationContext.getSharedPreferences("telun.revoked", Context.MODE_PRIVATE), markerStore = trustPrefs)
    /** The trust registry itself, also for the TLS adapters (pins, trust generation). */
    private val trustStore = AndroidTrustRegistry(trustPrefs, revocations)
    private val registry = DeviceRegistry(trustStore)
    /** The TLS connection registry, once something creates one (null today: no TLS listener or dialer exists yet). Forget and Reset identity end its sessions. */
    @Volatile internal var tlsSessions: TlsSessionTerminating? = null
    /** The pin transactions under one lock (QR pin write, Forget, completion guard); see TrustTransactions. */
    private val trust = TrustTransactions(registry) { tlsSessions }
    /**
     * C2.4/C2.6: this phone's identity as the TLS layer sees it (ACTIVE / ROTATING / UNAVAILABLE / RECOVERY_REQUIRED). Its transitions run under the same trust lock as TLS
     * registration and Forget. Whatever creates a TlsConnectionRegistry passes this lifecycle in its Environment (mandatory) and builds signers with it.
     */
    internal val tlsIdentity = TlsIdentityLifecycle(
        read = { IdentityReads.of(identity) },
        transaction = { body -> trust.underLock { body() } },
        store = PreferencesRotationStore(identityPrefs),
        onInternalError = { what, t -> android.util.Log.w("Telun", "TLS identity: $what: ${t.javaClass.simpleName}") },
        // After an interrupted rotation the key that is found must sign a fresh challenge again before it can become ACTIVE (F6).
        prove = { key -> identity?.let { current -> IdentityProof.check(key) { current.signNonInteractive(it) } } ?: IdentityProof.Outcome.UNAVAILABLE },
    )
    private val peers = PeerSessionManager<Session>(localDeviceId)
    private val tlsEnds = TlsSessionEnds(peers, { it.tls }, ::endAfterTlsEnd, { it.tlsEnded() })
    private val mediaActionIdempotency = MediaActionIdempotency(now = SystemClock::elapsedRealtime)
    private val mediaContinuityBle = MediaContinuityBle()
    /** P5: media states over BLE, latest wins (players emit bursts; each would be a notification). */
    private val bleMediaStates = BleMediaStateCoalescer(schedule = { delayMs, block -> scope.launch { delay(delayMs); block() } })
    /** P5: re-evaluates the media target when a waiting Mac's grace ends (see MediaContinuityBle). */
    @Volatile private var mediaGraceRefresh: Job? = null
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val bleMediaActions = Dispatchers.IO.limitedParallelism(1)
    // BLE CONTROL PLANE (BleControlPlane.kt): other small control messages from a link, one at a time;
    // what each peer took in its last session; clipboard ids already applied over BLE.
    private val bleControlMessages = Dispatchers.IO.limitedParallelism(1)
    private val linkCapabilities = LinkCapabilities(
        object : LinkCapabilityStorage {
            override fun loadLinkCapabilities() = settings.linkCapabilityRecords()
            override fun saveLinkCapabilities(deviceId: String, encoded: String) = settings.saveLinkCapabilityRecord(deviceId, encoded)
            override fun removeLinkCapabilities(deviceId: String) = settings.removeLinkCapabilityRecord(deviceId)
        },
        trustedDeviceIds = registry.trustedDeviceIds(),
    )
    private val linkClipboardIds = RecentLinkMessageIds()
    @Volatile private var lastLinkDevices: Set<String> = emptySet()
    private val mutableBluetoothLinkedDeviceIds = MutableStateFlow<Set<String>>(emptySet())
    /** BLE CONTROL PLANE: devices with an authenticated BLE link; the UI lists them as connected over Bluetooth. */
    val bluetoothLinkedDeviceIds: StateFlow<Set<String>> = mutableBluetoothLinkedDeviceIds.asStateFlow()
    // Macs whose session still exists here but which already reach this phone over their BLE link.
    private val sessionSuspect: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    // BLE TRANSPORT (Phase B1, BlePeripheral.kt): created only while the flag is on. A separate
    // authenticated channel to trusted devices: never a session, never routed to by any feature.
    private val bleLock = Any()
    private var blePeripheral: BlePeripheral? = null
    val trustedDeviceIds: StateFlow<Set<String>> = registry.trustedDeviceIdsFlow
    val trustedDevices: StateFlow<List<TrustedDevice>> = registry.trustedDevicesFlow
    /**
     * COMPATIBILITY SEAM. Today's features are single-peer, so they use [activeSession]: the session
     * of the routed device ([DeviceRouting.activePeer]). This is routing only - inactive sessions
     * stay connected and authenticated and keep their own capabilities. Migrating a feature to
     * multi-device means replacing its `activeSession` with [send] (to: deviceId) /
     * `peers.connectedSession(deviceId)` and reading the sender with `peers.connectedDeviceId(session)`.
     */
    @Volatile private var activePeerId: String? = null
    private val activeSession: Session? get() = activePeerId?.let(peers::session)
    /** MD-1: per-device lifecycle events (session started/ended, authorization changed). */
    val peerLifecycle = PeerLifecycle()
    private val localProfile = DeviceProfile(
        DevicePlatform.ANDROID,
        DeviceKind.fromHint(LocalDevice.deviceTypeFor(appContext.resources.configuration.smallestScreenWidthDp)),
    )
    @Volatile private var authorizationSnapshot: Pair<Map<TelunFeature, Boolean>, Map<String, Map<TelunFeature, Boolean>>> =
        settings.state.value.globalFeatures to settings.state.value.deviceFeatures
    private val coreLock = Any()
    @Volatile private var running = false
    @Volatile private var failureMessage: String? = null
    private val reconnectJobs = ConcurrentHashMap<String, Job>()
    private val reconnectAttempts = ConcurrentHashMap<String, Int>()
    private val anyPeerConnected = MutableStateFlow(false)
    @Volatile private var localDeviceName = localDeviceName
    private val mutableClipboardStatus = MutableStateFlow<String?>(null)
    val clipboardStatus: StateFlow<String?> = mutableClipboardStatus.asStateFlow()
    /** MD-5: clipboard sends per (deviceId, messageId), and one completion per send. */
    private val clipboardSends = ClipboardSends()
    private val clipboardCompletions = ConcurrentHashMap<String, (ClipboardSendResult) -> Unit>()
    /** Sends of a code or password, so their delivery says that it clears from the Mac in a minute. */
    private val clipboardSensitiveSends = ConcurrentHashMap<String, Pair<SensitiveKind, String>>()
    /** ux 2026-12-28: the first refused 2FA code of a user the setup guide never asked: the device it was for (the app asks once). */
    private val mutableTwoFactorCodesPrompt = MutableStateFlow<String?>(null)
    val twoFactorCodesPrompt: StateFlow<String?> = mutableTwoFactorCodesPrompt
    @Volatile private var twoFactorCodesPromptAt = 0L
    // MD-6: every transfer belongs to one peer and is keyed (deviceId, transferId).
    private val pendingFileAccepts = FileTransferTable<CompletableDeferred<Boolean>>()
    private val pendingFileCompletions = FileTransferTable<CompletableDeferred<Boolean>>()
    private val mutableFileTransferStatus = MutableStateFlow<String?>(null)
    /** Files shared to a Mac while it was away, sent when it is back (ux 2026-11-21). */
    private val outbox = FileOutbox(appContext)
    private val deviceForget = DeviceForget(revocations, registry, settings, outbox::clear)
    private val mutableQueuedFiles = MutableStateFlow(outbox.apply { prune() }.counts())
    val queuedFiles: StateFlow<Map<String, Int>> = mutableQueuedFiles.asStateFlow()
    val fileTransferStatus: StateFlow<String?> = mutableFileTransferStatus.asStateFlow()
    private val mutableFileTransferActive = MutableStateFlow(false)
    val fileTransferActive: StateFlow<Boolean> = mutableFileTransferActive.asStateFlow()
    private val mutableFileTransfers = MutableStateFlow<Map<String, FileTransferState>>(emptyMap())
    val fileTransfers: StateFlow<Map<String, FileTransferState>> = mutableFileTransfers.asStateFlow()
    private val recentFilesStore = RecentFiles.Store(context.applicationContext.getSharedPreferences("telun.recent_files", Context.MODE_PRIVATE))
    private val mutableRecentFiles = MutableStateFlow(recentFilesStore.load())
    private val mutableClipboardArrivals = MutableStateFlow(0)
    /** Bumped each time a Mac's clipboard lands on this phone (the camera ring blinks). */
    val clipboardArrivals: StateFlow<Int> = mutableClipboardArrivals.asStateFlow()
    /** Clipboard sends a Mac confirmed (the camera pill's "clipboard sent"). */
    private val mutableClipboardDeliveries = MutableStateFlow(0)
    val clipboardDeliveries: StateFlow<Int> = mutableClipboardDeliveries.asStateFlow()

    /** Home's Recently Received: files from Macs, newest first (the files stay in Download/Telun). */
    val recentFiles: StateFlow<List<RecentFile>> = mutableRecentFiles.asStateFlow()

    /** null: clear the list. The files themselves are not touched. */
    fun removeRecentFiles(uris: Set<String>?) {
        mutableRecentFiles.update { RecentFiles.removing(uris, it) }
        recentFilesStore.save(mutableRecentFiles.value)
    }
    private val mutablePhoneRinging = MutableStateFlow(false)
    val phoneRinging: StateFlow<Boolean> = mutablePhoneRinging.asStateFlow()
    /** MD-3: Find Device state per device; [remoteRinging] = peers confirmed ringing for us. */
    private val find = FindDeviceState()
    /**
     * Serializes every Find decision with the ring sound and the published state: sessions run
     * their read loops in parallel, so a state change, the sound start/stop and the publish must
     * happen as one step.
     */
    private val findLock = Any()
    private val mutableRemoteRinging = MutableStateFlow<Set<String>>(emptySet())
    val remoteRinging: StateFlow<Set<String>> = mutableRemoteRinging.asStateFlow()
    /**
     * Bumped whenever any device's session, capabilities or grants change, so device pickers
     * (Ping/Find targets) refresh even for devices that are not the routed one.
     */
    private val mutableDeviceDirectoryRevision = MutableStateFlow(0)
    val deviceDirectoryRevision: StateFlow<Int> = mutableDeviceDirectoryRevision.asStateFlow()
    /** MD-4c: the latest telemetry of each peer, keyed by deviceId (never by routing). */
    private val mutableTelemetry = MutableStateFlow<Map<String, DeviceTelemetry>>(emptyMap())
    val telemetry: StateFlow<Map<String, DeviceTelemetry>> = mutableTelemetry.asStateFlow()
    /** This phone's latest battery (from the system broadcast) and what each peer last got. */
    @Volatile private var localBattery: RemoteBatteryStatus? = null
    private val lastSentBattery = ConcurrentHashMap<String, RemoteBatteryStatus>()
    @Volatile private var previousCpuSample: CpuSample? = null
    // Storage/memory/CPU/temperature are on-demand only, battery-conscious: nothing is sampled or
    // sent while no peer displays this phone. A peer's open panel subscribes; closing it
    // unsubscribes. MD-4c: subscribers are per peer; each gets the values every ~3s.
    private val telemetrySubscribers = TelemetrySubscribers()
    @Volatile private var telemetrySamplingJob: Job? = null
    /** MD-4c display side: the peer our own dashboard shows (survives that peer's reconnects). */
    private val telemetrySubscription = TelemetrySubscription()
    private val mutablePingStatus = MutableStateFlow<String?>(null)
    val pingStatus: StateFlow<String?> = mutablePingStatus.asStateFlow()
    /** MD-3: Ping requests per device. */
    private val pings = PingRequests()
    // Advanced Screen Continuity - Remote Start: peer name of a trusted Mac's remote-start request
    // that still needs the user to complete Android's mandatory MediaProjection consent (Case B).
    // Non-null exactly while TelunConnectionService's notification is showing; cleared once the
    // user acts (MainActivity relaunch with EXTRA_REMOTE_START) or the request goes stale.
    private val mutableRemoteScreenShareRequest = MutableStateFlow<String?>(null)
    val remoteScreenShareRequest: StateFlow<String?> = mutableRemoteScreenShareRequest.asStateFlow()
    private var pendingRemoteStartRequestId: String? = null
    private val mutableRemoteFeatures = MutableStateFlow(defaultFeatureState())
    val remoteFeatures: StateFlow<Map<TelunFeature, Boolean>> = mutableRemoteFeatures.asStateFlow()
    private val incomingFiles = FileTransferTable<IncomingFileTransfer>()
    /** Macs whose last received file finished while more of their files were still coming. */
    private val receivingMore = java.util.Collections.synchronizedSet(mutableSetOf<String>())
    /** A folder batch's top folder as saved here ("sender:batch:Holiday" → "Holiday (2)"). */
    private val folderRoots = java.util.concurrent.ConcurrentHashMap<String, String>()
    /** Bytes offered per folder batch ("sender:batch"), and the batches stopped at the limit. */
    private val folderBatchBytes = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val folderBatchStopped = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val cancelledFileTransfers = CancelledFileTransfers()
    private val outgoingFileJobs = FileTransferTable<Job>()
    /** The source of each outgoing transfer, kept for Retry (to the same peer). */
    private val outgoingFileSources = ConcurrentHashMap<FileTransferKey, Uri>()
    val deviceId: String get() = localDeviceId
    private var findRingtone: Ringtone? = null
    // PERSISTENT DIAGNOSTICS V1: every event also goes to rotating JSONL files in files/diagnostics.
    private val diagnostics = TelunDiagnostics(
        log = DiagnosticLog(java.io.File(appContext.filesDir, "diagnostics")),
        mono = SystemClock::elapsedRealtime,
    )
    // CONNECTIVITY DIAGNOSTICS V1: per-peer outages, the last one kept across app restarts.
    private val diagnosticWrites = DiagnosticWriteCounter()
    private val linkOutages = LinkOutageTracker(CountingOutageStore(SharedPreferencesOutageStore(appContext), diagnosticWrites))
    // R3a SHADOW RETRY POLICY: predicts what a candidate retry policy would do. Fed from the real
    // connection paths below; its verdicts are never read back, so connection behavior is unchanged.
    private val retryShadow = RetryShadow(
        store = SharedPreferencesShadowStore(appContext),
        writes = diagnosticWrites,
        diagnosticsTotal = { diagnostics.recordedTotal },
        record = { event, outcome, peer, attempts ->
            diagnostics.record("shadow", event, outcome, peer = peer, attempts = attempts, kind = DiagnosticEvent.KIND_PREDICTION)
        },
        onAttempt = { entry ->
            diagnostics.record(
                "attempt", entry.event, entry.result, peer = entry.peer, durationMs = entry.durationMs,
                attempt = entry.n, session = entry.session, data = entry.facts,
            )
        },
    )
    private val remoteCallRequest = RemoteCallRequest(appContext)

    // Continuity Core reliability: without these, the CPU can suspend and the Wi-Fi radio can
    // enter power-save mode while the phone is screen-off/idle, both silently delaying the
    // heartbeat read-timeout well past its coded 30s/90s threshold (confirmed live during the
    // Continuity Core audit: a real session took 136s to detect instead of the coded 30s). Scoped
    // strictly to Connected via the state collector below so idle/disconnected periods cost
    // nothing - mirrors ScreenCaptureManager's existing wake-lock convention.
    private val powerManager = appContext.getSystemService(PowerManager::class.java)
    private val wifiManager = appContext.getSystemService(WifiManager::class.java)
    private val connectivityManager = appContext.getSystemService(ConnectivityManager::class.java)
    // R3a attempt journal: read-only network facts for diagnostics (never binds or routes sockets).
    private val networkProbe = AndroidNetworkProbe(connectivityManager)
    private var connectionWakeLock: PowerManager.WakeLock? = null
    private var connectionWifiLock: WifiManager.WifiLock? = null
    private var networkCallbackRegistered = false
    private var lastNetworkLossHandledElapsedMs = 0L
    @Volatile private var lastLinkSignature: String? = null
    private val presenceTracker = PresenceTracker()
    private val presenceDebouncer = PresenceDebouncer()
    private val presenceFlushArmed = java.util.concurrent.atomic.AtomicBoolean(false)
    private val reconnectDecisions = ReconnectDecisionLog()
    private var powerReceiverRegistered = false

    // PERSISTENT DIAGNOSTICS V1: screen and idle (doze) changes, observation only - a dozing phone
    // explains slow detection and delayed reconnects.
    private val powerReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: Context, intent: android.content.Intent) {
            when (intent.action) {
                android.content.Intent.ACTION_SCREEN_ON -> diagnostics.record("power", "screen", "on")
                android.content.Intent.ACTION_SCREEN_OFF -> diagnostics.record("power", "screen", "off")
                PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED ->
                    diagnostics.record("power", "device_idle", if (powerManager?.isDeviceIdleMode == true) "on" else "off")
                PowerManager.ACTION_POWER_SAVE_MODE_CHANGED ->
                    diagnostics.record("power", "power_save", if (powerManager?.isPowerSaveMode == true) "on" else "off")
            }
        }
    }

    /**
     * HOTSPOT: the tethering module (not the system uid) sends TETHER_STATE_CHANGED, so a RECEIVER_NOT_EXPORTED receiver never
     * got it (audit C-17, hardware 2026-12-26: a hotspot turned on during a live link was never announced; the Mac on it dialled
     * an old hostname for good). Exported is safe even if an app spoofed it (review I-1): no extras are read, it only re-reads this phone's own interfaces. The address may
     * come a moment after the state change, so it looks again shortly after; `watchHotspot` is the safety net.
     */
    private val tetherReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: Context, intent: android.content.Intent) {
            if (intent.action != TETHER_STATE_CHANGED) return
            scope.launch {
                announceHotspotToLinks()
                delay(3_000)
                announceHotspotToLinks()
            }
        }
    }
    private var tetherReceiverRegistered = false

    /**
     * HOTSPOT safety net (audit C-17): while a linked Mac has no TCP session, the hotspot is looked at every
     * [HOTSPOT_RECHECK_MILLIS] and a change is announced (announceHotspot sends only a change). Nothing runs while every linked
     * Mac has its session.
     */
    private var hotspotWatch: Job? = null

    private fun watchHotspot() {
        if (hotspotWatch?.isActive == true) return
        hotspotWatch = scope.launch {
            while (true) {
                delay(HOTSPOT_RECHECK_MILLIS)
                if (running && lastLinkDevices.any { peers.connectedSession(it) == null }) announceHotspotToLinks()
            }
        }
    }

    /** HOTSPOT: what the last `net.hotspot` told each linked Mac; an unchanged hotspot is not resent. */
    private val hotspotAnnounced = java.util.concurrent.ConcurrentHashMap<String, List<String>>()

    /**
     * This phone's hotspot addresses now (HotspotAnnounce.addresses): up interfaces that are no Android Network, or only a
     * local one (Android 15+ registers the hotspot as a LOCAL_NETWORK, seen on the S23 2026-12-25).
     */
    private fun currentHotspotAddresses(): List<String> = runCatching {
        val networkInterfaces = connectivityManager?.allNetworks.orEmpty()
            .filterNot { network ->
                Build.VERSION.SDK_INT >= 35 &&
                    connectivityManager?.getNetworkCapabilities(network)?.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_LOCAL_NETWORK) == true
            }
            .mapNotNull { connectivityManager?.getLinkProperties(it)?.interfaceName }.toSet()
        val interfaces = java.net.NetworkInterface.getNetworkInterfaces().toList()
            .filter { it.isUp && !it.isLoopback }
            .associate { iface -> iface.name to iface.inetAddresses.toList().filterIsInstance<java.net.Inet4Address>().mapNotNull { it.hostAddress } }
        HotspotAnnounce.addresses(interfaces, networkInterfaces)
    }.getOrDefault(emptyList())

    /**
     * HOTSPOT: tells [deviceId] over its authenticated link where this phone's hotspot is (an empty list: off). Sent whatever
     * the session does; the Mac only keeps it and dials it while discovery has nothing and the Mac is in that subnet.
     */
    private fun announceHotspot(deviceId: String, force: Boolean = false) {
        if (deviceId !in registry.trustedDeviceIds()) return
        val addresses = currentHotspotAddresses()
        if (!force && hotspotAnnounced[deviceId] == addresses) return
        if (synchronized(bleLock) { blePeripheral }?.sendMessage(deviceId, HotspotAnnounce.KIND, HotspotAnnounce.payload(addresses)) == true) {
            hotspotAnnounced[deviceId] = addresses
            diagnostics.record("net", "hotspot_announced", if (addresses.isEmpty()) "off" else "on", peer = deviceId)
        }
    }

    private fun announceHotspotToLinks() = lastLinkDevices.forEach { announceHotspot(it) }

    private fun registerPowerReceiver() {
        if (powerReceiverRegistered) return
        val filter = android.content.IntentFilter().apply {
            addAction(android.content.Intent.ACTION_SCREEN_ON)
            addAction(android.content.Intent.ACTION_SCREEN_OFF)
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        }
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                appContext.registerReceiver(powerReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                appContext.registerReceiver(powerReceiver, filter)
            }
        }.onSuccess { powerReceiverRegistered = true }
        if (!tetherReceiverRegistered) runCatching {
            val tether = android.content.IntentFilter(TETHER_STATE_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) {
                appContext.registerReceiver(tetherReceiver, tether, Context.RECEIVER_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                appContext.registerReceiver(tetherReceiver, tether)
            }
        }.onSuccess { tetherReceiverRegistered = true }
    }

    private fun defaultNetworkType(network: Network): String = runCatching {
        val capabilities = connectivityManager?.getNetworkCapabilities(network)
        when {
            capabilities == null -> "unknown"
            capabilities.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            capabilities.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            capabilities.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
    }.getOrDefault("unknown")

    // Neither platform previously reacted to a network change for the *control* connection - only
    // Android's mDNS discovery layer did (NsdDiscoveryService's own NetworkCallback, scoped to
    // restarting discovery). This lets a genuine "the network is gone" signal close a likely-dead
    // session immediately instead of waiting out the full heartbeat timeout. Debounced the same way
    // NsdDiscoveryService.restartNsd() debounces its own NetworkCallback, for the same reason: avoid
    // reacting to bursts of transient callback churn. Reacts only to onLost (not the noisier
    // onCapabilitiesChanged) and only closes the socket - the existing read-loop exit/cleanup path
    // and reconnect backoff handle everything else unchanged.
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        // R3a: observation only - a Wi-Fi default network is a significant event for the shadow policy.
        override fun onAvailable(network: Network) {
            val wifi = runCatching {
                connectivityManager?.getNetworkCapabilities(network)?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true
            }.getOrDefault(false)
            if (wifi) retryShadow.event(RetryTrigger.NETWORK)
            diagnostics.record("net", "default_available", if (wifi) "wifi" else defaultNetworkType(network))
        }

        // PERSISTENT DIAGNOSTICS V1: observation only (address families of the default network).
        override fun onLinkPropertiesChanged(network: Network, linkProperties: android.net.LinkProperties) {
            val addresses = linkProperties.linkAddresses.mapNotNull { it.address }
            defaultNetworkAddresses[network] = addresses.toSet() // C-08: which sessions a loss of this network ends
            val signature = "ipv4=${addresses.count { it is java.net.Inet4Address }}_ipv6=${addresses.count { it is java.net.Inet6Address }}"
            if (signature == lastLinkSignature) return
            lastLinkSignature = signature
            diagnostics.record("net", "default_addresses_changed", signature)
        }

        override fun onLost(network: Network) {
            val now = SystemClock.elapsedRealtime()
            lastLinkSignature = null
            val lostAddresses = defaultNetworkAddresses.remove(network) // also when debounced (no stale entry)
            if (!shouldActOnNetworkLoss(lastNetworkLossHandledElapsedMs, now)) {
                diagnostics.record("net", "default_lost", "debounced")
                return
            }
            lastNetworkLossHandledElapsedMs = now
            if (!anyPeerConnected.value) {
                diagnostics.record("net", "default_lost", "no_session")
                return
            }
            val sessions = peers.identifiedSessions()
            val closing = sessions.filter { sessionRanOnLostNetwork(it.localAddress, lostAddresses) }
            android.util.Log.w("Telun", "CONNECTION network lost (ConnectivityManager.onLost) - closing ${closing.size} of ${sessions.size} sessions")
            // C-08: how many sessions the loss ended and how many ran over another network (the hotspot) and stay.
            diagnostics.record("net", "default_lost", if (closing.isEmpty()) "sessions_kept" else "closing_sessions",
                data = mapOf("closed" to closing.size, "kept" to sessions.size - closing.size))
            closing.forEach {
                if (it.closeReason == null) it.closeReason = LinkReason.NETWORK_LOST
                it.close()
            }
        }
    }

    /** C-08: the addresses of each default network seen, so its loss ends only the sessions that ran over it. */
    private val defaultNetworkAddresses = java.util.concurrent.ConcurrentHashMap<Network, Set<java.net.InetAddress>>()

    @Suppress("DEPRECATION")
    private fun acquireConnectionLocksIfNeeded() {
        if (connectionWakeLock == null) {
            runCatching {
                powerManager?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Telun:Connection")?.apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }.onSuccess { connectionWakeLock = it }
                .onFailure { android.util.Log.w("Telun", "CONNECTION wake lock acquire failed: ${it.javaClass.simpleName}") }
        }
        if (connectionWifiLock == null) {
            runCatching {
                wifiManager?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "Telun:Connection")?.apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }.onSuccess { connectionWifiLock = it }
                .onFailure { android.util.Log.w("Telun", "CONNECTION wifi lock acquire failed: ${it.javaClass.simpleName}") }
        }
    }

    private fun releaseConnectionLocksIfNeeded() {
        connectionWakeLock?.let { lock -> runCatching { if (lock.isHeld) lock.release() } }
        connectionWakeLock = null
        connectionWifiLock?.let { lock -> runCatching { if (lock.isHeld) lock.release() } }
        connectionWifiLock = null
    }

    init {
        registerFeatureRoutes()
        scope.launch(kotlinx.coroutines.Dispatchers.IO) { phoneApps.removeLeftoverMms() }
        // Labs, Phone & Messages: a new text or call tells the routed Mac to refresh (debounced).
        scope.launch {
            settings.state.map { it.phoneAppsEnabled }.distinctUntilChanged().collect { enabled ->
                if (enabled) phoneApps.watch { what ->
                    val hint = JSONObject().put("version", 1).put("what", what)
                    phoneAppsWatchOrigins().forEach { sendPhoneApps(it, "phone.changed", hint) }
                } else {
                    phoneApps.stopWatching()
                    clearMmsIncoming()
                }
            }
        }
        // Webcam: every change (on, lens, pause, notice, off) goes to the routed Mac at once.
        scope.launch {
            kotlinx.coroutines.flow.combine(webcam.isActive, webcam.lens, webcam.paused, webcam.notice) { on, lens, paused, notice ->
                listOf(on, lens, paused, notice)
            }.distinctUntilChanged().collect {
                if (webcam.isActive.value) mutableWebcamRequest.value = null
                if (mutableState.value is PairingState.Connected) sendWebcamState()
            }
        }
        // PERSISTENT DIAGNOSTICS V1: the first event of this run (and how the previous run ended).
        diagnostics.recordStart(
            appVersion = runCatching { appContext.packageManager.getPackageInfo(appContext.packageName, 0).versionName }.getOrNull() ?: "unknown",
            platformVersion = "android_api_${Build.VERSION.SDK_INT}",
            extra = AppStateSnapshot.device() + AppStateSnapshot.facts(appContext) + ("previousExit" to AppStateSnapshot.previousExit(appContext)),
        )
        // MD-3: device-addressed features drop a device's state only when that device's session ends.
        peerLifecycle.addObserver(object : PeerLifecycleObserver {
            override fun sessionStarted(deviceId: String) {
                mutableDeviceDirectoryRevision.update { it + 1 }
                // MD-4c: resubscribe if the dashboard shows this peer - always on a new session, even when
                // a BLE-link subscription was kept (BLE CONTROL PLANE); a repeated subscribe is idempotent.
                synchronized(telemetrySubscription) {
                    telemetrySubscription.sessionEnded(deviceId)
                    applyTelemetrySubscription(telemetrySubscription.sessionStarted(deviceId))
                }
                refreshAttention() // MD-9/10: a new session never claims, it only makes the Mac reachable
                sendQueuedFiles(deviceId)
            }
            override fun sessionEnded(deviceId: String) {
                sessionSuspect.remove(deviceId)
                if (mutableWebcamRequest.value?.deviceId == deviceId) mutableWebcamRequest.value = null
                folderRoots.keys.removeAll { it.startsWith("$deviceId:") } // review 2026-11-23, F1-a
                folderBatchBytes.keys.removeAll { it.startsWith("$deviceId:") }
                folderBatchStopped.removeAll { it.startsWith("$deviceId:") }
                deviceSessionEnded(deviceId)
                refreshAttention() // MD-9/10
            }
            override fun authorizationChanged(deviceId: String) {
                deviceAuthorizationChanged(deviceId)
                refreshAttention() // a Mac's notification/media capability or grant changed
                sendQueuedFiles(deviceId)
            }
        })
        mediaRemote.start()
        scope.launch {
            settings.state.collect {
                if (!settings.isEnabled(TelunFeature.CLIPBOARD, null)) mutableClipboardStatus.value = null
                // MD-4c: each peer's telemetry follows that peer's own grant; a re-enabled battery
                // grant gets our current battery right away (as on macOS).
                mutableTelemetry.update { map -> DeviceTelemetryStore.prune(map) { id, metric -> settings.isEnabled(metric.feature, id) } }
                peers.connectedInOrder().forEach { publishBattery(it.deviceId, force = true) }
                if (!settings.isEnabled(TelunFeature.PING, null)) clearPingStatus()
                quickActions.policyChanged()
                sendFeatureState()
                refreshAttention()
                publishLocalStorage(force = true)
                publishLocalMemory(force = true)
                publishLocalTemperature()
                emitLocalAuthorizationChanges(it)
            }
        }
        // Connectivity locks follow the Core (any connected peer), not the routed feature peer.
        scope.launch {
            anyPeerConnected.collect { connected ->
                if (connected) acquireConnectionLocksIfNeeded() else releaseConnectionLocksIfNeeded()
            }
        }
        settings.migratePhoneAppsMacs(registry.trustedDeviceIds())
        scope.launch {
            settings.state.map { it.deviceRoutingMode to it.legacyFeaturesDeviceId }
                .distinctUntilChanged()
                .collect { recomputeActivePeer() }
        }
        scope.launch {
            settings.state.map { it.bleTransportEnabled }
                .distinctUntilChanged()
                .collect { applyBleTransport(it) }
        }
    }

    private fun blePermissionsMissing(): Boolean =
        blePermissionsMissing(Build.VERSION.SDK_INT) { appContext.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private val blePermissionWatch = BlePermissionWatch(missing = blePermissionsMissing()) // as of coordinator start

    /**
     * D2: the UI resumed or the permission request was answered. When "Nearby devices" has just been
     * granted, the running BLE transport starts now - no app restart.
     */
    fun blePermissionsChanged() {
        if (blePermissionWatch.update(blePermissionsMissing())) synchronized(bleLock) { blePeripheral }?.permissionGranted()
    }

    /** D2: the BLE transport runs here but cannot start without "Nearby devices" (the UI asks for it). */
    fun bleNeedsNearbyDevices(): Boolean = synchronized(bleLock) { blePeripheral } != null && blePermissionsMissing()

    /**
     * Starts or stops the BLE transport (on by default since the BLE control plane release; the
     * debug test receiver can still turn it off). Off: nothing BLE exists - no thread, no advertising.
     * Without "Nearby devices" it runs but cannot start the GATT server until the grant (D2).
     */
    private fun applyBleTransport(enabled: Boolean) = synchronized(bleLock) {
        if (!enabled) {
            blePeripheral?.shutdown()
            blePeripheral = null
            return@synchronized
        }
        if (!running) return@synchronized // paused: start() applies the flag again
        val peripheral = blePeripheral ?: BlePeripheral(
            context = appContext,
            identity = BleIdentity(
                deviceId = localDeviceId,
                identityKey = { runCatching { identity?.publicKey() }.getOrNull() },
                sign = { data -> runCatching { identity?.sign(data) }.getOrNull() },
            ),
            trustedKey = { deviceId -> registry.identityKey(deviceId)?.takeIf { deviceId in registry.trustedDeviceIds() } },
            diagnostics = diagnostics,
            acceptedMessageKinds = BleWire.PHONE_ACCEPTED_MESSAGE_KINDS, // the Mac-to-phone BLE table (PeerDelivery)
            onMessage = { deviceId, kind, plaintext, linkSession ->
                // The transport gate first: only a kind of the Mac-to-phone BLE table is ever dispatched.
                if (!PeerDelivery.acceptsOverLink(kind)) {
                    diagnostics.record("transport", "ble_message_ignored", outcome = "kind_not_allowed", peer = deviceId)
                } else if (!ConnectionModeSync.linkAllows(kind, connectionModes.mode(deviceId))) {
                    // PROD-57: a Disconnected Mac's link is muted: only the control kinds pass.
                    diagnostics.record("transport", "ble_message_ignored", outcome = "disconnected", peer = deviceId)
                } else if (kind == "link.mode") {
                    if (ConnectionModeState.isSleep(plaintext)) peerWentToSleep(deviceId, session = null)
                    else ConnectionModeState.parse(plaintext)?.let { receiveConnectionMode(deviceId, it) }
                } else if (kind == "features.link") {
                    // Bound to the link that delivered it (security review 2026-11-29 F1/F2).
                    scope.launch(bleControlMessages) { receiveLinkFeatureState(deviceId, plaintext, linkSession) }
                } else if (kind == "media.remote.action") {
                    // One at a time, in arrival order (as on the TCP reader): pause/play never swap.
                    scope.launch(bleMediaActions) { receiveBleMediaAction(deviceId, plaintext) }
                } else {
                    scope.launch(bleControlMessages) { receiveBleControlMessage(deviceId, kind, plaintext) }
                }
            },
            onLinksChanged = {
                scope.launch {
                    refreshAttention() // BLE CONTROL PLANE / P5: a link keeps its Mac reachable
                    linksChanged()
                }
            },
        ).also { blePeripheral = it }
        peripheral.setMuted(connectionModes.all().filterValues { it.mode.linkMuted }.keys) // PROD-57 (blePeripheral is set just above)
        peripheral.start()
    }

    fun start() {
        // N4: a Forget interrupted before it was verified complete is finished before anything connects.
        // S-2: under the trust lock like every other Forget path, so it cannot complete the ledger entry a user's Forget has just begun.
        val unfinished = resumePendingForgets(trust, deviceForget).filter { it.value !is DeviceForget.Result.Completed }
        unfinished.forEach { (id, _) -> android.util.Log.w("Telun", "PAIRING forget still pending peerId=${id.take(8)}") }
        // F-B4: what a restart could not finish is said, not silent. The devices are blocked either way.
        if (unfinished.isNotEmpty()) {
            failureMessage = "Removing ${unfinished.size} device(s) isn't finished. They are blocked and removal will be retried at the next start."
        }
        if (running) return
        diagnostics.record("transport", "listener_started")
        registerPowerReceiver()
        if (!networkCallbackRegistered) {
            runCatching { connectivityManager?.registerDefaultNetworkCallback(networkCallback) }
                .onSuccess { networkCallbackRegistered = true }
                .onFailure { android.util.Log.w("Telun", "CONNECTION could not register network callback: ${it.javaClass.simpleName}") }
        }
        running = true
        applyBleTransport(settings.state.value.bleTransportEnabled)
        startTlsControl()
        watchHotspot()
        connectTrustedPeersIfNeeded(RetryTrigger.APP_START)
    }

    /** Discovery snapshot: presence is keyed by the advertised deviceId, never by service name/host. */
    fun onDiscovery(discovered: List<dev.telun.core.discovery.DiscoveredPeer>) {
        registry.updatePresence(DevicePresence.group(discovered, localDeviceId))
        recordCandidates(discovered)
        // RECONNECT DIAGNOSTICS: trusted peers appearing / disappearing in discovery (kinds only).
        // Flapping is merged by the debouncer before it reaches the log (diagnostics only).
        runCatching { presenceTracker.update(registry.trustedDeviceIds(), registry.presence()) }.getOrNull()?.let {
            recordPresence(presenceDebouncer.offer(it, SystemClock.elapsedRealtime()))
        }
        runCatching { registry.presence().mapValues { (_, p) -> p.endpoints.map { "${it.host}:${it.port}" } } }
            .onSuccess(retryShadow::presence)
        connectTrustedPeersIfNeeded(RetryTrigger.PRESENCE)
    }

    private var lastCandidateSummary: Pair<Int, Int>? = null
    private var lastCandidateAtMillis = 0L

    /**
     * Diagnostics: how many adverts are on the network and how many of them share one address and port (old registrations
     * of a reset device; the Nearby list shows one of them). Written only when the numbers change; no addresses.
     */
    private fun recordCandidates(discovered: List<dev.telun.core.discovery.DiscoveredPeer>) {
        val located = discovered.filter { it.host != null && it.port != null }.groupBy { it.host to it.port }
        val shared = located.values.filter { it.size > 1 }.sumOf { it.size }
        val summary = discovered.size to shared
        if (summary == lastCandidateSummary) return
        // mDNS flaps for a second or two on a busy network: one line per 5 s is enough to see the numbers.
        val now = SystemClock.elapsedRealtime()
        if (now - lastCandidateAtMillis < CANDIDATE_LOG_INTERVAL_MILLIS) return
        lastCandidateAtMillis = now
        lastCandidateSummary = summary
        diagnostics.record("discovery", "candidates", data = mapOf("adverts" to discovered.size, "sharingEndpoint" to shared, "endpoints" to located.size))
    }

    /** Writes debounced presence entries and arms one timer for the next held entry. */
    private fun recordPresence(records: List<PresenceRecord>) {
        records.forEach { record ->
            when (record) {
                is PresenceRecord.Change -> diagnostics.record(
                    "discovery", record.change.event, peer = record.change.peer,
                    data = mapOf("endpointKinds" to record.change.endpointKinds, "endpointCount" to record.change.endpointCount,
                        "delayedMs" to record.delayedMs.takeIf { it > 0 }),
                )
                is PresenceRecord.Flapping -> diagnostics.record(
                    "discovery", "peer_flapping", peer = record.peer, durationMs = record.spanMs,
                    data = mapOf("changes" to record.changes, "found" to record.found, "lost" to record.lost,
                        "endpointsChanged" to record.endpointsChanged, "finalEvent" to record.final.event,
                        "endpointKinds" to record.final.endpointKinds, "endpointCount" to record.final.endpointCount),
                )
            }
        }
        val delayMs = presenceDebouncer.nextFlushDelayMs(SystemClock.elapsedRealtime()) ?: return
        if (!presenceFlushArmed.compareAndSet(false, true)) return
        scope.launch {
            delay(delayMs + 50)
            presenceFlushArmed.set(false)
            recordPresence(presenceDebouncer.flushDue(SystemClock.elapsedRealtime()))
        }
    }

    /**
     * Reconnects a paired Mac (dialling it only if it has no session). QR §8.2 item 2: never a dial to
     * an unpaired device; a new pairing is a scan. A reconnect changes no routing: it neither selects
     * the Mac for legacy features nor gives it attention (Attention.kt).
     */
    fun pair(host: String, port: Int, peerName: String, deviceId: String? = null) {
        failureMessage = null
        if (deviceId == null || deviceId !in registry.trustedDeviceIds()) {
            startQrScan()
            return
        }
        // PROD-57: the user's Connect is Automatic on both devices (it ends Disconnected / Bluetooth only).
        if (connectionModes.mode(deviceId) != ConnectionMode.AUTOMATIC) return setConnectionMode(deviceId, ConnectionMode.AUTOMATIC)
        if (peers.isBusy(deviceId)) {
            refreshState()
            return
        }
        dial(host, port, peerName, deviceId, RetryTrigger.USER)
    }

    /** Opens one outgoing session. Never touches any other device's session. */
    // region TLS: the control connection (the only transport to a Mac since TLS step 5)

    @Volatile private var tlsControl: TlsControlTransport? = null

    private fun startTlsControl() {
        tlsControl?.let { it.start(); return } // after a pause (C-24): the same transport listens again
        val control = TlsControlTransport(localDeviceId, trustStore, revocations, tlsIdentity, { identity }, trust)
        control.record = { event, outcome, peer, data -> diagnostics.record("tls", event, outcome, peer = peer, data = data) }
        control.onAdopted = { adopted -> adoptTlsSession(adopted) }
        control.onEnded = { session, reason -> tlsSessionEnded(session, reason) }
        control.onAttemptEnded = { expectedPeer, end ->
            if (expectedPeer != null) {
                diagnostics.record("tls", "attempt_ended", end.end.name, peer = expectedPeer, data = networkProbe.wifiContext())
                if (end.end == TlsEnd.AUTHENTICATION_FAILED) dialRefused(expectedPeer)
                // TLN-0018: a dial that never reached the peer may have used an old address (the Mac rejoined Wi-Fi): resolve it again.
                if (end.end == TlsEnd.TRANSPORT_FAILED && expectedPeer in registry.trustedDeviceIds()) onDialFailed?.invoke()
                // Transient: try again with the usual backoff. Permanent (no pin, revoked, pin changed): never a retry loop.
                if (end.failureClass == TlsFailureClass.TRANSIENT && peers.connectedSession(expectedPeer) == null) scheduleReconnect(expectedPeer)
            }
        }
        tlsControl = control
        tlsSessions = control.registry
        control.start()
        android.util.Log.i("Telun", "TLS control connection on, port ${TlsControlTransport.PORT}")
    }

    /**
     * An authenticated TLS session becomes the Mac's connected session: no V1 handshake, the identity was proved by tls.auth and the registry checked
     * pin, revocation and trust generation. It then runs the usual read loop on its own thread (its input is fed by the registry).
     */
    private fun adoptTlsSession(adopted: TlsControlTransport.Adopted) {
        val tls = adopted.session
        val id = tls.peerDeviceId
        if (!running) return tls.close() // C-24: a handshake that finished after Turn off is not a session
        val device = registry.device(id) ?: return tls.close()
        val current = Session(adopted.socket, SessionWriter(scope), tls)
        current.id = tls.connectionId.joinToString("") { "%02x".format(it) }
        current.peerName = device.name
        current.initiatedLocally = adopted.initiatedLocally
        current.remoteDeviceId = id
        current.remoteIdentityKey = device.identityKey
        peers.addPending(current, adopted.initiatedLocally, if (adopted.initiatedLocally) id else null)
        if (!identify(current, id)) return
        sessionConnected(current, id)
        sendFeatureState(current)
        refreshState()
        scope.launch(Dispatchers.IO) { readLoop(current, null) }
        watchHeartbeat(current)
    }

    /** Runs [change] on [forgottenThere] and publishes both sets; true when [change] said the shown state changed. */
    private fun updateForgottenThere(change: ForgottenThere.() -> Any): Boolean = synchronized(forgottenThere) {
        val changed = forgottenThere.change() == true
        mutableForgottenThere.value = forgottenThere.suspected
        mutableForgotThisPhone.value = forgottenThere.confirmed
        changed
    }

    /** TLS-30 offline case: a Mac that keeps refusing this phone after the TLS handshake may have forgotten it. Only a hint; the dials go on. */
    private fun dialRefused(deviceId: String) {
        if (registry.identityKey(deviceId) == null || !updateForgottenThere { dialRefused(deviceId) }) return
        diagnostics.record("trust", "forgotten_there", "suspected", peer = deviceId)
        refreshState()
    }

    /**
     * TLS-30: `trust.forgotten` over the Mac's own authenticated session. Nothing is deleted here: the Mac is shown as having forgotten this phone and
     * is not dialled again until it authenticates again or is forgotten here.
     */
    private fun peerForgotThisPhone(current: Session) {
        val id = peers.connectedDeviceId(current) ?: return
        android.util.Log.i("Telun", "PAIRING peer=${id.take(8)} forgot this phone; not reconnecting")
        diagnostics.record("trust", "forgotten_there", "notice", peer = id)
        updateForgottenThere { notice(id) }
        reconnectJobs.remove(id)?.cancel()
        endSession(current, Reconnect.NONE)
        // Its BLE link ends too (hardware 2026-12-13, Mac side: it outlived the session and the device looked connected over Bluetooth).
        mediaContinuityBle.forget(id)
        bleMediaStates.forget(id)
        synchronized(bleLock) { blePeripheral?.closeDevice(id) }
        ForgottenThereNotification.show(appContext, displayName(id))
        refreshState()
    }

    private fun tlsSessionEnded(tls: TlsSession, reason: TlsEnd) = tlsEnds.ended(tls, reason)

    /**
     * Synchronous: the registry delivers `ended(A)` before `registered(B)` when B replaces A, and `identify(B)` is refused while A still holds the device's slot, so A is out of
     * the table when this returns (the read loop then finds it gone and ends nothing twice).
     */
    private fun endAfterTlsEnd(current: Session, reason: TlsEnd) {
        android.util.Log.i("Telun", "TLS session ended peer=${current.deviceIdForLog()} reason=$reason")
        if (current.closeReason == null) current.closeReason = LinkReason.PEER_CLOSED
        // A replaced, aborted or closed-on-purpose session is no outage; anything else reconnects as the read loop did for a clean end.
        if (!tlsEndReconnects(reason)) return endSession(current, Reconnect.NONE)
        if (peers.phase(current) != PeerSessionPhase.CONNECTED) return endSession(current, Reconnect.IMMEDIATE)
        diagnostics.record("transport", "disconnected", "reconnecting")
        endSession(current, reconnectAfterLoss(current))
    }

    /**
     * How a connected session that went away is reconnected. Audit C-16: a session that lived at least [SHORT_SESSION_MILLIS] is
     * redialled at once with a fresh backoff; a shorter one keeps its backoff, so a Mac that closes every session right after it
     * starts (a flood, a broken message) cannot drive a tight reconnect loop.
     */
    private fun reconnectAfterLoss(current: Session): Reconnect {
        if (!redialAtOnceAfterLoss(SystemClock.elapsedRealtime() - current.createdAtMillis)) return Reconnect.BACKOFF
        peers.deviceId(current)?.let(reconnectAttempts::remove)
        return Reconnect.IMMEDIATE
    }

    // endregion

    /**
     * PROD-57 (C-27): each Mac's connection mode, chosen on either device and kept on both across restarts. Only Automatic dials
     * or keeps Wi-Fi; Disconnected also mutes the Bluetooth link to the control kinds (link.mode, net.hotspot).
     */
    internal val connectionModes = ConnectionModeStore(appContext.getSharedPreferences("telun_connection_modes", Context.MODE_PRIVATE))
    private val mutableConnectionModesRevision = MutableStateFlow(0)
    val connectionModesRevision: StateFlow<Int> = mutableConnectionModesRevision
    /** The Macs whose current mode the Mac chose ("Disconnected on <Mac>"); in memory, the UI only. */
    private val modesSetByPeer = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    internal fun modesByPeer(): Set<String> = HashSet(modesSetByPeer)
    internal fun settingsState(): TelunSettingsState = settings.state.value
    internal fun settingsSetQuickActionShown(name: String, shown: Boolean) = settings.setQuickActionShown(name, shown)

    /** The user chose [mode] for [deviceId] (detail, settings, card, a tile): kept, told to the Mac, applied. */
    internal fun setConnectionMode(deviceId: String, mode: ConnectionMode) {
        if (deviceId !in registry.trustedDeviceIds()) return
        val state = connectionModes.setByUser(deviceId, mode, System.currentTimeMillis()) // review F1/F3
        modesSetByPeer.remove(deviceId)
        diagnostics.record("reconnect", "mode_set", mode.wire, peer = deviceId)
        // Off the main thread (a session write there is NetworkOnMainThreadException), in order: sent, then applied.
        scope.launch(Dispatchers.IO) {
            sendConnectionMode(deviceId, state)
            applyConnectionMode(deviceId, RetryTrigger.USER)
        }
    }

    /** `link.mode` over the session if there is one, else over the Bluetooth link (a muted link still carries it). Not on main. */
    private fun sendConnectionMode(deviceId: String, state: ConnectionModeState, status: String? = null) {
        val current = peers.connectedSession(deviceId)
        if (current != null) {
            runCatching { current.send(Message(kind = "link.mode", sessionId = current.id, status = status ?: state.mode.wire, sequence = state.changedAt)) }
        } else {
            synchronized(bleLock) { blePeripheral }?.sendMessage(deviceId, "link.mode", state.payload())
        }
    }

    /** A Mac's `link.mode` (session or link): the later change wins on both devices. */
    private fun receiveConnectionMode(deviceId: String, received: ConnectionModeState) {
        if (deviceId !in registry.trustedDeviceIds()) return
        val remote = ConnectionModeSync.bounded(received, System.currentTimeMillis()) // review L-1
        val (outcome, local) = connectionModes.resolveRemote(deviceId, remote) // review F3: one step
        when (outcome) {
            ConnectionModeSync.Outcome.ADOPT -> {
                modesSetByPeer.add(deviceId)
                diagnostics.record("reconnect", "mode_adopted", remote.mode.wire, peer = deviceId)
                scope.launch(Dispatchers.IO) { applyConnectionMode(deviceId, RetryTrigger.PRESENCE) }
            }
            ConnectionModeSync.Outcome.REPLY -> scope.launch(Dispatchers.IO) { sendConnectionMode(deviceId, local) }
            ConnectionModeSync.Outcome.KEEP -> Unit
        }
    }

    /**
     * What a mode means now (not on main): no Wi-Fi outside Automatic (its session ends after a moment for the mode to leave,
     * nothing dials), Automatic dials at once (the phone may be the side that dials: the Mac may not see it), and a Disconnected
     * link stays open but muted. The phone's hotspot is told again, so a Connect over the link alone finds it.
     */
    private fun applyConnectionMode(deviceId: String, trigger: RetryTrigger) {
        mutableConnectionModesRevision.value++
        refreshLinkMute()
        val mode = connectionModes.mode(deviceId)
        if (mode.usesWiFi) {
            announceHotspot(deviceId, force = true)
            if (peers.connectedSession(deviceId) == null && !peers.isBusy(deviceId)) {
                reconnectAttempts.remove(deviceId)
                reconnectJobs.remove(deviceId)?.cancel()
                // Review F4: the normal planner (every endpoint, under coreLock), with where the change came from.
                connectTrustedPeersIfNeeded(trigger)
            }
        } else {
            reconnectJobs.remove(deviceId)?.cancel()
            peers.connectedSession(deviceId)?.let { current ->
                Thread.sleep(1_500)
                if (peers.contains(current) && !connectionModes.mode(deviceId).usesWiFi) endSession(current, Reconnect.NONE)
            }
        }
        refreshState()
    }

    /** PROD-57: the Bluetooth link mutes exactly the Disconnected Macs (after a mode change, a forget, at start). */
    private fun refreshLinkMute() {
        synchronized(bleLock) { blePeripheral }?.setMuted(connectionModes.all().filterValues { it.mode.linkMuted }.keys)
    }

    private fun dial(host: String, port: Int, peerName: String, expectedDeviceId: String?, trigger: RetryTrigger) {
        // Without its own key this phone cannot connect to anyone (the recovery card explains).
        if (identity == null) return
        // QR §8.2 item 2: only pinned Macs are dialled (reconnect).
        if (expectedDeviceId == null || registry.identityKey(expectedDeviceId) == null) return
        // PROD-57: only Automatic dials (Bluetooth only / Disconnected never do, the user's Connect sets Automatic first).
        if (!connectionModes.mode(expectedDeviceId).usesWiFi) {
            diagnostics.record("connect", "skipped", connectionModes.mode(expectedDeviceId).wire, peer = expectedDeviceId)
            return
        }
        // TLS-30: it said it forgot this phone; it connects again itself after a new pairing.
        if (!synchronized(forgottenThere) { forgottenThere.mayDial(expectedDeviceId) }) {
            diagnostics.record("connect", "skipped", "forgotten_there", peer = expectedDeviceId)
            return
        }
        expectedDeviceId?.let { reconnectJobs.remove(it)?.cancel() }
        val control = tlsControl ?: return
        diagnostics.record("connect", "attempt_started", trigger.token, peer = expectedDeviceId, data = mapOf("endpointKind" to classifyEndpoint(host), "n" to (reconnectAttempts[expectedDeviceId] ?: 0)) + networkProbe.wifiContext())
        android.util.Log.i("Telun", "CONNECT tls attempting peer=${expectedDeviceId.take(8)} kind=${classifyEndpoint(host)}")
        control.dial(host, expectedDeviceId)
    }

    /** Clears a shown failure. Connected devices are unaffected. */
    fun dismissFailure() {
        failureMessage = null
        refreshState()
    }

    /** Disconnects the active device. Other sessions stay connected. */
    fun dismiss() {
        failureMessage = null
        val id = activePeerId
        val current = activeSession
        if (id == null || current == null) return refreshState()
        setConnectionMode(id, ConnectionMode.DISCONNECTED) // PROD-57 (C-27)
    }

    /**
     * TLN-0037: each connected Mac is told that Telun is turning off (`link.mode`, status "off": it shows "Telun is off on <phone>"
     * instead of Offline, and does not pause), best effort and off the main thread, waiting at most 500 ms before the sessions end.
     */
    private fun announceOff() {
        val sessions = peers.identifiedSessions().filter { peers.phase(it) == PeerSessionPhase.CONNECTED }
        val withSession = sessions.mapNotNull { peers.connectedDeviceId(it) }.toSet()
        // Review D5: a Mac reached only over its link (Bluetooth only, Disconnected) is told over the link.
        val linkOnly = synchronized(bleLock) { blePeripheral }?.status()?.links?.keys.orEmpty() - withSession
        if (sessions.isEmpty() && linkOnly.isEmpty()) return
        val sender = Thread({
            sessions.forEach { runCatching { it.send(Message(kind = "link.mode", sessionId = it.id, status = "off")) } }
            linkOnly.forEach { id -> runCatching { synchronized(bleLock) { blePeripheral }?.sendMessage(id, "link.mode", ConnectionModeState.turnedOffPayload()) } }
        }, "telun-off")
        sender.isDaemon = true
        sender.start()
        runCatching { sender.join(500) }
    }

    /**
     * MD-4b: ends exactly this device's session, like [dismiss] but addressed. Other peers and the
     * routed device are untouched (unless this is the routed device). No reconnect is scheduled.
     */
    fun disconnect(deviceId: String) {
        failureMessage = null
        setConnectionMode(deviceId, ConnectionMode.DISCONNECTED) // PROD-57 (C-27): kept on both devices until Connect on either
    }

    /** PROD-57: Connect, the counterpart of Disconnect (Automatic on both devices). */
    fun connect(deviceId: String) = setConnectionMode(deviceId, ConnectionMode.AUTOMATIC)

    /**
     * Reset identity, offered only while this phone's own key is lost ([identityLost]). Creates a new key
     * and removes every pairing: no peer can continue with the lost key, and a pin never changes over
     * the network, so each Mac is paired again (until QR recovery exists: Forget this phone there, then
     * pair again).
     */
    fun resetIdentity() {
        if (!resetting.compareAndSet(false, true)) return
        cancelQr(QrPhoneState.Idle)
        scope.launch {
            try {
                if (identity != null) return@launch
                // Everything is read BEFORE anything destructive: the ids to remove and the names for the "pair
                // again" list. The key is replaced only after every pairing was removed and verified (M1).
                // L2: the devices come from the persisted preferences read now AND the cached flow; a failed read means
                // nothing is started (fail closed). Unsupported ids are included and block the rotation in the plan.
                val paired = IdentityResetPlan.snapshot(registry.trustedDeviceIds(), registry.readTrustedIdsFromStore())
                if (paired == null) {
                    android.util.Log.w("Telun", "IDENTITY reset not started: the paired devices could not be read")
                    failureMessage = "This phone's identity was not reset: the paired devices could not be read. Try again."
                    refreshState()
                    return@launch
                }
                val cachedNames = trustedDevices.value.associate { it.id to it.name }
                val names = paired.associateWith { registry.device(it)?.name ?: cachedNames[it] ?: "Unknown device" }
                var newKey: AndroidKeystoreIdentityKey? = null
                val outcome = IdentityResetPlan.run(
                    paired = paired,
                    forget = ::forgetDevice,
                    // A-1: unfinished removals are retried, and a ledger entry that is still there blocks the rotation.
                    finishPending = {
                        resumePendingForgets(trust, deviceForget).filterValues { it !is DeviceForget.Result.Completed }.keys + revocations.pending()
                    },
                    // F-1: both read the persisted preferences now, not the cached flow; a failed read is "still stored".
                    stillTrusted = { registry.readTrustedIdsFromStore() },
                    hasStoredState = { id -> runCatching { registry.hasStoredState(id) || settings.hasDeviceState(id) }.getOrDefault(true) },
                    rotate = {
                        // C2.4: the TLS identity lifecycle goes ROTATING first (nothing new is authorized with the old key, under the trust lock), every TLS handshake and session
                        // ends, the key is replaced, the new one is verified, and only then is the identity ACTIVE again. A failure ends in RECOVERY_REQUIRED, never back in ACTIVE.
                        tlsIdentity.rotate(
                            abortSessions = { tlsSessions?.abortAll() },
                            // The new key is created and READ, but NOT published here: `identity` is assigned by `publish`, inside the commit, after the lifecycle verified it.
                            replace = {
                                runCatching { AndroidKeystoreIdentityKey.reset() }.fold(
                                    onSuccess = { created -> newKey = created; IdentityReads.of(created) },
                                    onFailure = { android.util.Log.w("Telun", "IDENTITY reset failed: ${it.javaClass.simpleName}"); IdentityRead.Unavailable(it) },
                                )
                            },
                            // The new key must sign a fresh challenge and the signature must verify under its public key BEFORE anything is published.
                            prove = { key -> newKey?.let { created -> IdentityProof.roundTrip(key) { created.signNonInteractive(it) } } == true },
                            publish = { identity = newKey },
                        ) == TlsIdentityLifecycle.Result.COMPLETED
                    },
                )
                // Only pairings VERIFIED as removed are listed as "pair again"; the list accumulates over attempts.
                val blockedIds = IdentityResetPlan.notConfirmed(outcome, paired)
                pairAgain.record(names, blockedIds)
                mutableDevicesToPairAgain.value = pairAgain.names()
                when (outcome) {
                    IdentityResetPlan.Outcome.Completed -> {
                        identityPrefs.edit().putBoolean(KEY_IDENTITY_CREATED, true).commit()
                        identity = newKey
                        mutableIdentityLost.value = false
                        android.util.Log.i("Telun", "IDENTITY reset by the user; ${paired.size} pairings removed")
                    }
                    is IdentityResetPlan.Outcome.NotCompleted -> {
                        android.util.Log.w("Telun", "IDENTITY reset stopped: ${outcome.notRemoved.size} pairings not fully removed")
                        failureMessage = IdentityResetPlan.notCompletedMessage(
                            removed = paired.count { it !in blockedIds }, notFullyRemoved = outcome.notRemoved.size,
                        )
                    }
                    IdentityResetPlan.Outcome.NotVerified -> {
                        android.util.Log.w("Telun", "IDENTITY reset stopped: the removal could not be verified")
                        failureMessage = "This phone's identity was not reset: the removal of the paired devices could not be verified. Try again."
                    }
                    IdentityResetPlan.Outcome.RotationFailed -> failureMessage = "Could not reset this phone's identity."
                }
                refreshState()
            } finally {
                resetting.set(false)
            }
        }
    }

    fun dismissDevicesToPairAgain() {
        pairAgain.clear()
        mutableDevicesToPairAgain.value = emptyList()
    }

    /**
     * RECOVERY from an UNKNOWN revocation ledger (C2.7, K9; C2.8, F3): Forget of every device, see [RevocationRecoveryFlow] for the exact steps, order and failure behaviour. Not
     * wired to any UI (a product decision: it deletes every pairing). Lock order inside: trust lock -> ledger monitor -> trust registry monitor -> settings monitor; the effects run
     * after the transaction, outside every lock.
     */
    internal fun recoverUnknownRevocations(): RevocationRecoveryFlow.Result = recoveryFlow.run()

    private val recoveryFlow: RevocationRecoveryFlow by lazy {
        RevocationRecoveryFlow(
            recover = {
                trust.underLock {
                    var ids = emptySet<String>()
                    var destroyed = false
                    val completed = revocations.recover {
                        ids = registry.allStoredIdsForRecovery() + settings.allDeviceIds()
                        destroyed = true
                        val pinsGone = registry.removeAllStoredForRecovery()
                        val stateGone = settings.removeAllDeviceState()
                        pinsGone && stateGone
                    }
                    RevocationRecoveryFlow.Attempt(completed, destroyed, ids)
                }
            },
            effects = RevocationRecoveryFlow.Effects(
                endAllTlsSessions = { tlsSessions?.abortAll() },
                cancelQrRepair = forgetEffects.cancelQrRepair,
                resetDeviceState = ::resetDeviceState,
                endSession = forgetEffects.endSession,
            ),
        )
    }

    fun forget(deviceId: String) {
        // TLS-30: the Mac hears it was forgotten over its live session first; this phone does not close the session itself (hardware 2026-12-14,
        // Mac side: a close right after the send lost the notice behind a file transfer). From the tap on, the session carries nothing else in either
        // direction (Session.revoking). The Forget runs when the Mac closed it, or PendingForgets.TIMEOUT_MILLIS after the tap at the latest.
        val current = peers.connectedSession(deviceId) ?: return run { forgetDevice(deviceId) }
        current.revoking = true
        pendingForgets.start(deviceId, { current.send(Message(kind = "trust.forgotten", sessionId = current.id)) }, { peers.contains(current) })
    }

    /** Forget with its result, for the one caller that must not go on when a pairing could not be removed. */
    private fun forgetDevice(deviceId: String): DeviceForget.Result {
        val result = forgetFlow.run(deviceId)
        android.util.Log.i("Telun", "PAIRING forget peerId=${deviceId.take(8)} took_effect=${result.tookEffect}")
        return result
    }

    /**
     * N4: the revocation is recorded first (under the trust lock: a reconnect completing at this moment cannot pin
     * the device again), the stores are cleaned and re-read, and the outcome is reported. The device's other state,
     * its QR repair and its session are touched only when the Forget took effect (F-B2, see [ForgetFlow]).
     */
    private val forgetFlow: ForgetFlow by lazy { ForgetFlow(forget = { id -> trust.underLock { deviceForget.forget(id) } }, effects = forgetEffects) }

    /** The effects of Forget, shared with the recovery of the revocation ledger (which is Forget of every device). */
    private val forgetEffects: ForgetFlow.Effects by lazy {
        ForgetFlow.Effects(
            cancelQrRepair = { id ->
                // QR R6: Forget of a repair target ends that scan.
                if ((qrMode as? QrScanMode.Repair)?.target?.let { QrPairingInitiator.sameUuid(it, id) } == true) {
                    cancelQr(QrPhoneState.Failed(QrPhoneOutcome.CANCELLED))
                }
            },
            resetDeviceState = ::resetDeviceState,
            endSession = { id ->
                // Its TLS sessions end in the same step (TlsConnectionRegistry also refuses them at its use gate).
                tlsSessions?.abort(id)
                peers.session(id)?.let { endSession(it, Reconnect.NONE) }
            },
            report = ::reportForget,
        )
    }

    private fun reportForget(deviceId: String, result: DeviceForget.Result) {
        when (result) {
            DeviceForget.Result.Completed -> Unit
            is DeviceForget.Result.Pending -> {
                android.util.Log.w("Telun", "PAIRING forget incomplete peerId=${deviceId.take(8)} step=${result.failedStep}; blocked, retried at next start")
                failureMessage = "Couldn't finish removing this device. It is blocked and removal will be retried."
            }
            DeviceForget.Result.InvalidDeviceId -> {
                android.util.Log.e("Telun", "PAIRING forget refused: unsupported device id (${deviceId.length} chars)")
                failureMessage = "This device has an unsupported ID and can't be removed. Nothing was changed."
            }
            DeviceForget.Result.NotStarted -> {
                android.util.Log.e("Telun", "PAIRING forget refused peerId=${deviceId.take(8)}: the revocation could not be recorded")
                failureMessage = "Couldn't remove this device. Nothing was changed."
            }
        }
        refreshState()
    }

    /**
     * Everything this phone keeps per device besides its pin, back to safe defaults: Forget, and a QR
     * replacement right after the new pin (§6.4, D6).
     */
    private fun resetDeviceState(deviceId: String) {
        phoneAppsRequests.clear(deviceId)
        PhoneAppsRequestNotification.cancel(appContext)
        mutableBlockedDeviceIds.update { it - deviceId }
        updateForgottenThere { clear(deviceId) }
        mutablePeerIdentityLost.update { it - deviceId }
        mutableStillPairedThere.update { it - deviceId }
        // P5: nothing of this Mac stays a media candidate over BLE (before its session ends).
        mediaContinuityBle.forget(deviceId)
        bleMediaStates.forget(deviceId)
        notificationLinkTokens.forget(deviceId)
        linkCapabilities.forget(deviceId)
        linkClipboardIds.forget(deviceId)
        peerSleep.forget(deviceId)
        synchronized(bleLock) { blePeripheral?.closeDevice(deviceId) }
        linkOutages.forget(deviceId)
        retryShadow.forget(deviceId)
        attention.forget(deviceId)
        attentionReports.forget(deviceId)
        attentionSettingRequests.forget(deviceId)
        settings.removeDevice(deviceId)
        reconnectJobs.remove(deviceId)?.cancel()
        reconnectAttempts.remove(deviceId)
        connectionModes.forget(deviceId) // PROD-57
        modesSetByPeer.remove(deviceId)
        refreshLinkMute() // review F2: a re-paired Mac's link is not left muted
        mutableConnectionModesRevision.value++
        // Files shared to it while it was away are never sent to whatever pairs with that id later.
        outbox.clear(deviceId)
        mutableQueuedFiles.value = outbox.counts()
    }

    fun updateDeviceName(value: String) {
        localDeviceName = value.trim().take(64).ifBlank { "Android device" }
    }

    private fun featureEnabled(feature: TelunFeature, current: Session? = activeSession): Boolean =
        settings.isEnabled(feature, current?.remoteDeviceId?.takeIf(String::isNotEmpty))

    fun isFeatureAvailable(feature: TelunFeature): Boolean =
        effectiveFeatureAvailable(featureEnabled(feature), mutableRemoteFeatures.value[feature] != false)

    /** Passwords and 2FA codes: what a clip the system marks sensitive becomes under the two settings (pure, ClipboardDecision). */
    internal fun clipboardDecision(description: android.content.ClipDescription?, text: String): ClipboardDecision {
        val state = settings.state.value
        return ClipboardDecision.of(ClipboardSensitivity.isSensitive(description), text, state.refuseSensitiveClipboard, state.allowTwoFactorCodes)
    }

    /** MD-5: sends this phone's clipboard to exactly [deviceId] (explicit send, never synchronized). */
    fun sendClipboard(deviceId: String) {
        val clipboard = appContext.getSystemService(ClipboardManager::class.java)
        val clip = clipboard.primaryClip
        val item = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)
        val text = item?.coerceToText(appContext)?.toString()
        if (text.isNullOrEmpty()) {
            mutableClipboardStatus.value = "Clipboard unavailable. Copy text, return to ${ProductName.DISPLAY}, and try again."
        } else {
            sendClipboardDecision(deviceId, clipboardDecision(clip.description, text), item.htmlText)
        }
    }

    /**
     * The clipboard the capture activity read, decided like an in-app send. [requested]: the Mac the camera ring's tile
     * named, and only that one (code review 2026-12-28: the label said A while the send picked B); null (Quick Settings
     * tile, notification action): the only eligible Mac, else the attention Mac. A refusal comes back as its result;
     * [onResult] also gets the Mac's name, for the toast.
     */
    internal fun sendClipboardText(
        decision: ClipboardDecision,
        requested: String? = null,
        onResult: (ClipboardSendResult, String?) -> Unit = { _, _ -> },
    ) {
        val deviceId = requested
            ?: ClipboardTarget.forTargetlessSend(targets(FeatureApplicability.Feature.CLIPBOARD).map { it.deviceId }, attention.target)
        val done: (ClipboardSendResult) -> Unit = { onResult(it, deviceId?.let(::displayName)) }
        when {
            // No single target: the same "choose a device" answer as any target-less send.
            deviceId == null && decision is ClipboardDecision.Send && decision.sensitive == null -> sendText(decision.text, done)
            // A code or password is never handed to sendText, which picks a target again and sends it plain (reviews 2026-12-28).
            deviceId == null && decision is ClipboardDecision.Send -> noClipboardTarget(done)
            // The tile's activity is gone at once: a first refused code is asked about when the app is next open.
            deviceId == null -> refuseClipboard(if (decision == ClipboardDecision.RefuseCode) ClipboardSendResult.REFUSED_CODE else ClipboardSendResult.REFUSED_PASSWORD, done)
            else -> sendClipboardDecision(deviceId, decision, html = null, onResult = done)
        }
    }

    private fun sendClipboardDecision(deviceId: String, decision: ClipboardDecision, html: String?, onResult: (ClipboardSendResult) -> Unit = {}) {
        when (decision) {
            ClipboardDecision.RefusePassword -> refuseClipboard(ClipboardSendResult.REFUSED_PASSWORD, onResult)
            ClipboardDecision.RefuseCode -> {
                refuseClipboard(ClipboardSendResult.REFUSED_CODE, onResult)
                if (!settings.state.value.twoFactorCodesChosen) {
                    twoFactorCodesPromptAt = SystemClock.elapsedRealtime()
                    mutableTwoFactorCodesPrompt.value = deviceId
                }
            }
            is ClipboardDecision.Send -> sendClipboardContent(deviceId, decision.text, if (decision.sensitive == null) html else null, onResult, decision.sensitive)
        }
    }

    private fun refuseClipboard(result: ClipboardSendResult, onResult: (ClipboardSendResult) -> Unit) {
        mutableClipboardStatus.value = ClipboardSensitivity.message(result, "Clipboard")
        diagnostics.record("clipboard", "sensitive_refused", outcome = if (result == ClipboardSendResult.REFUSED_CODE) "code" else "password")
        onResult(result)
    }

    /** The Mac said it protects a code or password: concealed, this Mac only, cleared in a minute (security review C6). */
    private fun protectsSensitiveClipboard(deviceId: String): Boolean = macProtectsSensitiveClipboard(deviceId) == true

    /** Whether [deviceId] protects codes and passwords; null until it has told us anything (no session or link state yet). */
    fun macProtectsSensitiveClipboard(deviceId: String): Boolean? =
        (peers.capabilities(deviceId) ?: linkCapabilities.of(deviceId))?.let { it[ClipboardSensitivity.MAC_CAPABILITY] == true }

    /**
     * The answer to [twoFactorCodesPrompt]: saved as the user's choice. "Send" sends the refused code to that Mac only
     * while it is fresh and still on the clipboard (code review 2026-12-28: asked hours later, it sent whatever was copied
     * by then); otherwise the user sends it again.
     */
    fun answerTwoFactorCodesPrompt(send: Boolean) {
        val deviceId = mutableTwoFactorCodesPrompt.value ?: return
        mutableTwoFactorCodesPrompt.value = null
        settings.setAllowTwoFactorCodes(send)
        if (!send) return
        if (SystemClock.elapsedRealtime() - twoFactorCodesPromptAt <= TWO_FACTOR_PROMPT_FRESH_MILLIS && clipboardHoldsCode()) {
            sendClipboard(deviceId)
        } else {
            mutableClipboardStatus.value = "2FA codes are allowed now. Send the code again."
        }
    }

    private fun clipboardHoldsCode(): Boolean {
        val clip = appContext.getSystemService(ClipboardManager::class.java).primaryClip ?: return false
        val text = clip.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(appContext)?.toString() ?: return false
        return (clipboardDecision(clip.description, text) as? ClipboardDecision.Send)?.sensitive == SensitiveKind.CODE
    }

    private fun noClipboardTarget(onResult: (ClipboardSendResult) -> Unit) {
        val anyConnected = peers.connectedInOrder().isNotEmpty()
        mutableClipboardStatus.value = if (anyConnected) "Choose a device in ${ProductName.DISPLAY} to send the clipboard" else "Not connected — clipboard was not sent"
        onResult(if (anyConnected) ClipboardSendResult.NO_TARGET else ClipboardSendResult.NOT_CONNECTED)
    }

    /**
     * Target-less entry points (Quick Settings tile, notification action, share): the only peer that can
     * receive the clipboard, else the attention Mac (ClipboardTarget); never the routed peer.
     */
    fun sendText(text: String, onResult: (ClipboardSendResult) -> Unit = {}) {
        val deviceId = ClipboardTarget.forTargetlessSend(targets(FeatureApplicability.Feature.CLIPBOARD).map { it.deviceId }, attention.target)
        if (deviceId == null) {
            noClipboardTarget(onResult)
            return
        }
        sendClipboardContent(deviceId, text, html = null, onResult = onResult)
    }

    /** MD-6: shared text sent to the recipient the user chose in the share dialog. */
    fun sendText(deviceId: String, text: String, onResult: (ClipboardSendResult) -> Unit = {}) =
        sendClipboardContent(deviceId, text, html = null, onResult = onResult)

    /**
     * MD-5: the send is tracked as (deviceId, messageId); its ack, rejection, timeout or the device's
     * disconnect never touch another device's send. One retry after 3 s with the same message id
     * (the receiver acknowledges a retransmission again instead of applying it twice).
     */
    private fun sendClipboardContent(
        deviceId: String,
        text: String,
        html: String?,
        onResult: (ClipboardSendResult) -> Unit = {},
        sensitive: SensitiveKind? = null,
    ) {
        val name = displayName(deviceId)
        if (applicability(FeatureApplicability.Feature.CLIPBOARD, deviceId, localIsSource = true) != FeatureApplicabilityResult.OFFERED &&
            !offeredOverLink(TelunFeature.CLIPBOARD, deviceId)
        ) {
            val connected = peers.connectedSession(deviceId) != null
            mutableClipboardStatus.value = if (connected) "Clipboard is turned off on one of your devices" else "$name is not connected — clipboard was not sent"
            onResult(if (connected) ClipboardSendResult.DISABLED else ClipboardSendResult.NOT_CONNECTED)
            return
        }
        if (text.isEmpty()) {
            mutableClipboardStatus.value = "Clipboard is empty"
            onResult(ClipboardSendResult.EMPTY)
            return
        }
        if (!clipboardTextFits(text)) {
            mutableClipboardStatus.value = "Clipboard exceeds 32 KiB. Send large text or diagnostics as a file."
            onResult(ClipboardSendResult.TOO_LARGE)
            return
        }
        if (sensitive != null && !protectsSensitiveClipboard(deviceId)) {
            mutableClipboardStatus.value = ClipboardSensitivity.macTooOld(name)
            onResult(ClipboardSendResult.MAC_TOO_OLD)
            return
        }
        val richContent = if (sensitive == null) RichClipboardContent.create(text, html) else null
        val plaintext = when {
            sensitive != null -> encodeSensitiveClipboard(text, sensitive)
            richContent != null -> richContent.encode()
            else -> text.toByteArray(Charsets.UTF_8)
        }
        val kind = if (sensitive == null && richContent == null) "clipboard.update" else "clipboard.rich"
        val messageId = UUID.randomUUID().toString()
        // BLE CONTROL PLANE: without a session only what fits one BLE message goes (no fragmentation).
        if (peers.connectedSession(deviceId) == null && bleClipboardPlaintext(messageId, plaintext) == null) {
            mutableClipboardStatus.value = "Clipboard is too large to send over Bluetooth. Connect to the same Wi-Fi."
            onResult(ClipboardSendResult.TOO_LARGE)
            return
        }
        clipboardSends.begin(deviceId, messageId)
        clipboardCompletions[messageId] = onResult
        if (sensitive != null) clipboardSensitiveSends[messageId] = sensitive to name
        if (!send(deviceId, kind, plaintext, messageId, DeliveryClass.SMALL_CONTROL)) {
            finishClipboardSend(messageId, ClipboardSendResult.NOT_CONNECTED, "$name is not connected — clipboard was not sent") {
                clipboardSends.failed(deviceId, messageId)
            }
            return
        }
        mutableClipboardStatus.value = "Sending to $name…"
        android.util.Log.i("Telun", "PLUGIN clipboard sent")
        scope.launch {
            delay(3_000)
            if (!clipboardSends.isPending(deviceId, messageId)) return@launch
            if (!send(deviceId, kind, plaintext, messageId, DeliveryClass.SMALL_CONTROL)) return@launch // no route: deviceUnreachable fails it
            delay(3_000)
            finishClipboardSend(messageId, ClipboardSendResult.NO_ACKNOWLEDGEMENT, "$name did not confirm the clipboard") {
                clipboardSends.timeOut(deviceId, messageId)
            }
        }
    }

    /** Completes one send if [transition] still finds it pending; runs its completion once. */
    private fun finishClipboardSend(messageId: String, result: ClipboardSendResult, status: String, transition: () -> Boolean) {
        if (!transition()) return
        val sensitive = clipboardSensitiveSends.remove(messageId)
        if (result == ClipboardSendResult.DELIVERED) mutableClipboardDeliveries.update { it + 1 }
        mutableClipboardStatus.value = if (result == ClipboardSendResult.DELIVERED && sensitive != null) {
            ClipboardSensitivity.delivered(sensitive.first, sensitive.second)
        } else status
        clipboardCompletions.remove(messageId)?.invoke(result)
    }

    /** The device's session ended: its sends fail; no other device's send is touched. */
    private fun clipboardDeviceEnded(deviceId: String) {
        val ended = clipboardSends.deviceEnded(deviceId)
        if (ended.isEmpty()) return
        mutableClipboardStatus.value = "${displayName(deviceId)} disconnected — clipboard was not delivered"
        ended.forEach {
            clipboardSensitiveSends.remove(it)
            clipboardCompletions.remove(it)?.invoke(ClipboardSendResult.CONNECTION_LOST)
        }
    }

    // region Telemetry (MD-4c: per peer, in both directions)

    /**
     * Whether [metric] may flow between this phone and [deviceId]: our grant for that peer and the
     * peer's capability/grant from its features.update.
     */
    private fun telemetryAllowed(metric: TelemetryMetric, deviceId: String): Boolean =
        settings.isEnabled(metric.feature, deviceId) && peers.capabilities(deviceId)?.get(metric.feature.key) == true ||
            offeredOverLink(metric.feature, deviceId) // BLE CONTROL PLANE: telemetry continues over the link

    /** UI: whether [deviceId]'s [metric] can be shown at all (otherwise it is not offered). */
    internal fun isTelemetryAvailable(metric: TelemetryMetric, deviceId: String): Boolean = telemetryAllowed(metric, deviceId)

    /**
     * Called with every system battery broadcast. Battery goes to every connected peer that grants
     * it, on change, so a peer can show it without opening anything - no longer only the routed one.
     */
    fun sendBattery(level: Int, isCharging: Boolean) {
        localBattery = RemoteBatteryStatus(level.coerceIn(0, 100), isCharging)
        peers.connectedInOrder().forEach { publishBattery(it.deviceId) }
        lastLinkDevices.filter { peers.connectedSession(it) == null }.forEach { publishBattery(it) } // BLE CONTROL PLANE
    }

    private fun publishBattery(deviceId: String, force: Boolean = false) {
        val status = localBattery ?: return
        if (!telemetryAllowed(TelemetryMetric.BATTERY, deviceId) && !offeredOverLink(TelunFeature.BATTERY, deviceId)) return
        if (!force && lastSentBattery[deviceId] == status) return
        val payload = JSONObject().put("level", status.level).put("isCharging", status.isCharging).toString().toByteArray()
        if (send(deviceId, "battery.update", payload, deliveryClass = DeliveryClass.SMALL_CONTROL)) {
            lastSentBattery[deviceId] = status
            android.util.Log.i("Telun", "PLUGIN battery sent level=${status.level} charging=${status.isCharging}")
        }
    }

    /** Storage goes only to peers displaying this phone, each behind its own 100 MiB dead-band. */
    fun publishLocalStorage(force: Boolean = false, linkDue: Boolean = true) {
        if (telemetrySubscribers.isEmpty()) return
        val status = currentAndroidStorageStatus(appContext) ?: return
        val payload = JSONObject().put("version", 1).put("storageUsedBytes", status.usedBytes)
            .put("storageTotalBytes", status.totalBytes).toString().toByteArray()
        telemetrySubscribers.deviceIds().forEach { deviceId ->
            if (!telemetryAllowed(TelemetryMetric.STORAGE, deviceId) || !telemetryDue(deviceId, linkDue)) return@forEach
            if (!force && !telemetrySubscribers.shouldSend(storage = status, to = deviceId)) return@forEach
            if (send(deviceId, "telemetry.update", payload, deliveryClass = DeliveryClass.SMALL_CONTROL)) {
                telemetrySubscribers.sent(storage = status, to = deviceId)
                android.util.Log.i("Telun", "PLUGIN storage sent usedBytes=${status.usedBytes} totalBytes=${status.totalBytes}")
            }
        }
    }

    /** Mirrors [publishLocalStorage]: same subscribers, same per-subscriber dead-band. */
    fun publishLocalMemory(force: Boolean = false, linkDue: Boolean = true) {
        if (telemetrySubscribers.isEmpty()) return
        val status = currentAndroidMemoryStatus(appContext) ?: return
        val payload = JSONObject().put("version", 1).put("memoryUsedBytes", status.usedBytes)
            .put("memoryTotalBytes", status.totalBytes).toString().toByteArray()
        telemetrySubscribers.deviceIds().forEach { deviceId ->
            if (!telemetryAllowed(TelemetryMetric.MEMORY, deviceId) || !telemetryDue(deviceId, linkDue)) return@forEach
            if (!force && !telemetrySubscribers.shouldSend(memory = status, to = deviceId)) return@forEach
            if (send(deviceId, "telemetry.update", payload, deliveryClass = DeliveryClass.SMALL_CONTROL)) {
                telemetrySubscribers.sent(memory = status, to = deviceId)
                android.util.Log.i("Telun", "PLUGIN memory sent usedBytes=${status.usedBytes} totalBytes=${status.totalBytes}")
            }
        }
    }

    /**
     * One /proc/stat sample per tick, shared by every subscriber. The first sample after the first
     * subscribe only seeds the baseline; a read failure sends an explicit `cpuUnavailable`.
     */
    private fun publishLocalCpu(linkDue: Boolean = true) {
        val targets = telemetrySubscribers.deviceIds().filter { telemetryAllowed(TelemetryMetric.CPU, it) && telemetryDue(it, linkDue) }
        if (targets.isEmpty()) return
        val sample = readProcStatCpuSample()
        val previous = previousCpuSample
        if (sample != null) previousCpuSample = sample
        val status: CpuStatus = when {
            sample == null -> CpuStatus.Unavailable
            previous == null -> return // first sample: seed only, send nothing
            else -> computeCpuPercent(previous, sample) ?: return
        }
        val payload = JSONObject().put("version", 1)
        when (status) {
            is CpuStatus.Available -> payload.put("cpuPercent", status.percent)
            CpuStatus.Unavailable -> payload.put("cpuUnavailable", true)
        }
        val bytes = payload.toString().toByteArray()
        targets.forEach { send(it, "telemetry.update", bytes, deliveryClass = DeliveryClass.SMALL_CONTROL) }
        android.util.Log.i("Telun", "PLUGIN cpu sent $status")
    }

    /** Thermal state (plus best-effort Celsius) to every subscriber. */
    fun publishLocalTemperature(linkDue: Boolean = true) {
        val targets = telemetrySubscribers.deviceIds().filter { telemetryAllowed(TelemetryMetric.TEMPERATURE, it) && telemetryDue(it, linkDue) }
        if (targets.isEmpty()) return
        val status = currentAndroidTemperatureStatus(appContext)
        val payload = JSONObject().put("version", 1)
        when (status) {
            is TemperatureStatus.Known -> {
                payload.put("thermalState", status.thermalState)
                status.celsius?.let { payload.put("temperatureCelsius", it) }
            }
            TemperatureStatus.Unavailable -> payload.put("temperatureUnavailable", true)
        }
        val bytes = payload.toString().toByteArray()
        targets.forEach { send(it, "telemetry.update", bytes, deliveryClass = DeliveryClass.SMALL_CONTROL) }
        android.util.Log.i("Telun", "PLUGIN temperature sent $status")
    }

    /**
     * MD-4c display side: the dashboard now shows [deviceId] (null = app not visible). Subscribes
     * exactly that peer and unsubscribes the previous one - never the routed peer by default.
     */
    fun showTelemetry(deviceId: String?) {
        // Decide and queue under the subscription's lock, so a concurrent sessionStarted cannot
        // reorder an unsubscribe and a subscribe on the wire.
        synchronized(telemetrySubscription) {
            applyTelemetrySubscription(telemetrySubscription.show(deviceId) { peers.connectedSession(it) != null || transportState(it).linkReady })
        }
    }

    private fun applyTelemetrySubscription(changes: List<TelemetrySubscription.Change>) {
        changes.forEach { change ->
            val (deviceId, kind) = when (change) {
                is TelemetrySubscription.Change.Subscribe -> change.deviceId to "telemetry.subscribe"
                is TelemetrySubscription.Change.Unsubscribe -> change.deviceId to "telemetry.unsubscribe"
            }
            val viaSession = peers.deliver(deviceId) { session ->
                session.outbox.enqueue { session.send(Message(kind = kind, sessionId = session.id)) }
                true
            }
            // BLE CONTROL PLANE: without a session the subscription goes over the device's link.
            if (!viaSession) synchronized(bleLock) { blePeripheral }?.sendMessage(deviceId, kind, "{}".toByteArray())
        }
    }


    /** [sender] (over its session or its BLE link) shows this phone: join the sampling loop, send values now. */
    private fun telemetrySubscribed(sender: String) {
        addTelemetrySubscriber(sender)
        publishBattery(sender, force = true)
        publishLocalStorage(force = true)
        publishLocalMemory(force = true)
    }


    /** BLE CONTROL PLANE: a subscriber reachable only over its BLE link is sampled every 15 s, not every 3 s. */
    private fun telemetryDue(deviceId: String, linkDue: Boolean): Boolean = linkDue || peers.connectedSession(deviceId) != null

    /** Guards the sampling job only (never held while sending or calling out). */
    private val telemetrySamplingLock = Any()

    /** "First subscriber" and the loop start happen as one step (sessions run on separate threads). */
    private fun addTelemetrySubscriber(deviceId: String) = synchronized(telemetrySamplingLock) {
        if (telemetrySubscribers.add(deviceId)) startTelemetrySampling()
    }

    /** "Last subscriber left" and the loop stop happen as one step. */
    private fun removeTelemetrySubscriber(deviceId: String) = synchronized(telemetrySamplingLock) {
        if (telemetrySubscribers.remove(deviceId)) stopTelemetrySampling()
    }

    private fun startTelemetrySampling() = synchronized(telemetrySamplingLock) {
        previousCpuSample = null
        telemetrySamplingJob?.cancel()
        telemetrySamplingJob = scope.launch {
            var tick = 0L
            while (!telemetrySubscribers.isEmpty()) {
                val linkDue = tick++ % TELEMETRY_LINK_EVERY_TICKS == 0L
                publishLocalStorage(linkDue = linkDue)
                publishLocalMemory(linkDue = linkDue)
                publishLocalCpu(linkDue)
                publishLocalTemperature(linkDue)
                delay(TELEMETRY_SAMPLING_INTERVAL_MILLIS)
            }
        }
    }

    private fun stopTelemetrySampling() = synchronized(telemetrySamplingLock) {
        previousCpuSample = null
        telemetrySamplingJob?.cancel()
        telemetrySamplingJob = null
    }

    // endregion

    /** Compatibility path without an explicit target: the routed device. */
    fun sendPing() {
        val deviceId = activePeerId
        if (deviceId == null) {
            mutablePingStatus.value = "No device is connected"
            return
        }
        sendPing(deviceId)
    }

    /**
     * MD-3: pings exactly [deviceId]. The request is tracked as (deviceId, requestId), so its
     * acknowledgement, timeout or disconnect never touches another device's request.
     */
    fun sendPing(deviceId: String) {
        if (!requireNetwork(deviceId)) return // BLE CONTROL PLANE: ping needs the session
        val name = displayName(deviceId)
        if (applicability(FeatureApplicability.Feature.PING, deviceId, localIsSource = true) != FeatureApplicabilityResult.OFFERED) {
            mutablePingStatus.value = if (peers.connectedSession(deviceId) == null) "$name is not connected"
            else "Ping is turned off or not supported on $name"
            return
        }
        val requestId = UUID.randomUUID().toString()
        pings.begin(deviceId, requestId)
        if (!send(deviceId, "ping.request", JSONObject().put("version", 1).toString().toByteArray(), requestId)) {
            pings.failed(deviceId, requestId)
            mutablePingStatus.value = "Ping could not be sent to $name"
            return
        }
        mutablePingStatus.value = "Pinging $name…"
        scope.launch {
            delay(5_000)
            if (pings.timeOut(deviceId, requestId)) mutablePingStatus.value = "$name did not acknowledge the ping"
        }
    }



    /** Advanced Screen Continuity - Remote Start (Case A/B). `current` only ever reaches here on a session whose Mac proved
     *  its pinned identity in tls.auth (PairingState.Connected); the whole message travels inside that TLS session, so a LAN
     *  observer can neither read nor replay it. */
    /** UP-3: checked by [features] (session, replay, payload, version 1); a broken one ends the session, as before. */
    private fun receiveRemoteScreenShareStart(inbound: FeatureRouter.Inbound) {
        val current = activeSession ?: return
        val messageId = inbound.messageId
        if (!featureEnabled(TelunFeature.REMOTE_SCREEN_SHARE, current)) {
            android.util.Log.w("Telun", "REMOTE_START rejected: feature disabled locally")
            sendFeatureState()
            return
        }
        android.util.Log.i("Telun", "REMOTE_START request received from trusted peer=${current.deviceIdForLog()}")
        if (screenCapture.isActive.value) {
            android.util.Log.i("Telun", "REMOTE_START: MediaProjection session already alive - resuming with no user interaction")
            current.send(Message(kind = "screenshare.remoteStartResult", sessionId = current.id, messageId = messageId, status = "already_active"))
            return
        }
        if (pendingRemoteStartRequestId != null) {
            android.util.Log.i("Telun", "REMOTE_START: a request is already pending user action - not showing a duplicate prompt")
            current.send(Message(kind = "screenshare.remoteStartResult", sessionId = current.id, messageId = messageId, status = "pending_user_action"))
            return
        }
        android.util.Log.i("Telun", "REMOTE_START: no active session - requesting minimum legitimate user interaction (notification + system consent)")
        pendingRemoteStartRequestId = messageId
        mutableRemoteScreenShareRequest.value = current.peerName
        current.send(Message(kind = "screenshare.remoteStartResult", sessionId = current.id, messageId = messageId, status = "needs_user_action"))
    }

    private fun receiveRemoteScreenShareStop(@Suppress("UNUSED_PARAMETER") inbound: FeatureRouter.Inbound) {
        val current = activeSession ?: return
        if (!featureEnabled(TelunFeature.REMOTE_SCREEN_SHARE, current)) return
        android.util.Log.i("Telun", "REMOTE_STOP request received from trusted peer=${current.deviceIdForLog()}, active=${screenCapture.isActive.value}")
        if (screenCapture.isActive.value) screenCapture.stop()
        clearRemoteScreenShareRequest()
    }


    /** Called once the pending request has been resolved one way or another - the user acted on the
     *  notification (see MainActivity's EXTRA_REMOTE_START handling), the request went stale, or a
     *  remoteStop arrived. Also cancels the notification via TelunConnectionService's collector. */
    fun clearRemoteScreenShareRequest() {
        pendingRemoteStartRequestId = null
        mutableRemoteScreenShareRequest.value = null
    }

    private fun clearPingStatus() {
        pings.reset()
        mutablePingStatus.value = null
    }

    private fun sendQuickPayload(kind: String, payload: JSONObject): Boolean {
        val current = activeSession ?: return false
        if (mutableState.value !is PairingState.Connected) return false
        val message = featureMessage(current, kind, payload.toString().toByteArray(Charsets.UTF_8)) ?: return false
        scope.launch {
            if (activeSession === current) current.send(message)
        }
        return true
    }

    private fun receiveQuickPayload(current: Session, message: Message) {
        val sender = peers.connectedDeviceId(current) ?: return
        if (message.sessionId != current.id) return
        val id = message.messageId ?: return
        if (!current.acceptMessageId(id)) return
        val data = openPayload(current, message) ?: return
        if (data.size > if (message.kind == "media.state") 32768 else 8192) return
        val payload = runCatching { JSONObject(data.toString(Charsets.UTF_8)) }.getOrNull() ?: return
        // MD-7: "links" from any connected peer; media (feature "media", media.state) only from the routed one.
        val routed = current === activeSession
        if (if (message.kind == "media.state") !routed else !QuickPayloadGate.accepts(payload.optString("feature"), routed)) return
        if (message.kind == "quick.request") {
            val raw = payload.opt("sequence")
            if (raw !is Int && raw !is Long) return
            val sequence = (raw as Number).toLong()
            if (!current.quickSequence.accept(payload.optString("feature"), sequence)) return
        }
        quickActions.receive(message.kind, payload, sender)
    }

    fun sendNotification(
        packageName: String,
        applicationName: String,
        notificationId: String,
        title: String,
        text: String,
        timestamp: Long,
        actions: List<ForwardedNotificationAction> = emptyList(),
        applicationIcon: String? = null,
        callType: String? = null,
        hasSound: Boolean = true,
        availableAudioRoutes: List<String>? = null,
        bluetoothRouteName: String? = null,
        resync: Boolean = false,
        missed: Boolean = false,
        conversationId: String? = null,
        deviceId: String? = null,
    ) {
        val target = notificationRouteTarget(deviceId) ?: return
        callType?.let { lockAttentionForCall(notificationId, it, target) }
        scope.launch(notificationSendDispatcher) {
            if (notificationTargetId() != target) return@launch
            val payload = JSONObject()
                .put("packageName", packageName.take(256))
                .put("applicationName", applicationName.take(128))
                .put("notificationId", notificationId.take(512))
                .put("title", title.take(1_024))
                .put("text", text.take(8_192))
                .put("timestamp", timestamp)
                .put("hasSound", hasSound)
                .apply {
                    if (applicationIcon != null && applicationIcon.length <= MAX_NOTIFICATION_ICON_BASE64_LENGTH) {
                        put("applicationIcon", applicationIcon)
                    }
                    if (callType in setOf("incoming", "ongoing", "screening", "unknown")) {
                        put("callType", callType)
                    }
                    if (!availableAudioRoutes.isNullOrEmpty()) {
                        put("availableAudioRoutes", JSONArray(availableAudioRoutes.take(3)))
                    }
                    if (bluetoothRouteName != null) {
                        put("bluetoothRouteName", bluetoothRouteName.take(64))
                    }
                    if (resync) put("resync", true)
                    // It alerted on the phone while no Mac was connected: the Mac says "N missed" once.
                    if (resync && missed) put("missed", true)
                    // TAP ROUTING POC: the app's own conversation id (Notification.shortcutId), generic
                    // for every app; the Mac decides whether it can map it to a native target.
                    if (!conversationId.isNullOrBlank() && conversationId.length <= 256) put("conversationId", conversationId)
                }
                .put("actions", JSONArray().apply {
                    actions.take(4).forEach { action ->
                        put(JSONObject()
                            .put("actionToken", action.token)
                            .put("title", action.title.take(64))
                            .put("allowsReply", action.allowsReply))
                    }
                })
                .toString()
                .toByteArray()
            // BLE CONTROL PLANE: the session when connected, else the attention Mac's BLE link (no icon,
            // padded; a call keeps its actions and routes - NotificationBle.kt).
            if (send(target, "notifications.post", payload, deliveryClass = DeliveryClass.SMALL_CONTROL)) {
                android.util.Log.i("Telun", "PLUGIN notification sent package=$packageName")
            }
        }
    }

    /** The target an operation is pinned to: [deviceId] when given and still the target, else the target. */
    private fun notificationRouteTarget(deviceId: String? = null): String? {
        val target = notificationTargetId() ?: return null
        return target.takeIf { deviceId == null || deviceId == it }
    }

    /**
     * Spec 4.4 / OD-11: a call freezes the attention Mac it was posted to, from the first `incoming` or
     * `screening` (ringing) to the end of the call. `ongoing` is never moved; `unknown` holds nothing.
     */
    private fun lockAttentionForCall(notificationId: String, callType: String, target: String) {
        val ongoing = when (callType) {
            "incoming", "screening" -> false
            "ongoing" -> true
            else -> return
        }
        callNotificationId = notificationId
        attention.setCallLock(CallLock(target, ongoing))
        broadcastAttentionState()
        // Backstop (security review S-1): whatever path ended the call, the lock never outlives this.
        val generation = ++callLockGeneration
        scope.launch {
            delay(if (ongoing) CALL_LOCK_ONGOING_MAX_MS else CALL_LOCK_RINGING_MAX_MS)
            if (callLockGeneration == generation) releaseAttentionCallLock(notificationId)
        }
    }

    private fun releaseAttentionCallLock(notificationId: String) {
        if (callNotificationId != notificationId) return
        callNotificationId = null
        callLockGeneration++
        attention.setCallLock(null)
        refreshAttention()
        broadcastAttentionState()
    }

    fun sendNotificationRemoved(notificationId: String) {
        releaseAttentionCallLock(notificationId)
        sendNotificationReference("notifications.remove", notificationId)
    }

    /**
     * TELUN NOTIFICATION++ RECONCILIATION: sends the authoritative set of every notificationId
     * Android currently considers eligible (docs/protocol.md, `notifications.sync`), split into parts
     * of at most [MAX_NOTIFICATION_SYNC_IDS_PER_PART]. An empty list is sent as one empty part. Goes
     * through the same ordered notification send queue as posts and removes.
     */
    fun sendNotificationSync(notificationIds: List<String>, deviceId: String? = null) {
        val connectedSession = notificationSession(deviceId) ?: return
        scope.launch(notificationSendDispatcher) {
            if (notificationSession(deviceId) !== connectedSession) return@launch
            sendNotificationSyncParts(connectedSession, notificationIds)
        }
    }

    /**
     * MD-9: an empty `notifications.sync` to a Mac that is no longer the notification target - it
     * removes every copy of this phone's notifications there (the Mac scopes a sync to its
     * authenticated sender, so other devices' notifications are untouched).
     */
    private fun sendNotificationClear(deviceId: String, session: Session) {
        scope.launch(notificationSendDispatcher) {
            // Became the target again meanwhile: its reconciliation replaces this cleanup.
            if (peers.connectedSession(deviceId) !== session || notificationTargetId() == deviceId) return@launch
            sendNotificationSyncParts(session, emptyList())
        }
    }

    /** Runs on [notificationSendDispatcher]: every part of one sync goes to the same session. */
    private fun sendNotificationSyncParts(connectedSession: Session, notificationIds: List<String>) {
        val syncId = UUID.randomUUID().toString()
        val parts = notificationSyncParts(notificationIds)
        parts.forEachIndexed { index, ids ->
            val payload = JSONObject()
                .put("version", 1)
                .put("syncId", syncId)
                .put("part", index + 1)
                .put("parts", parts.size)
                .put("notificationIds", JSONArray(ids))
                .toString()
                .toByteArray()
            val message = featureMessage(connectedSession, "notifications.sync", payload) ?: return@forEachIndexed
            // The session's own outbox, like posts and removes (send()): a sync never overtakes a post.
            connectedSession.outbox.enqueue { connectedSession.send(message) }
        }
        android.util.Log.i("Telun", "PLUGIN notification sync sent ids=${notificationIds.size} parts=${parts.size}")
    }

    /**
     * MD-9: the one Mac notifications go to now - the attention Mac (Attention.kt), committed by the
     * last [refreshNotificationTarget]. It may be unreachable for a moment (its loss grace).
     */
    internal fun notificationTargetId(): String? = notificationTargets.target

    /** Connected Macs that may receive notifications from this phone, with their sessions. */
    private fun notificationEligibleSessions(): Map<String, Session> =
        targets(FeatureApplicability.Feature.NOTIFICATION_MIRROR)
            .mapNotNull { entry -> peers.connectedSession(entry.deviceId)?.let { entry.deviceId to it } }
            .toMap()

    /** The target's session for one notification message; [deviceId] pins an operation to the
     *  target it started with (nothing is sent once the target has changed). */
    private fun notificationSession(deviceId: String? = null): Session? {
        val target = notificationTargetId() ?: return null
        if (deviceId != null && deviceId != target) return null
        return peers.connectedSession(target)
    }

    /**
     * MULTI-MAC ATTENTION: every Mac that may hold attention (Attention.kt) - trusted, phone alerts
     * allowed for it (the local notifications grant and its capability: the session's, else its
     * last session's, persisted, D1) - with its routes now. A Mac whose session says it does not take
     * notifications is no candidate; a session whose features.update has not arrived yet does not
     * decide (attentionCandidate); one with neither route stays a candidate (its loss grace).
     */
    private fun attentionCandidates(): List<AttentionCandidate> {
        val sessions = peers.connectedInOrder().associate { it.deviceId to it.order }
        val overTcp = notificationEligibleSessions().keys
        val links = synchronized(bleLock) { blePeripheral }?.status()?.links?.keys.orEmpty()
        return registry.trustedDeviceIds().mapNotNull { id ->
            val sessionOffers = if (id in sessions && peers.capabilities(id) != null) id in overTcp else null
            attentionCandidate(
                id, sessions[id], sessionOffers,
                lastSessionOffers = sessionOffers == null && offeredByLastSession(FeatureApplicability.Feature.NOTIFICATION_MIRROR, id),
                ble = id in links,
                state = attentionReports.state(id),
            )
        }
    }

    /**
     * MULTI-MAC ATTENTION: re-evaluates the attention Mac, then the notification and media targets
     * that follow it. Called whenever a route, a grant or a capability changes; never claims.
     */
    private fun refreshAttention() {
        val candidates = attentionCandidates()
        // A grant turned off or a capability gone: nothing of that Mac stays (A3).
        attentionReports.knownDevices().filter { id -> candidates.none { it.deviceId == id } }.forEach {
            attentionReports.forget(it)
            attentionSettingRequests.forget(it)
        }
        val step = attention.evaluate(candidates, SystemClock.elapsedRealtime())
        attentionGraceRefresh?.cancel()
        attentionGraceRefresh = step.recheckAtMs?.let { at ->
            scope.launch {
                delay(maxOf(0L, at - SystemClock.elapsedRealtime()) + 200)
                refreshAttention()
            }
        }
        if (step.changed) attentionChanged("evaluated")
        refreshNotificationTarget()
        refreshMediaTarget()
    }

    /**
     * Phase 1 implicit claim: an authenticated user action from [deviceId] (clipboard sent to this
     * phone, Find, Ping) - the user is at that Mac. Called only after the action was accepted, and
     * only while it came on the sender's current [session] (null: over its BLE link, still up). Never
     * from a reconnect or a session start.
     */
    private fun userActedOn(deviceId: String, session: Session?) {
        // A Mac that reports (Phase 2) claims through its reports and a challenge (OD-28); only one that does not keeps the Phase 1 claim (K10).
        if (attentionReports.hasReported(deviceId)) return
        if (session != null && peers.connectedSession(deviceId) !== session) return
        if (session == null && !transportState(deviceId).linkReady) return
        if (!attention.claim(deviceId, attentionCandidates(), SystemClock.elapsedRealtime())) return
        attentionChanged("claimed")
        refreshAttention()
    }

    private fun attentionChanged(reason: String) {
        val target = attention.target
        android.util.Log.i("${ProductName.DISPLAY}", "ATTENTION target=${target?.take(8) ?: "none"} reason=$reason")
        diagnostics.record("attention", "changed", outcome = reason, peer = target)
        mutableDeviceDirectoryRevision.update { it + 1 }
        broadcastAttentionState()
    }

    /** `attention.state` to every Mac that reports: whether phone alerts are on it, and why (A7: no name, no time). */
    private fun broadcastAttentionState() {
        attentionReports.knownDevices().filter(attentionReports::hasReported).forEach { sendAttentionState(it) }
    }

    /** One Mac's view of attention (spec OD-13): `here`, `r` only for the holder, the setting, and [challenge] for a claim's intent. */
    private fun sendAttentionState(deviceId: String, challenge: String? = null) {
        val here = attention.target == deviceId
        val payload = JSONObject().put("v", 1).put("k", "attention.state").put("here", here).put("auto", attention.autoSwitching)
        if (here) payload.put("r", if (attention.callLockedFor(deviceId)) "call" else if (attention.byClaim) "using" else "fallback")
        challenge?.let { payload.put("ch", it) }
        send(deviceId, "attention.state", payload.toString().toByteArray(Charsets.UTF_8), deliveryClass = DeliveryClass.SMALL_CONTROL)
    }

    private fun receiveAttentionReportOverLink(sender: String, plaintext: ByteArray) {
        val payload = runCatching { JSONObject(String(plaintext, Charsets.UTF_8)) }.getOrNull()
        if (payload == null) {
            diagnostics.record("attention", "report_dropped", outcome = "invalid", peer = sender)
            return
        }
        receiveAttentionReport(sender, payload, session = null)
    }

    /**
     * A Mac's `attention.report` (spec R-E5): schema, sender is a candidate, bound to the sender's current
     * session or live link (A3), then the ledger and the challenge decide; only a claim whose challenge
     * answered reaches the tracker's rules. [session] is null for a report over the BLE link.
     */
    private fun receiveAttentionReport(sender: String, payload: JSONObject, session: Session?) {
        fun dropped(reason: String) = diagnostics.record("attention", "report_dropped", outcome = reason, peer = sender)
        if (session != null && peers.connectedSession(sender) !== session) return dropped("not_current_session")
        if (session == null && !transportState(sender).linkReady) return dropped("link_not_ready")
        // A4: the kind inside the payload is the kind it travelled as.
        val report = parseAttentionReport(payload) ?: return dropped("invalid")
        val now = SystemClock.elapsedRealtime()
        if (attentionCandidates().none { it.deviceId == sender }) return dropped("not_a_candidate")
        val result = attentionReports.accept(sender, report, now) { "%016x".format(attentionRandom.nextLong()) }
        when (result) {
            is AttentionReports.Result.Dropped -> {
                dropped(result.reason.name.lowercase())
                if (result.reason == AttentionReports.Reason.ADOPT_LIMIT) refreshAttention() // F5: its state is unknown now
            }
            is AttentionReports.Result.Accepted -> {
                refreshAttention()
                sendAttentionState(sender)
            }
            is AttentionReports.Result.Challenge -> {
                refreshAttention()
                sendAttentionState(sender, challenge = result.challenge)
            }
            is AttentionReports.Result.Claim -> {
                if (attention.claim(sender, attentionCandidates(), now, result.kind)) {
                    attentionChanged("claimed")
                    refreshAttention()
                }
                sendAttentionState(sender)
            }
        }
    }

    private fun receiveAttentionSettingOverLink(sender: String, plaintext: ByteArray) {
        val payload = runCatching { JSONObject(String(plaintext, Charsets.UTF_8)) }.getOrNull()
        if (payload == null) {
            diagnostics.record("attention", "setting_dropped", outcome = "invalid", peer = sender)
            return
        }
        receiveAttentionSetting(sender, payload, session = null)
    }

    /**
     * A Mac's `attention.setting` (R-SET1, OD-29): a request, never a command. Same checks as a report
     * (schema, candidate, current session or live link, ledger without adopting an epoch). Turning
     * automatic switching on and choosing the Mac apply at once (the same rules as on the phone); turning
     * it off waits for the user on this phone. The answer is always `attention.state`.
     */
    private fun receiveAttentionSetting(sender: String, payload: JSONObject, session: Session?) {
        fun dropped(reason: String) = diagnostics.record("attention", "setting_dropped", outcome = reason, peer = sender)
        if (session != null && peers.connectedSession(sender) !== session) return dropped("not_current_session")
        if (session == null && !transportState(sender).linkReady) return dropped("link_not_ready")
        val request = parseAttentionSetting(payload) ?: return dropped("invalid")
        if (attentionCandidates().none { it.deviceId == sender }) return dropped("not_a_candidate")
        attentionReports.acceptRequest(sender, request.epoch, request.sequence)?.let { return dropped(it.name.lowercase()) }
        val now = SystemClock.elapsedRealtime()
        when {
            request.use -> {
                // Only while automatic switching is on, and never the user's own choice (security review S-2, user decision 25. 12.).
                if (!attention.autoSwitching) dropped("use_auto_off")
                else if (attention.target == sender) dropped("use_holder")
                else if (!attentionSettingRequests.allowApply(sender, now)) dropped("request_limit")
                else {
                    val moved = attention.switchOnRequest(sender, attentionCandidates(), now)
                    diagnostics.record("attention", "setting_request", outcome = if (moved) "use" else "use_refused")
                    if (moved) {
                        attentionChanged("requested")
                        refreshAttention()
                    }
                }
            }
            request.auto == true -> {
                attentionSettingRequests.cancel(sender)
                if (!attention.autoSwitching) {
                    if (attentionSettingRequests.allowApply(sender, now)) {
                        diagnostics.record("attention", "setting_request", outcome = "auto_on")
                        setAttentionAutoSwitching(true)
                    } else {
                        dropped("request_limit")
                    }
                }
            }
            attention.autoSwitching -> {
                if (attentionSettingRequests.submit(sender, now)) {
                    diagnostics.record("attention", "setting_request", outcome = "auto_off_waiting")
                    mutableDeviceDirectoryRevision.update { it + 1 }
                    // The Mac learns the outcome only from the state: a "Keep" and an expiry both answer when the request's time is up (R-T1 oracle).
                    scope.launch {
                        delay(AttentionSettingRequests.TTL_MS + 500)
                        sendAttentionState(sender)
                    }
                } else {
                    dropped("request_limit")
                }
            }
        }
        sendAttentionState(sender)
    }

    /** UI: the Macs that asked to turn automatic switching off and wait for the user (R-SET1); expired ones are gone. */
    internal fun pendingAttentionSettingRequests(): Set<String> = attentionSettingRequests.pending(SystemClock.elapsedRealtime())

    /** UI: the user's answer to [deviceId]'s request. Only a request still waiting counts; the Mac learns the result from `attention.state`. */
    internal fun resolveAttentionSettingRequest(deviceId: String, allow: Boolean) {
        val valid = attentionSettingRequests.resolve(deviceId, SystemClock.elapsedRealtime())
        diagnostics.record("attention", "setting_answer", outcome = if (valid && allow) "allowed" else if (valid) "kept" else "expired")
        if (valid && allow) {
            setAttentionAutoSwitching(false)
        } else {
            // "Keep" says nothing yet: the requester's answer comes when the request's time is up, exactly as for an expiry.
            mutableDeviceDirectoryRevision.update { it + 1 }
        }
    }

    /** UI: automatic switching of the attention Mac by claims (Phase 2, R-T1); on by default. */
    internal fun attentionAutoSwitching(): Boolean = attention.autoSwitching

    /** UI: turns automatic switching on or off. Off leaves only the fallback and the manual choice. */
    internal fun setAttentionAutoSwitching(enabled: Boolean) {
        if (attention.autoSwitching == enabled) return
        settings.attentionAutoSwitching = enabled
        attention.setAutoSwitching(enabled, SystemClock.elapsedRealtime())
        diagnostics.record("attention", "auto_switching", outcome = if (enabled) "on" else "off")
        mutableDeviceDirectoryRevision.update { it + 1 }
        broadcastAttentionState()
    }

    /**
     * UI (R-M1): the user chose [deviceId] as the Mac phone alerts go to. Past the claim limits, never past
     * eligibility or a call. False when it was refused (the Mac is asleep, gone, or a call is under way).
     */
    internal fun chooseAttentionMac(deviceId: String): Boolean {
        if (!attention.chooseManually(deviceId, attentionCandidates(), SystemClock.elapsedRealtime())) return false
        attentionChanged("chosen")
        refreshAttention()
        return true
    }

    /** UI: the attention Mac is frozen by a call (spec 4.4): no switch, no prompt now. */
    internal fun attentionOnCall(): Boolean = attention.target?.let(attention::callLockedFor) == true

    /** UI: whether the attention Mac was chosen by the user (R-M2), for the "Chosen by you" label. */
    internal fun attentionChosenManually(): Boolean = attention.manual

    /** UI: the Mac phone alerts go to now, or null. */
    internal fun attentionDeviceId(): String? = attention.target

    /** UI: whether phone alerts may go to [deviceId] at all (its notifications grant here). */
    internal fun phoneAlertsAllowed(deviceId: String): Boolean = settings.isEnabled(TelunFeature.NOTIFICATIONS, deviceId)

    /** Whether the attention Mac can be reached now (it may be inside its loss grace). */
    internal fun notificationTargetReachable(): Boolean =
        notificationTargetId()?.let { peers.connectedSession(it) != null || transportState(it).linkReady } == true

    /**
     * MD-9: re-evaluates the notification target: the attention Mac (refreshAttention). A Mac that
     * just became the target (or whose session is new) is reconciled once - silent re-posts plus the
     * authoritative sync; every other eligible Mac gets an empty sync once per session, so no stale
     * copy outlives a target change. Serialized, so concurrent callers apply their evaluations in order.
     */
    private fun refreshNotificationTarget() {
        synchronized(notificationTargets) {
            val overTcp = notificationEligibleSessions()
            val target = attention.target
            // BLE CONTROL PLANE: the attention Mac stays eligible over its authenticated BLE link alone.
            val bleLinks = synchronized(bleLock) { blePeripheral }?.status()?.links?.mapValues { it.value.session }.orEmpty()
            val sessions = peers.connectedInOrder().map { it.deviceId }.toSet()
            // Over the link alone, "offered" is evaluated with the Mac's last-session capabilities
            // (persisted, D1) and today's grant here.
            val overLink = notificationLinkCandidate(
                target, bleLinks, sessions,
                offered = { offeredByLastSession(FeatureApplicability.Feature.NOTIFICATION_MIRROR, it) },
            )
            val eligible: Map<String, Any> = overTcp + listOfNotNull(overLink?.let { (id, link) -> id to notificationLinkTokens.token(id, link) })
            val step = notificationTargets.update(target, eligible)
            step.clear.forEach { id -> overTcp[id]?.let { sendNotificationClear(id, it) } }
            step.reconcile?.let(TelunNotificationListenerService::requestReconciliation)
            step.reconcile?.let { diagnostics.record("feature", "resync_requested", "notifications", peer = it) }
            if (step.reconcile != null || step.clear.isNotEmpty()) {
                android.util.Log.i(
                    "${ProductName.DISPLAY}",
                    "PLUGIN notification target=${target?.take(8) ?: "none"} reconcile=${step.reconcile != null} cleared=${step.clear.size}",
                )
            }
        }
    }

    /**
     * MD-10: re-evaluates the Media Continuity target: the attention Mac, as for notifications. A Mac that just
     * became the target, or whose session is new, gets a fresh complete state (artwork included);
     * every other eligible Mac gets "no session" once per session, so none keeps a stale player.
     */
    private fun refreshMediaTarget() {
        synchronized(mediaTargets) {
            val overTcp = targets(FeatureApplicability.Feature.MEDIA_REMOTE)
                .mapNotNull { entry -> peers.connectedSession(entry.deviceId)?.let { entry.deviceId to it } }
                .toMap()
            // P5: a TCP candidate stays one over its authenticated BLE link while the session is gone.
            val bleLinks = synchronized(bleLock) { blePeripheral }?.status()?.links?.mapValues { it.value.session }.orEmpty()
            val candidates = mediaContinuityBle.candidates(
                overTcp, bleLinks, locallyAllowed = { settings.isEnabled(TelunFeature.MEDIA, it) },
                sessionUp = peers.connectedInOrder().map { it.deviceId }.toSet(),
                linkTakesMedia = { linkCapabilities.of(it)?.get(TelunFeature.MEDIA.key) },
            )
            val eligible = candidates.tokens
            // Nothing else changes when only time passes: re-evaluate when the earliest grace ends.
            mediaGraceRefresh?.cancel()
            mediaGraceRefresh = candidates.graceEndsAtMs?.let { endsAt ->
                scope.launch {
                    delay(maxOf(0L, endsAt - System.currentTimeMillis()) + 200)
                    refreshMediaTarget()
                }
            }
            candidates.releasedOverLink.forEach(mediaRemote::sendCleared) // over the link: no session
            // MULTI-MAC ATTENTION: Now Playing is on the attention Mac only, while that Mac takes media
            // (its media grant and capability); never on another Mac. P5's link and grace keep it eligible.
            val target = attention.target?.takeIf { it in eligible }
            val step = mediaTargets.update(target, eligible)
            step.clear.forEach(mediaRemote::sendCleared)
            if (step.reconcile != null) {
                mediaRemote.sendFreshState()
                diagnostics.record("feature", "resync_requested", "media", peer = step.reconcile)
            }
            if (step.reconcile != null || step.clear.isNotEmpty()) {
                android.util.Log.i(
                    "${ProductName.DISPLAY}",
                    "MEDIA target=${target?.take(8) ?: "none"} fresh=${step.reconcile != null} cleared=${step.clear.size}",
                )
            }
        }
    }

    /**
     * Pushes a `calls.state` (v2) update. Nothing on Android currently calls this: the
     * incoming-call signal in production is still the notification-based callType path in
     * sendNotification, driven by TelunNotificationListenerService/CallsController. A prior
     * attempt to source this from a dedicated InCallService was reverted because Telecom will
     * not bind a non-UI InCallService for an app that lacks the privileged
     * `CONTROL_INCALL_EXPERIENCE` permission. This method and the
     * matching Mac-side handling are kept as a ready protocol for a future call-state source.
     */
    fun sendCallState(callId: String, state: String, callerName: String, callerNumber: String) {
        if (!isFeatureAvailable(TelunFeature.CALLS)) return
        val connectedSession = activeSession ?: return
        if (mutableState.value !is PairingState.Connected) return
        scope.launch {
            if (activeSession !== connectedSession || mutableState.value !is PairingState.Connected) return@launch
            // TELUN CONNECTIVITY CRASH FIX (2026-09-25): see sendBattery's identical guard for why.
            val payload = JSONObject()
                .put("version", 1)
                .put("callId", callId)
                .put("state", state)
                .put("callerName", callerName.take(128))
                .put("callerNumber", callerNumber.take(32))
                .toString()
                .toByteArray()
            connectedSession.send(featureMessage(connectedSession, "calls.state", payload) ?: return@launch)
            diagnostics.record("calls", "state_sent", outcome = state)
        }
    }

    private fun sendNotificationReference(kind: String, notificationId: String) {
        if (notificationId.isBlank()) return
        val target = notificationRouteTarget() ?: return
        scope.launch(notificationSendDispatcher) {
            if (notificationTargetId() != target) return@launch
            val payload = JSONObject()
                .put("notificationId", notificationId.take(512))
                .toString()
                .toByteArray()
            // BLE CONTROL PLANE: notifications.remove is on the BLE table; anything else stays on the session.
            val deliveryClass = if (kind == "notifications.remove") DeliveryClass.SMALL_CONTROL else DeliveryClass.SESSION_ONLY
            send(target, kind, payload, deliveryClass = deliveryClass)
        }
    }

    /** Compatibility path without an explicit target: the routed device. */
    fun findMac() {
        activePeerId?.let(::startFinding)
    }

    /** MD-3: asks exactly [deviceId] to ring. */
    fun startFinding(deviceId: String): Boolean {
        if (applicability(FeatureApplicability.Feature.FIND_DEVICE, deviceId, localIsSource = true) != FeatureApplicabilityResult.OFFERED &&
            !offeredOverLink(TelunFeature.FIND_DEVICE, deviceId)
        ) {
            return false
        }
        return sendFindCommand("find.start", deviceId)
    }

    /** MD-3: asks exactly [deviceId] to stop ringing; other devices keep ringing. */
    fun stopFinding(deviceId: String): Boolean = sendFindCommand("find.stop", deviceId)

    /**
     * Stop everything this device knows about: silence this phone (telling every peer that asked)
     * and stop every peer we made ring. Used by the Stop button, the notification action and when
     * the feature is turned off.
     */
    fun stopFinding() {
        stopLocalRinging()
        find.remoteRinging().forEach { stopFinding(it) }
    }

    /** Silences this phone and tells each peer that asked for it that it stopped. */
    fun stopLocalRinging() = synchronized(findLock) {
        val requesters = find.stopLocalRinging()
        stopPhoneRinging()
        requesters.forEach { sendFindCommand("find.stopped", it) }
    }

    private fun sendFindCommand(kind: String, deviceId: String): Boolean =
        send(deviceId, kind, JSONObject().put("alertId", "active").toString().toByteArray(), deliveryClass = DeliveryClass.SMALL_CONTROL)

    /** MD-3: a device's session ended - drop only that device's Ping and Find state. */
    private fun deviceSessionEnded(deviceId: String) {
        lastSentBattery.remove(deviceId)
        // BLE CONTROL PLANE: telemetry, clipboard and Find continue over the device's BLE link; they end with it.
        if (!transportState(deviceId).linkReady) deviceUnreachable(deviceId)
        endFileTransfers(deviceId) // MD-6
        quickActions.deviceEnded(deviceId) // MD-7
        if (pings.deviceEnded(deviceId)) mutablePingStatus.value = "${displayName(deviceId)} disconnected"
        mutableDeviceDirectoryRevision.update { it + 1 }
    }

    /** No session and no BLE link to [deviceId] any more: its pending clipboard sends and Find state end. */
    private fun deviceUnreachable(deviceId: String) {
        // MD-4c: only this peer's telemetry, subscription and dead-band state go away.
        mutableTelemetry.update { DeviceTelemetryStore.remove(it, deviceId) }
        removeTelemetrySubscriber(deviceId)
        telemetrySubscription.sessionEnded(deviceId)
        clipboardDeviceEnded(deviceId) // MD-5
        synchronized(findLock) {
            if (find.deviceEnded(deviceId)) stopPhoneRinging()
            mutableRemoteRinging.value = find.remoteRinging()
        }
    }

    /** BLE CONTROL PLANE: a link that went away with no session ends that device's state; a new one gets the battery. */
    private fun linksChanged() {
        val now = synchronized(bleLock) { blePeripheral }?.status()?.links?.keys?.toSet().orEmpty()
        val previous = lastLinkDevices
        lastLinkDevices = now
        mutableBluetoothLinkedDeviceIds.value = now
        (previous - now).forEach { sessionSuspect.remove(it); hotspotAnnounced.remove(it) } // the link that showed the session dead is gone
        (now - previous).forEach { announceHotspot(it, force = true) } // HOTSPOT: a new link learns where the hotspot is
        // Review D3: a change made while the Mac was away reaches it over the link too (on a session it goes at auth).
        (now - previous).filter { peers.connectedSession(it) == null }.forEach { id ->
            scope.launch(Dispatchers.IO) { sendConnectionMode(id, connectionModes.state(id)) }
        }
        (previous - now).filter { peers.connectedSession(it) == null }.forEach(::deviceUnreachable)
        (now - previous).filter { peers.connectedSession(it) == null }.forEach {
            sendLinkFeatureState(it) // PROD-36: what this phone takes, before anything else over the link
            publishBattery(it, force = true)
            synchronized(telemetrySubscription) {
                telemetrySubscription.sessionEnded(it)
                applyTelemetrySubscription(telemetrySubscription.sessionStarted(it))
            }
        }
    }

    /** BLE CONTROL PLANE: [feature] may use [deviceId]'s BLE link alone (BleControlPlane.kt linkOffered). */
    private fun offeredOverLink(feature: TelunFeature, deviceId: String): Boolean = linkOffered(
        sessionUp = peers.connectedSession(deviceId) != null,
        linkReady = transportState(deviceId).linkReady,
        peerTookFeature = linkCapabilities.has(deviceId, feature.key),
        locallyAllowed = settings.isEnabled(feature, deviceId),
    )

    /** BLE CONTROL PLANE (D1): whether [deviceId]'s last-session capabilities are known (persisted). */
    internal fun linkCapabilitiesKnown(deviceId: String): Boolean = linkCapabilities.of(deviceId) != null

    /** BLE CONTROL PLANE: [feature] evaluated with [deviceId]'s last-session capabilities and today's grant. */
    private fun offeredByLastSession(feature: FeatureApplicability.Feature, deviceId: String): Boolean {
        val peer = device(deviceId) ?: return false
        return FeatureApplicability.evaluate(feature, localProfile, peer.copy(capabilities = linkCapabilities.of(deviceId)), localIsSource = true) { key ->
            TelunFeature.entries.firstOrNull { it.key == key }?.let { settings.isEnabled(it, deviceId) } ?: true
        } == FeatureApplicabilityResult.OFFERED
    }

    /** MD-3: the local Find grant for this device was revoked - it may no longer make this phone ring. */
    private fun deviceAuthorizationChanged(deviceId: String) {
        mutableDeviceDirectoryRevision.update { it + 1 }
        quickActions.policyChanged() // MD-7: a peer's links grant/capability changed (routed or not)
        if (settings.isEnabled(TelunFeature.FIND_DEVICE, deviceId)) return
        synchronized(findLock) {
            if (deviceId !in find.localRequesters()) return
            if (find.peerStopped(deviceId)) stopPhoneRinging()
            sendFindCommand("find.stopped", deviceId)
        }
    }

    /** Connected devices to which [feature] is offered from this device (MD-3 target picker). */
    internal fun targets(feature: FeatureApplicability.Feature): List<DeviceDirectoryEntry> =
        deviceDirectory().filter { offeredTo(feature, it) }

    /**
     * Whether [feature] is offered from this device to [deviceId] now. BLE CONTROL PLANE: a device
     * reachable only over its BLE link keeps the features that work over the link (clipboard, find).
     */
    internal fun offeredTo(feature: FeatureApplicability.Feature, deviceId: String): Boolean =
        deviceDirectory().firstOrNull { it.deviceId == deviceId }?.let { offeredTo(feature, it) } == true

    private fun offeredTo(feature: FeatureApplicability.Feature, entry: DeviceDirectoryEntry): Boolean =
        if (entry.connection == PeerConnectionState.CONNECTED) {
            applicability(feature, entry.deviceId, localIsSource = true) == FeatureApplicabilityResult.OFFERED
        } else {
            LINK_FEATURES[feature]?.let { offeredOverLink(it, entry.deviceId) } == true
        }

    private fun displayName(deviceId: String): String = device(deviceId)?.name ?: "The device"


    /** find.start / find.stop from [sender], over its [session] or (null) its BLE link. */
    private fun handleFindCommand(sender: String, plaintext: ByteArray, start: Boolean, session: Session?) {
        if (start && !settings.isEnabled(TelunFeature.FIND_DEVICE, sender)) return
        if (findAlertId(plaintext) == null) return
        synchronized(findLock) {
            // Re-checked under the lock: a session (or link) that ended meanwhile must not leave state behind.
            if (session != null && peers.connectedSession(sender) !== session) return
            if (session == null && !transportState(sender).linkReady) return
            if (start) {
                if (find.localRingRequested(sender)) {
                    startPhoneRinging()
                    if (!mutablePhoneRinging.value) find.peerStopped(sender) // no sound could start: not served
                }
                sendFindCommand(if (mutablePhoneRinging.value) "find.started" else "find.stopped", sender)
            } else {
                if (find.peerStopped(sender)) stopPhoneRinging()
                sendFindCommand("find.stopped", sender)
            }
        }
        android.util.Log.i("Telun", "PLUGIN find-device ${if (start) "started" else "stopped"}")
        if (start) userActedOn(sender, session) // Find is a user action on that Mac (its own checks above)
    }

    private fun startPhoneRinging() {
        if (mutablePhoneRinging.value) return
        val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        val ringtone = RingtoneManager.getRingtone(appContext, uri) ?: return
        ringtone.audioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) ringtone.isLooping = true
        findRingtone = ringtone
        mutablePhoneRinging.value = true
        ringtone.play()
    }

    private fun stopPhoneRinging() {
        runCatching { findRingtone?.stop() }
        findRingtone = null
        mutablePhoneRinging.value = false
    }

    /** MD-6: sends [uri] to [deviceId], whichever peer legacy features are routed to. Never another peer. */
    fun sendFile(deviceId: String, uri: Uri, onResult: ((Boolean) -> Unit)? = null) {
        val name = displayName(deviceId)
        if (peers.connectedSession(deviceId) == null) {
            // Files turned off for this Mac here: never queued (the connected path refuses it too).
            if (!settings.isEnabled(TelunFeature.FILES, deviceId)) {
                mutableFileTransferStatus.value = FileTransferText.turnedOff(name)
                onResult?.invoke(false)
                return
            }
            // Not here now: queue it for this Mac (never another one) and send it when it's back.
            scope.launch {
                val result = outbox.enqueue(deviceId, uri)
                mutableQueuedFiles.value = outbox.counts()
                mutableFileTransferStatus.value = when (result) {
                    FileOutbox.Result.QUEUED -> FileTransferText.queued(name)
                    FileOutbox.Result.TOO_LARGE -> FileTransferText.QUEUE_TOO_LARGE
                    FileOutbox.Result.FULL -> FileTransferText.QUEUE_FULL
                    FileOutbox.Result.NO_SPACE -> FileTransferText.QUEUE_NO_SPACE
                    FileOutbox.Result.UNREADABLE -> FileTransferText.QUEUE_UNREADABLE
                }
                onResult?.invoke(false)
                // The Mac may have come back while the file was being copied.
                if (result == FileOutbox.Result.QUEUED) sendQueuedFiles(deviceId)
            }
            return
        }
        if (applicability(FeatureApplicability.Feature.FILES, deviceId, localIsSource = true) != FeatureApplicabilityResult.OFFERED) {
            mutableFileTransferStatus.value = FileTransferText.turnedOff(name)
            onResult?.invoke(false)
            return
        }
        startFileTransfer(deviceId, uri, assetKey = null, onResult = onResult)
    }

    /** The queue for [deviceId], once its session is up and it takes files (one pass at a time). */
    private val sendingQueued = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    private fun filesOffered(deviceId: String) =
        applicability(FeatureApplicability.Feature.FILES, deviceId, localIsSource = true) == FeatureApplicabilityResult.OFFERED

    /**
     * The queue owns its files (code review 2026-11-22): their rows never offer Try again. A file
     * leaves the queue when it was sent, or when it failed on a session that is still up (the Mac
     * refused or never confirmed it); a failure because the session went keeps it for the next one.
     */
    private fun sendQueuedFiles(deviceId: String) {
        if (peers.connectedSession(deviceId) == null || !filesOffered(deviceId)) return
        if (!sendingQueued.add(deviceId)) return
        scope.launch {
            try {
                outbox.prune()
                for (file in outbox.take(deviceId)) {
                    val session = peers.connectedSession(deviceId) ?: break
                    // Re-checked per file: Don't Send, Forget, or Files turned off mid-pass stop it.
                    if (!file.exists() || !filesOffered(deviceId)) break
                    val done = CompletableDeferred<Boolean>()
                    startFileTransfer(deviceId, Uri.fromFile(file), assetKey = null, keepForRetry = false) { done.complete(it) }
                    val sent = done.await()
                    if (sent || peers.connectedSession(deviceId) === session) outbox.done(file)
                    mutableQueuedFiles.value = outbox.counts()
                }
            } finally {
                sendingQueued.remove(deviceId)
                mutableQueuedFiles.value = outbox.counts()
            }
        }
    }

    /** Drops the files waiting for [deviceId]. */
    fun clearQueuedFiles(deviceId: String) {
        scope.launch {
            outbox.clear(deviceId)
            mutableQueuedFiles.value = outbox.counts()
        }
    }

    /** MD-8: the routed peer - Photo Sync's target only when no Mac is selected for legacy features. */
    internal fun routedDeviceId(): String? = activePeerId

    /** MD-8: the connected peers that can take Photo Sync from this phone now (applicability per device). */
    internal fun photoSyncTargets(): List<String> = targets(FeatureApplicability.Feature.PHOTO_SYNC).map { it.deviceId }

    /** MD-8: one Photo Sync asset to exactly [deviceId] (the batch's target); never another peer. */
    fun sendSyncAsset(uri: Uri, assetKey: String, deviceId: String, onResult: (Boolean) -> Unit) {
        if (deviceId !in photoSyncTargets()) {
            mutableFileTransferStatus.value = if (peers.connectedSession(deviceId) == null) {
                "${displayName(deviceId)} is not connected — photo was not sent"
            } else {
                "Photo Sync is turned off on ${displayName(deviceId)}"
            }
            onResult(false)
            return
        }
        startFileTransfer(deviceId, uri, assetKey = assetKey, onResult = onResult)
    }

    /** One outgoing transfer, bound to [deviceId]'s session for its whole lifetime. */
    private fun startFileTransfer(
        deviceId: String,
        uri: Uri,
        assetKey: String?,
        keepForRetry: Boolean = true,
        onResult: ((Boolean) -> Unit)?,
    ) {
        val connectedSession = peers.connectedSession(deviceId)
        if (connectedSession == null) {
            mutableFileTransferStatus.value = FileTransferText.notConnected(displayName(deviceId))
            onResult?.invoke(false)
            return
        }
        val peerName = displayName(deviceId)
        val key = FileTransferKey(deviceId, UUID.randomUUID().toString())
        val transferId = key.transferId
        // A queued file is the queue's to retry, never the row's (it may be gone by then).
        if (keepForRetry) outgoingFileSources[key] = uri
        diagnostics.record("transfer", "send_started")
        updateFileTransfer(key, "Selected file", "Preparing…", true, outgoing = true)
        var succeeded = false
        // TLN-0026: one transfer per Mac at a time, in the order they were started (Mutex is fair).
        val turn = sendTurns.getOrPut(deviceId) { kotlinx.coroutines.sync.Mutex() }
        // Registered before it runs, so a disconnect in between still finds and cancels it.
        val job = scope.launch(start = CoroutineStart.LAZY) {
            succeeded = OutgoingFileSender(SessionFileSend(key, uri, connectedSession), connectedSession.id, transferId, peerName,
                assetKey, turn, turnOwner = key).run()
        }
        outgoingFileJobs.put(key, job)
        job.invokeOnCompletion {
            outgoingFileJobs.remove(key, job)
            onResult?.invoke(succeeded)
        }
        job.start()
    }

    /** What one outgoing file does to this coordinator's state (rows, pending answers, the session). */
    private inner class SessionFileSend(private val key: FileTransferKey, private val uri: Uri, private val session: Session) : FileSendEffects {
        private val resolver = appContext.contentResolver

        override fun describe(): FileDescription {
            var name = "file"
            var size = -1L
            if (uri.scheme == "file") uri.path?.let(::File)?.let { name = it.name; size = it.length() }
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use
                cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let { name = cursor.getString(it) ?: name }
                cursor.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 && !cursor.isNull(it) }?.let { size = cursor.getLong(it) }
            }
            return FileDescription(name.take(255), resolver.getType(uri) ?: "application/octet-stream", size)
        }

        override fun openStream() = resolver.openInputStream(uri)

        override fun row(name: String, status: String, active: Boolean, succeeded: Boolean) =
            updateFileTransfer(key, name, status, active, outgoing = true, succeeded = succeeded)

        override fun refused(name: String, status: String) {
            mutableFileTransferStatus.value = status
            row(name, status, active = false, succeeded = false)
        }

        override fun offer(payload: ByteArray) = featureMessage(session, "files.offer", payload, transferId = key.transferId)
        override fun completion(payload: ByteArray) = featureMessage(session, "files.complete", payload)
        override fun send(message: Message) = session.send(message)

        override fun expectAccept() = CompletableDeferred<Boolean>().also { pendingFileAccepts.put(key, it) }
        override fun stopExpectingAccept() { pendingFileAccepts.remove(key) }
        override fun expectConfirmation() = CompletableDeferred<Boolean>().also { pendingFileCompletions.put(key, it) }
        override fun stopExpectingConfirmation() { pendingFileCompletions.remove(key) }

        override fun cancelled() = key in cancelledFileTransfers || outgoingFileJobs[key] == null

        override fun delivered(name: String) {
            outgoingFileSources.remove(key)
            diagnostics.record("transfer", "send_completed")
            android.util.Log.i("Telun", "PLUGIN file sent to=${key.deviceId.take(8)}")
        }
    }

    /** TLN-0026: the per-Mac send turn (one outgoing transfer at a time per Mac). */
    private val sendTurns = java.util.concurrent.ConcurrentHashMap<String, kotlinx.coroutines.sync.Mutex>()

    /** Cancels one transfer (by its row id): only its own peer is told, nothing else is touched. */
    fun cancelFileTransfer(rowId: String) {
        val key = FileTransferKey.fromRowId(rowId) ?: return
        val session = peers.connectedSession(key.deviceId)
        cancelledFileTransfers.add(key)
        if (session != null) {
            scope.launch {
                repeat(3) { attempt ->
                    if (peers.connectedSession(key.deviceId) === session) {
                        session.send(Message(kind = "files.cancel", sessionId = session.id, transferId = key.transferId))
                    }
                    if (attempt < 2) delay(250)
                }
            }
        }
        outgoingFileJobs.remove(key)?.cancel()
        incomingFiles.remove(key)?.cancel()
        pendingFileAccepts.remove(key)?.complete(false)
        pendingFileCompletions.remove(key)?.complete(false)
        removeFileTransfer(rowId, "Transfer cancelled")
        diagnostics.record("transfer", "cancelled")
    }

    fun cancelFileTransfer() = mutableFileTransfers.value.values.filter { it.active }.forEach { cancelFileTransfer(it.id) }

    /** Retries to the same peer; if it is gone, says so instead of using another one. */
    fun retryFileTransfer(rowId: String) {
        val key = FileTransferKey.fromRowId(rowId) ?: return
        val uri = outgoingFileSources[key] ?: return
        val name = displayName(key.deviceId)
        if (peers.connectedSession(key.deviceId) == null) {
            removeFileTransfer(rowId, FileTransferText.reconnectToRetry(name))
            return
        }
        if (applicability(FeatureApplicability.Feature.FILES, key.deviceId, localIsSource = true) != FeatureApplicabilityResult.OFFERED) {
            removeFileTransfer(rowId, FileTransferText.turnedOff(name))
            return
        }
        mutableFileTransfers.update { it - rowId }
        outgoingFileSources.remove(key)
        diagnostics.record("transfer", "retry_started")
        startFileTransfer(key.deviceId, uri, assetKey = null, onResult = null)
    }

    fun diagnosticsReport(): String {
        val stateName = when (mutableState.value) {
            PairingState.Idle -> "idle"
            is PairingState.Connecting -> "connecting"
            is PairingState.Connected -> "connected"
            is PairingState.Failed -> "failed"
        }
        val localFeatures = TelunFeature.entries.associateWith { settings.isEnabled(it, null) }
        return diagnostics.report(
            appContext, stateName, mutableFileTransfers.value.values, localFeatures, mutableRemoteFeatures.value, peerLinkReports(),
            retryShadow.report(), peerReachability(),
        )
    }

    /**
     * P2 PEER REACHABILITY (read-only): every trusted or connected peer across TCP, BLE, discovery
     * and proven feature freshness. Reads existing state only; sends nothing and decides nothing.
     */
    internal fun peerReachability(): List<PeerReachability> {
        val links = linkOutages.links()
        val ble = synchronized(bleLock) { blePeripheral }?.status()
        val presence = registry.presence()
        val now = SystemClock.elapsedRealtime()
        val attentionMac = attention.target
        val active = activePeerId
        return (registry.trustedDeviceIds() + peers.connectedInOrder().map { it.deviceId }).distinct().sorted().map { id ->
            val session = peers.connectedSession(id)
            PeerReachabilityBuilder.build(
                PeerReachabilityBuilder.Inputs(
                    deviceId = id,
                    tcpState = peers.state(id),
                    tcpLastReceivedMs = session?.lastReceivedAtMillis,
                    tcpHeartbeatSupported = session?.heartbeatSupported == true,
                    link = links[id],
                    ble = ble,
                    presence = presence[id],
                    capabilitiesReceived = peers.capabilities(id) != null,
                    attention = attentionMac == id,
                    active = active == id,
                ),
                now,
            )
        }
    }

    /** CONNECTIVITY DIAGNOSTICS V1: every trusted, connected or recently failing peer. */
    private fun peerLinkReports(): List<PeerLinkReport> {
        val links = linkOutages.links()
        val lastOutages = linkOutages.lastOutages()
        val now = SystemClock.elapsedRealtime()
        val trusted = registry.trustedDeviceIds()
        return (trusted + peers.connectedInOrder().map { it.deviceId }).distinct().sorted().map { id ->
            PeerLinkReport(
                deviceId = id,
                state = peers.state(id).name.lowercase(),
                lastReceivedAgeMs = peers.connectedSession(id)?.let { now - it.lastReceivedAtMillis },
                reconnectAttempts = reconnectAttempts[id] ?: 0,
                link = links[id],
                lastOutage = lastOutages[id],
            )
        }
    }

    private fun recordLink(events: List<LinkEvent>) = events.forEach { diagnostics.record(it) }

    /**
     * Only trusted devices have outages (an announced id is not proof before authentication), and
     * not while the device has another, connected session (a losing duplicate dial is no outage).
     */
    private fun recordConnectFailed(deviceId: String, reason: LinkReason, identityMismatch: Boolean = false, attempt: Int? = null) {
        if (deviceId !in registry.trustedDeviceIds()) return
        if (peers.connectedSession(deviceId) != null) {
            retryShadow.attemptSuperseded(deviceId, attempt) // another session of this peer is connected
            return
        }
        recordLink(linkOutages.connectFailed(deviceId, reason))
        retryShadow.attemptFailed(deviceId, reason, identityMismatch, attempt)
    }

    fun clearTransferHistory() {
        val inactiveIds = mutableFileTransfers.value.values.filterNot(FileTransferState::active).map(FileTransferState::id)
        inactiveIds.mapNotNull(FileTransferKey::fromRowId).forEach { outgoingFileSources.remove(it) }
        mutableFileTransfers.update { rows -> rows.filterValues(FileTransferState::active) }
        refreshFileTransferSummary()
    }

    fun stop() {
        pause()
        synchronized(bleLock) {
            blePeripheral?.shutdown()
            blePeripheral = null
        }
        scope.cancel()
    }

    fun pause() {
        announceOff()
        recordPresence(presenceDebouncer.flushAll(SystemClock.elapsedRealtime()))
        diagnostics.flushSuppressedAttempts()
        diagnostics.record("app", "paused")
        running = false
        hotspotWatch?.cancel() // review: the recheck ends with the coordinator
        // Audit C-24: Turn off closes the TLS listener and ends handshakes in progress (start() opens it again); it used to keep
        // accepting, and a finished dial could still become a session after the pause.
        tlsControl?.stop()
        synchronized(bleLock) { blePeripheral?.stop() }
        reconnectJobs.values.forEach(Job::cancel)
        reconnectJobs.clear()
        (peers.identifiedSessions() + peers.pendingSessions()).forEach { endSession(it, Reconnect.NONE) }
        failureMessage = null
        synchronized(findLock) {
            find.reset()
            mutableRemoteRinging.value = emptySet()
            stopPhoneRinging()
        }
        mutableTelemetry.value = emptyMap()
        lastSentBattery.clear()
        synchronized(telemetrySamplingLock) {
            telemetrySubscribers.reset()
            stopTelemetrySampling()
        }
        clearPingStatus()
        quickActions.reset()
        mediaRemote.reset()
        videoChannel.reset()
        mutableRemoteFeatures.value = defaultFeatureState()
        endFileTransfers(null)
        refreshState()
    }

    /**
     * Per-session heartbeat expiry (audit C-02): on its own coroutine, so a read loop stuck in a write cannot keep a dead session
     * connected. A timeout ends only this device's session, the way the read loop ends a connected one that went away.
     */
    private fun watchHeartbeat(current: Session) = scope.launch(Dispatchers.Default) {
        watchSessionLiveness(
            HEARTBEAT_INTERVAL_MILLIS,
            alive = { peers.contains(current) },
            expired = {
                peers.phase(current) == PeerSessionPhase.CONNECTED &&
                    heartbeatExpired(current.heartbeatSupported, current.lastReceivedAtMillis, SystemClock.elapsedRealtime())
            },
        ) {
            val sinceLastReceivedMs = SystemClock.elapsedRealtime() - current.lastReceivedAtMillis
            android.util.Log.w("Telun", "CONNECTION lost: heartbeat timed out (sinceLastReceivedMs=$sinceLastReceivedMs)")
            diagnostics.record(
                "heartbeat", "timeout", peer = peers.deviceId(current), attempt = current.shadowAttempt,
                session = sessionPseudonym(current.id),
                data = mapOf(
                    "sinceLastReceivedMs" to sinceLastReceivedMs, "heartbeatSupported" to current.heartbeatSupported,
                    "sinceLastSentMs" to SystemClock.elapsedRealtime() - current.lastSentAtMillis,
                    "processUptimeMs" to SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime(),
                ) + AppStateSnapshot.facts(appContext) + networkProbe.wifiContext(),
            )
            if (current.closeReason == null) current.closeReason = LinkReason.HEARTBEAT // a cause already known stays (QA R3)
            diagnostics.record("transport", "disconnected", "reconnecting")
            endSession(current, reconnectAfterLoss(current))
        }
    }

    /** The session's read loop, pings and teardown (its input is fed by the TLS registry; the expiry is watchHeartbeat's). */
    private fun readLoop(current: Session, deadlineWatchdog: Job?) {
        val result = runCatching {
            while (true) {
                try {
                    val line = current.input.readProtocolLine()
                    if (line == null) {
                        android.util.Log.w("Telun", "CONNECTION read loop: stream ended (readProtocolLine returned null)")
                        break
                    }
                    current.lastReceivedAtMillis = SystemClock.elapsedRealtime()
                    val authenticatedBefore = !current.shadowActiveReported && peers.phase(current) == PeerSessionPhase.CONNECTED
                    receive(current, Message.decode(line))
                    // R3a: the first message after authentication is the evidence of an ACTIVE session.
                    if (authenticatedBefore) {
                        current.shadowActiveReported = true
                        peers.connectedDeviceId(current)?.let {
                            diagnostics.record("session", "active", peer = it, attempt = current.shadowAttempt, session = sessionPseudonym(current.id))
                            retryShadow.active(it, current.shadowAttempt)
                        }
                    }
                } catch (_: SocketTimeoutException) {
                    if (!peers.contains(current)) break
                    // Handshake and verification deadlines run on watchHandshakeDeadlines, not here:
                    // this branch only runs after 10 s of silence, which a peer can always prevent.
                    // The expiry itself is decided by watchHeartbeat (audit C-02), never here: this loop can block in a write.
                    if (peers.phase(current) == PeerSessionPhase.CONNECTED) {
                        if (!current.send(Message(
                                kind = "heartbeat.ping",
                                sessionId = current.id,
                                messageId = UUID.randomUUID().toString(),
                            ))
                        ) {
                            android.util.Log.w("Telun", "CONNECTION lost: heartbeat.ping send failed")
                            diagnostics.record("heartbeat", "send_failed", peer = peers.deviceId(current), session = sessionPseudonym(current.id))
                            current.closeReason = LinkReason.READ_WRITE_ERROR
                            break
                        }
                    }
                }
            }
        }
        deadlineWatchdog?.cancel()
        result.exceptionOrNull()?.let {
            android.util.Log.w("Telun", "CONNECTION read loop ended with exception: ${it.javaClass.simpleName}") // C-26: a message may name the address
        }
        if (!peers.contains(current)) return // already ended (duplicate, displaced, forgotten, paused)
        if (current.closeReason == null) current.closeReason = classifyReadLoopEnd(result.exceptionOrNull())
        if (peers.phase(current) == PeerSessionPhase.CONNECTED) {
            if (current.closeReason == LinkReason.PROTOCOL_ERROR) {
                // A rejected handshake message on a connected session: reconnect with backoff, so a
                // peer that keeps violating the protocol cannot drive a tight reconnect loop.
                android.util.Log.w("Telun", "CONNECTION closed after protocol violation peer=${current.deviceIdForLog()}")
                diagnostics.record("protocol", "handshake_rejected", "reconnecting", peer = peers.deviceId(current))
                endSession(current, Reconnect.BACKOFF)
                return
            }
            current.deviceIdForLog().let { android.util.Log.i("Telun", "CONNECTION lost: clean disconnect after being connected peer=$it") }
            diagnostics.record("transport", "disconnected", "reconnecting")
            endSession(current, reconnectAfterLoss(current))
        } else if (current.closedWithExplanation) {
            // Closed on purpose; the device list or a card already says why (not a dialog per attempt).
            endSession(current, Reconnect.NONE)
        } else {
            val reason = result.exceptionOrNull()?.let { "disconnected before confirmation: ${it.message}" }
                ?: "disconnected before confirmation"
            android.util.Log.w("Telun", "CONNECTION lost: $reason")
            // A paired device's automatic reconnect that drops is retried quietly; a dialog belongs to a
            // pairing the user started (a code was shown).
            val peer = current.remoteDeviceId.ifEmpty { current.expectedDeviceId.orEmpty() }
            val pairedReconnect = peer.isNotEmpty() && registry.identityKey(peer) != null && peers.phase(current) != PeerSessionPhase.VERIFYING
            failSession(current, "Pairing connection lost", showToUser = !pairedReconnect)
        }
    }

    private enum class Reconnect { NONE, IMMEDIATE, BACKOFF }

    /**
     * Ends exactly one session. Other devices' sessions are untouched; single-peer feature state is
     * reset only when this was the routed (active) session.
     */
    private fun endSession(current: Session, reconnect: Reconnect) =
        // The TLS registry's end and the read loop's end of one session race: only the one that detaches it tears it down.
        endOnce(peers, current, close = current::close) { endDetachedSession(current, it, reconnect) }

    private fun endDetachedSession(current: Session, detached: PeerDetached, reconnect: Reconnect) {
        // Lifecycle is bound to this session object: only the session that was started ends its
        // device (a failed pending dial or an older session never ends a newer one).
        val identifiedDeviceId = detached.identifiedDeviceId
        val wasConnected = detached.wasConnected
        val deviceId = detached.deviceId
        current.close()
        clearMmsIncoming(current) // F8
        val now = SystemClock.elapsedRealtime()
        diagnostics.record(
            "session", if (wasConnected) "lost" else "ended_before_auth",
            current.closeReason?.token ?: if (reconnect == Reconnect.NONE) "local_close" else LinkReason.UNKNOWN.token,
            peer = identifiedDeviceId ?: current.expectedDeviceId, durationMs = now - current.createdAtMillis,
            attempt = current.shadowAttempt, session = sessionPseudonym(current.id),
            data = mapOf(
                "direction" to if (current.initiatedLocally) "outgoing" else "incoming",
                "sinceLastReceivedMs" to now - current.lastReceivedAtMillis,
                "sinceLastSentMs" to now - current.lastSentAtMillis,
                "processUptimeMs" to now - android.os.Process.getStartElapsedRealtime(),
                "reconnect" to reconnect.name,
            ) + AppStateSnapshot.facts(appContext) + networkProbe.wifiContext(),
        )
        // CONNECTIVITY DIAGNOSTICS V1: only ends that reconnect are outages (pause/forget are not).
        if (reconnect != Reconnect.NONE) {
            val reason = current.closeReason ?: LinkReason.UNKNOWN
            if (wasConnected && identifiedDeviceId != null) {
                if (identifiedDeviceId in registry.trustedDeviceIds()) {
                    recordLink(linkOutages.disconnected(identifiedDeviceId, reason))
                    retryShadow.attemptEnded(identifiedDeviceId, current.shadowAttempt)
                    retryShadow.sessionLost(identifiedDeviceId)
                }
            } else if (current.initiatedLocally || identifiedDeviceId != null) {
                (identifiedDeviceId ?: current.expectedDeviceId)?.let { recordConnectFailed(it, reason, current.shadowIdentityMismatch, current.shadowAttempt) }
            }
        }
        recomputeActivePeer()
        identifiedDeviceId?.let { peerLifecycle.sessionEnded(it, current) }
        if (deviceId == null || deviceId !in registry.trustedDeviceIds()) return
        when (reconnect) {
            Reconnect.NONE -> Unit
            Reconnect.IMMEDIATE -> connectTrustedPeersIfNeeded(RetryTrigger.SESSION_LOST)
            Reconnect.BACKOFF -> scheduleReconnect(deviceId)
        }
    }

    /** Fails one session (handshake or protocol error) and backs off reconnecting to that device only. */
    private fun failSession(
        current: Session,
        message: String,
        reason: LinkReason = LinkReason.PROTOCOL_ERROR,
        showToUser: Boolean = true,
    ) {
        android.util.Log.w("Telun", "PAIRING failed: $message (peer=${current.deviceIdForLog()})")
        if (current.closeReason == null) current.closeReason = reason
        if (showToUser) failureMessage = message
        // Only a real protocol/authentication failure is a protocol event; every other end before
        // authentication is recorded by endSession as session/ended_before_auth with its reason.
        val failure = current.closeReason ?: reason
        if (failure == LinkReason.PROTOCOL_ERROR || failure == LinkReason.AUTH_ERROR) {
            diagnostics.record(
                "protocol", "session_failed", failure.token,
                peer = peers.deviceId(current) ?: current.expectedDeviceId, attempt = current.shadowAttempt,
            )
        }
        endSession(current, Reconnect.BACKOFF)
    }

    /** Binds a socket to the device it announced (proved later by the identity signature). */
    private fun identify(current: Session, remoteId: String): Boolean {
        val outcome = peers.identify(current, remoteId)
        if (outcome.result != PeerIdentifyResult.IDENTIFIED) {
            android.util.Log.i("Telun", "CONNECT rejecting connection for peer=${remoteId.take(8)}: ${outcome.result}")
            diagnostics.record(
                "session", "rejected", outcome.result.name, peer = remoteId, attempt = current.shadowAttempt,
                data = mapOf(
                    "direction" to if (current.initiatedLocally) "outgoing" else "incoming",
                    "existingState" to peers.state(remoteId).name,
                    "existingSinceLastReceivedMs" to peers.connectedSession(remoteId)?.let { SystemClock.elapsedRealtime() - it.lastReceivedAtMillis },
                ),
            )
            val identifiedDeviceId = peers.deviceId(current)
            peers.remove(current)
            identifiedDeviceId?.let { peerLifecycle.sessionEnded(it, current) }
            current.close()
            retryShadow.attemptSuperseded(remoteId, current.shadowAttempt)
            refreshState()
            return false
        }
        outcome.displaced?.let {
            android.util.Log.i("Telun", "CONNECT simultaneous dial with peer=${remoteId.take(8)}: keeping the lower-id initiated connection")
            diagnostics.record("session", "displaced", "simultaneous_dial", peer = remoteId, attempt = it.shadowAttempt)
            it.close()
            // Audit C-22: identify already took it out of the table, so no later end finds it: its per-device state ends here.
            peerLifecycle.sessionEnded(remoteId, it)
            retryShadow.attemptSuperseded(remoteId, it.shadowAttempt)
        }
        return true
    }

    /** The routing seam: recomputes which connected device today's single-peer features use. */
    private fun recomputeActivePeer() {
        val previous: Session?
        synchronized(coreLock) {
            val state = settings.state.value
            val next = DeviceRouting.activePeer(state.deviceRoutingMode, state.legacyFeaturesDeviceId, peers.connectedInOrder())
            if (next == activePeerId) {
                refreshState()
                return
            }
            previous = activeSession
            activePeerId = next
            android.util.Log.i("Telun", "ROUTING active peer -> ${next?.take(8) ?: "none"}")
            // Feature resets happen before any message of the new peer can be consumed.
            activePeerChanged(previous)
            refreshState()
        }
    }

    /**
     * Feature layer only. Today's single-peer features restart against the newly routed session.
     * No session, capability, trust or connection state changes, and no capability update is sent.
     */
    private fun activePeerChanged(previous: Session?) {
        // (4) Transfers and acknowledgements bound to the previous peer cannot complete through the
        // feature layer any more; finish them now instead of letting them time out.
        // MD-6: file transfers are not part of it - they belong to their own peer.
        // MD-7: neither are handoff links; only the routed peer's media state goes.
        quickActions.routedPeerChanged()
        // Webcam: a request or a stream belongs to the Mac that was routed (review 2026-11-23, W1).
        mutableWebcamRequest.value = null
        webcam.stop()
        videoChannel.reset()
        mutableRemoteFeatures.value = defaultFeatureState()
        // Notifications, calls and Now Playing follow the attention Mac, not this peer (Attention.kt).
        val current = activeSession
        if (current == null || peers.phase(current) != PeerSessionPhase.CONNECTED) return
        activePeerId?.let(peers::capabilities)?.let { capabilities ->
            applyRemoteFeatures(TelunFeature.entries.associateWith { capabilities[it.key] ?: false })
        }
    }

    /**
     * Today's single-value status (UI, notification, tiles, feature guards), derived from the Core.
     * [PairingState.Connected] means the routed (active) device is connected.
     */
    private fun refreshState() = synchronized(coreLock) {
        val active = activeSession
        anyPeerConnected.value = peers.connectedInOrder().isNotEmpty()
        val failure = failureMessage
        mutableState.value = when {
            active != null && peers.phase(active) == PeerSessionPhase.CONNECTED ->
                PairingState.Connected(active.remoteDeviceId, active.peerName)
            failure != null -> PairingState.Failed(failure)
            else -> (peers.pendingSessions() + peers.identifiedSessions())
                    .firstOrNull { it.initiatedLocally && peers.phase(it) != PeerSessionPhase.CONNECTED }
                    ?.let { PairingState.Connecting(it.peerName) }
                ?: PairingState.Idle
        }
    }

    /** Dials every trusted, discovered device that has no session yet (lower deviceId dials). */
    private fun connectTrustedPeersIfNeeded(trigger: RetryTrigger) {
        // Without its own key this phone cannot reconnect to anyone (the recovery card explains).
        if (identity == null) return
        if (!running) {
            recordReconnectDecisions(trigger, listening = false)
            return
        }
        synchronized(coreLock) {
            recordReconnectDecisions(trigger, listening = true)
            // C-06: a peer at a new address is not held by a retry aimed at its old one; the planner below dials it now. Review S-1:
            // keyed by host, at most once per NEW_ENDPOINT_BYPASS_WINDOW_MILLIS per peer and counted as an attempt.
            val endpointsNow = registry.presence().mapValues { (_, p) -> p.endpoints.map { it.host }.toSet() }
            val now = SystemClock.elapsedRealtime()
            newlyDiscoveredEndpoints(discoveredEndpoints, endpointsNow).keys.forEach { id ->
                if (peers.connectedSession(id) != null || !newEndpointBypassAllowed(newEndpointBypassAt[id], now)) return@forEach
                reconnectJobs.remove(id)?.let { job ->
                    job.cancel()
                    newEndpointBypassAt[id] = now
                    reconnectAttempts[id] = ((reconnectAttempts[id] ?: 0) + 1).coerceAtMost(30)
                    diagnostics.record("reconnect", "retry_now", "new_endpoint", peer = id)
                }
            }
            discoveredEndpoints = endpointsNow
            ReconnectPlanner.discoveryDialTargets(
                localDeviceId,
                registry.trustedDeviceIds(),
                registry.presence(),
                endpointIndex = { id -> reconnectAttempts[id] ?: 0 },
            ) { id ->
                peers.isBusy(id) || reconnectJobs.containsKey(id) || !connectionModes.mode(id).usesWiFi || // PROD-57
                    peerSleep.isAsleep(id, now) // PROD-63: a sleeping Mac stays in mDNS; a dial would wake it
            }.forEach { (id, endpoint) ->
                val name = registry.presence()[id]?.name ?: "${ProductName.DISPLAY} device"
                android.util.Log.i("Telun", "RECONNECT auto-pair match peer=${id.take(8)}")
                dial(endpoint.host, endpoint.port, name, id, trigger)
            }
            armPeerDialsFallback()
        }
    }

    /** The trusted, discovered peers this phone waits for because their id is lower (they dial), and nothing else holds them. */
    private fun peerSkipReason(id: String): String? = reconnectSkipReason(
        localDeviceId, id, trusted = id in registry.trustedDeviceIds(), state = peers.state(id), sessionBusy = peers.isBusy(id),
        dialInFlight = false, backoffPending = reconnectJobs.containsKey(id), presence = registry.presence()[id],
    )

    /**
     * PEER_DIALS FALLBACK (audit C-05, as the Mac's): a Mac this phone sees but that does not connect within the grace gets one dial
     * from the phone. Hardware 2026-12-26: the phone saw the Mac after an outage and waited, because only the lower id dials.
     */
    private fun armPeerDialsFallback() {
        val now = SystemClock.elapsedRealtime()
        val waitFor = registry.trustedDeviceIds().filter {
            peerSkipReason(it) == "peer_dials" && connectionModes.mode(it).usesWiFi && !peerSleep.isAsleep(it, now) // PROD-63
        }.toSet()
        peerDialsFallback.arm(waitFor) { peer -> firePeerDialsFallback(peer) }.forEach { peer ->
            diagnostics.record("reconnect", "fallback_armed", "peer_dials", peer = peer, data = mapOf("graceMs" to PEER_DIALS_FALLBACK_GRACE_MILLIS))
        }
    }

    private fun firePeerDialsFallback(peer: String) = synchronized(coreLock) {
        val reason = when {
            !running || identity == null -> "not_listening"
            !connectionModes.mode(peer).usesWiFi -> connectionModes.mode(peer).wire // PROD-57
            peerSleep.isAsleep(peer, SystemClock.elapsedRealtime()) -> "asleep" // PROD-63
            else -> peerSkipReason(peer)
        }
        val presence = registry.presence()[peer]
        if (reason != "peer_dials" || presence == null || presence.endpoints.isEmpty()) {
            // Connected, handshaking, already retrying, no longer discovered or trusted: nothing to do.
            diagnostics.record("reconnect", "fallback_skipped", reason ?: "dialled_normally", peer = peer)
            return@synchronized
        }
        val endpoint = presence.endpoints[(reconnectAttempts[peer] ?: 0).mod(presence.endpoints.size)]
        android.util.Log.i("Telun", "RECONNECT peer_dials fallback: peer=${peer.take(8)} did not connect within ${PEER_DIALS_FALLBACK_GRACE_MILLIS / 1000}s")
        diagnostics.record("reconnect", "fallback_dial", "peer_dials_grace_expired", peer = peer, data = mapOf("endpointKind" to classifyEndpoint(endpoint.host)))
        dial(endpoint.host, endpoint.port, presence.name, peer, RetryTrigger.PRESENCE)
    }

    /** C-06: the endpoint hosts of the last discovery pass, per device, and when a new one last replaced a retry; under coreLock. */
    private var discoveredEndpoints: Map<String, Set<String>> = emptyMap()
    private val newEndpointBypassAt = HashMap<String, Long>()

    private val peerDialsFallback = PeerDialsFallback { delayMillis, work -> scope.launch { delay(delayMillis); work() } }

    /** PROD-63: Macs that went to sleep; not dialled until they speak again (PeerSleep). */
    private val peerSleep = PeerSleep()

    /**
     * PROD-63: [deviceId] goes to sleep. Its session ends here without a reconnect (no heartbeat timeout, no redial that
     * would wake it), any retry to it is dropped; it connects again by itself when it wakes. Other Macs are untouched.
     */
    private fun peerWentToSleep(deviceId: String, session: Session?) {
        if (deviceId !in registry.trustedDeviceIds()) return
        peerSleep.asleep(deviceId, SystemClock.elapsedRealtime())
        reconnectJobs.remove(deviceId)?.cancel()
        diagnostics.record("reconnect", "peer_asleep", if (session != null) "session" else "link", peer = deviceId)
        session?.let {
            if (it.closeReason == null) it.closeReason = LinkReason.PEER_ASLEEP
            endSession(it, Reconnect.NONE)
        }
    }

    /**
     * RECONNECT DIAGNOSTICS: why each trusted peer is (not) dialled by this pass, recorded only when
     * a peer's reason changes. Read-only - computed before and independently of the planner call.
     */
    private fun recordReconnectDecisions(trigger: RetryTrigger, listening: Boolean) = runCatching {
        val presence = registry.presence()
        val reasons = registry.trustedDeviceIds().associateWith { id ->
            if (!listening) "not_listening" else reconnectSkipReason(
                localDeviceId, id, trusted = true, state = peers.state(id), sessionBusy = peers.isBusy(id),
                dialInFlight = false, backoffPending = reconnectJobs.containsKey(id), presence = presence[id],
            )
        }
        reconnectDecisions.changes(reasons).forEach { (peer, reason) ->
            diagnostics.record(
                "reconnect", "skipped", reason, peer = peer,
                data = mapOf("trigger" to trigger.token, "reconnectAttempts" to (reconnectAttempts[peer] ?: 0)),
            )
        }
    }

    /** Protocol messages owned by the Core; everything else belongs to a feature. */
    private val coreMessageKinds = setOf(
        "heartbeat.ping", "heartbeat.pong", "features.update",
        // TLS-30: the Mac forgot this phone (sent just before its Forget closes the session).
        "trust.forgotten",
        // PROD-57: the Mac's connection mode (the later change wins on both devices).
        "link.mode",
    )

    /** MD-3: features that address devices explicitly; consumed from every connected session. */
    private val deviceAddressedMessageKinds = setOf(
        "ping.request", "ping.ack", "find.start", "find.stop", "find.started", "find.stopped",
        "attention.report", "attention.setting",
        // MD-4c: telemetry is per peer in both directions.
        "battery.update", "telemetry.update", "telemetry.subscribe", "telemetry.unsubscribe",
        // MD-5: clipboard is sent to and accepted from an explicit peer.
        "clipboard.update", "clipboard.rich", "clipboard.ack", "clipboard.rejected",
        // PROD-16 (security review S1): Phone & Messages serves every allowed Mac, routed or not;
        // the handler checks the grant (receivePhoneAppsMessage).
        "phone.request", "sms.send", "mms.send", "mms.chunk",
        // User 2026-11-25: a Mac's Phone window calls from the phone it shows, routed or not; the
        // handler checks Calls for that Mac (receiveCallRequest).
        "calls.request",
        // MD-6: file transfers belong to the peer that sends or receives them.
        "files.offer", "files.accept", "files.chunk", "files.chunk.ack", "files.complete",
        "files.complete.ack", "files.rejected", "files.cancel", "files.cancel.ack",
        // MD-7: quick actions reach any connected peer; receiveQuickPayload keeps feature "media"
        // with the routed peer (QuickPayloadGate). media.state stays routed-only.
        "quick.request", "quick.result",
        // MD-9: Mac commands for this phone's notifications, accepted only from the target Mac.
        "notifications.dismiss", "notifications.dismissMany", "notifications.action",
        // MD-10: Media Continuity commands, accepted only from the media target Mac.
        "media.remote.action",
    )

    // The one place a received feature payload is opened (the TLS session protects it). Session, state and message id checks stay with the
    // caller. FeatureRouter opens its kinds through the function it is given.

    /** The payload of [message]; null without a payload or when it is not valid base64. */
    private fun openPayload(current: Session, message: Message): ByteArray? =
        openPlainPayload(message)

    /** The one place an outgoing feature payload becomes a message. */
    private fun featureMessage(session: Session, kind: String, payload: ByteArray, messageId: String = UUID.randomUUID().toString(),
                              transferId: String? = null, sequence: Long? = null): Message? {
        return plainFeatureMessage(kind, payload, session.id, messageId, transferId, sequence)
    }

    private fun receive(current: Session, message: Message) {
        // TLS-30: a session this phone is forgetting carries nothing more in.
        if (current.revoking) return
        // Anything over the session shows it reaches the Mac: no longer suspect.
        peers.connectedDeviceId(current)?.let(sessionSuspect::remove)
        // COMPATIBILITY SEAM: features consume only the routed session. An inactive session stays
        // connected; its feature messages are received by the Core but not consumed yet.
        if (message.kind !in coreMessageKinds && message.kind !in deviceAddressedMessageKinds && current !== activeSession) {
            if (peers.phase(current) == PeerSessionPhase.CONNECTED && current.unconsumedFeatureMessages++ == 0) {
                android.util.Log.i("Telun", "ROUTING feature messages from inactive peer=${current.deviceIdForLog()} not consumed (kind=${message.kind})")
                diagnostics.record("routing", "inactive_peer_feature_message", "not_consumed")
            }
            return
        }
        // UP-3 POC: kinds moved to the router are checked once there; the rest still goes through the `when`.
        when (val outcome = features.dispatch(routerView(current), message.kind, message.sessionId, message.messageId, message.payload)) {
            FeatureRouter.Outcome.NotMine -> Unit
            FeatureRouter.Outcome.Handled -> return
            is FeatureRouter.Outcome.Dropped -> {
                android.util.Log.i("Telun", "ROUTER dropped ${message.kind}: ${outcome.reason}")
                return
            }
            is FeatureRouter.Outcome.Invalid -> {
                android.util.Log.i("Telun", "ROUTER invalid ${message.kind}: ${outcome.reason}")
                messageDropped(current, outcome.reason)
                return
            }
            is FeatureRouter.Outcome.EndSession -> return failSession(current, "Invalid ${message.kind}")
        }
        when (message.kind) {
            "quick.request", "quick.result", "media.state" -> receiveQuickPayload(current, message)
            "heartbeat.ping" -> {
                if (message.sessionId != current.id || peers.phase(current) != PeerSessionPhase.CONNECTED) return
                current.heartbeatSupported = true
                current.send(Message(kind = "heartbeat.pong", sessionId = current.id, messageId = message.messageId))
            }
            "heartbeat.pong" -> {
                if (message.sessionId == current.id && peers.phase(current) == PeerSessionPhase.CONNECTED) {
                    current.heartbeatSupported = true
                }
            }
            "features.update" -> receiveFeatureState(current, message)
            "trust.forgotten" -> {
                if (message.sessionId == current.id && peers.phase(current) == PeerSessionPhase.CONNECTED) peerForgotThisPhone(current)
            }
            "link.mode" -> {
                val mode = ConnectionMode.fromWire(message.status)
                val at = message.sequence
                if (message.sessionId != current.id || peers.phase(current) != PeerSessionPhase.CONNECTED) Unit
                else if (message.status == PeerSleep.STATUS) peers.connectedDeviceId(current)?.let { peerWentToSleep(it, current) }
                else if (mode != null && at != null && at >= 0) {
                    peers.connectedDeviceId(current)?.let { receiveConnectionMode(it, ConnectionModeState(mode, at)) }
                }
            }
            "clipboard.update" -> receiveClipboard(current, message, rich = false)
            "clipboard.rich" -> receiveClipboard(current, message, rich = true)
            "clipboard.ack" -> {
                val sender = peers.connectedDeviceId(current) ?: return
                val messageId = message.messageId ?: return
                finishClipboardSend(messageId, ClipboardSendResult.DELIVERED, "Delivered to ${displayName(sender)}") {
                    clipboardSends.acknowledge(messageId, from = sender)
                }
                android.util.Log.i("Telun", "PLUGIN clipboard acknowledged")
            }
            "clipboard.rejected" -> {
                val sender = peers.connectedDeviceId(current) ?: return
                val messageId = message.messageId ?: return
                finishClipboardSend(messageId, ClipboardSendResult.DISABLED, "Clipboard is turned off on ${displayName(sender)}") {
                    clipboardSends.reject(messageId, from = sender)
                }
            }
            "calls.request" -> receiveCallRequest(current, message)
            // MD-6: files.* is accepted from any connected peer; every transfer is (sender, transferId),
            // never looked up by transferId alone and never via the routed peer.
            "files.accept" -> fileKey(current, message.transferId)?.let { pendingFileAccepts.remove(it)?.complete(true) }
            "files.complete.ack" -> fileKey(current, message.transferId)?.let { pendingFileCompletions.remove(it)?.complete(true) }
            "files.offer" -> peers.connectedDeviceId(current)?.let { sender ->
                if (settings.isEnabled(TelunFeature.FILES, sender)) {
                    receiveFileOffer(current, message, sender)
                } else {
                    current.send(Message(kind = "files.rejected", sessionId = current.id, transferId = message.transferId))
                    sendFeatureState()
                }
            }
            "files.rejected" -> fileKey(current, message.transferId)?.let { key ->
                // Stop the job first, so it cannot overwrite this status with "did not accept".
                cancelledFileTransfers.add(key)
                outgoingFileJobs.remove(key)?.cancel()
                pendingFileAccepts.remove(key)?.complete(false)
                removeFileTransfer(key.rowId, FileTransferText.turnedOff(displayName(key.deviceId)))
            }
            // Once an offer has been accepted, let that transfer finish even if the
            // setting changes. Disabling Files blocks the next offer instead.
            "files.chunk" -> receiveFileChunk(current, message)
            "files.complete" -> receiveFileComplete(current, message)
            "files.cancel" -> receiveFileCancel(current, message.transferId)
            "files.cancel.ack" -> fileKey(current, message.transferId)?.let { removeFileTransfer(it.rowId, "Transfer cancelled") }
            // A Mac receiver's cumulative acknowledgements: this sender keeps no window (files.v1).
            "files.chunk.ack" -> Unit
        }
    }

    /** MD-9: only the target Mac may dismiss or act on this phone's notifications. */
    private fun acceptsNotificationCommandFrom(current: Session): Boolean {
        val accepted = acceptsNotificationCommand(peers.connectedDeviceId(current), notificationTargetId())
        if (!accepted) android.util.Log.i("Telun", "PLUGIN notification command ignored: sender is not the target Mac")
        return accepted
    }



    private fun receiveCallRequest(current: Session, message: Message) {
        val messageId = message.messageId ?: return
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id || !current.acceptMessageId(messageId)) return
        if (!settings.isEnabled(TelunFeature.CALLS, current.remoteDeviceId)) {
            current.send(Message(kind = "calls.rejected", sessionId = current.id, messageId = messageId))
            sendFeatureState()
            return
        }
        val plaintext = openPayload(current, message) ?: return failSession(current, "Invalid call request")
        val request = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
        val number = request?.optString("number")?.let(::normalizedPhoneNumber)
        // Dual SIM (2026-11-24): an active SIM's account, else the phone chooses as before.
        val account = request?.let(PhoneAppsProtocol::subId)?.let(phoneApps::phoneAccount)
        val gate = if (number == null) CallGate.REFUSE else callRequestGate(current.remoteDeviceId)
        if (number == null || gate == CallGate.REFUSE) {
            current.send(Message(kind = "calls.rejected", sessionId = current.id, messageId = messageId))
            return
        }
        val result = remoteCallRequest.execute(number, gate == CallGate.AS_SET && settings.state.value.directCallsEnabled, account)
        current.send(Message(kind = result.wireKind, sessionId = current.id, messageId = messageId))
        diagnostics.record("calls", "request", outcome = result.name.lowercase())
    }

    /** User 2026-11-25: the Mac's Phone window calls over the BLE link too. The same checks as over the
     *  session; the answer carries the request's id (`requestId`), as the link has no envelope. */
    private fun receiveLinkCallRequest(sender: String, plaintext: ByteArray) {
        val request = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
        val requestId = request?.optString("requestId")?.takeIf { it.isNotEmpty() && it.length <= 64 } ?: return
        fun answer(kind: String) {
            val bytes = JSONObject().put("requestId", requestId).toString().toByteArray(Charsets.UTF_8)
            synchronized(bleLock) { blePeripheral }?.sendMessage(sender, kind, bytes)
        }
        val number = request.optString("number").let(::normalizedPhoneNumber) ?: return answer("calls.rejected")
        // The same gate as over the session (CallRequestGate.kt): never decided by the attention Mac.
        val gate = callRequestGate(sender)
        if (gate == CallGate.REFUSE) return answer("calls.rejected")
        val account = PhoneAppsProtocol.subId(request)?.let(phoneApps::phoneAccount)
        val result = remoteCallRequest.execute(number, gate == CallGate.AS_SET && settings.state.value.directCallsEnabled, account)
        answer(result.wireKind)
        diagnostics.record("calls", "request", outcome = result.name.lowercase(), peer = sender)
    }



    /**
     * P5: a media.remote.action that arrived over the authenticated BLE link of [sender] - the same
     * checks as over TCP (target Mac, local grant, size, version, requestId) and the same execution;
     * the ack goes back over that link. An invalid message is ignored (there is no session to fail).
     */
    private fun receiveBleMediaAction(sender: String, plaintext: ByteArray) {
        if (sender !in registry.trustedDeviceIds()) return // forgotten while this message was queued
        peerReachedOverLink(sender)
        if (!acceptsMediaRemoteAction(sender, mediaTargets.target)) {
            diagnostics.record("media", "ble_message_ignored", outcome = "not_target", peer = sender)
            return
        }
        if (!settings.isEnabled(TelunFeature.MEDIA, sender)) return
        val (payload, requestId) = parseMediaRemoteAction(plaintext) ?: return
        // The ack goes to the same Mac: its session if it is back, else the link (PeerDelivery).
        executeMediaRemoteAction(sender, payload, requestId) { ack ->
            send(sender, "media.remote.action.ack", ack, deliveryClass = DeliveryClass.SMALL_CONTROL)
        }
    }

    /** P1 + P5: executes one validated action at most once per (sender, requestId) and acks it via [reply]. */
    private fun executeMediaRemoteAction(sender: String, payload: JSONObject, requestId: String, reply: (ByteArray) -> Unit) {
        // P1: executed at most once per (sender, requestId); a repeat gets the first outcome again.
        val result = mediaActionIdempotency.handle(sender, requestId) { mediaRemote.handleAction(payload, sender) }
        val (accepted, reason) = when (result) {
            is MediaActionIdempotency.Result.Executed -> result.outcome.accepted to result.outcome.reason
            is MediaActionIdempotency.Result.Replayed -> {
                diagnostics.record("media", "action_duplicate", outcome = "replayed", peer = sender)
                result.outcome.accepted to result.outcome.reason
            }
            MediaActionIdempotency.Result.InProgress -> {
                diagnostics.record("media", "action_duplicate", outcome = "in_progress", peer = sender)
                return // the first delivery is still executing; it sends the ack
            }
        }
        android.util.Log.i(
            "${ProductName.DISPLAY}",
            "MEDIA action received action=${payload.optString("action")} accepted=$accepted reason=${reason ?: "-"}" +
                if (result is MediaActionIdempotency.Result.Replayed) " (repeat, not executed)" else "",
        )
        val ackPayload = JSONObject()
            .put("version", 1)
            .put("requestId", requestId)
            .put("accepted", accepted)
            .apply { reason?.let { put("reason", it) } }
        reply(ackPayload.toString().toByteArray(Charsets.UTF_8))
        diagnostics.record("media", "action_received", outcome = "${payload.optString("action")}:${if (accepted) "accepted" else reason}")
    }

    /** Dedicated control-channel dispatch for the video/input channel negotiation family
     * (video.offer/accept/reject/stop, input.offer/accept/reject/stop) - decrypts and hands the
     * plain JSON payload to VideoChannelManager, which owns all negotiation/establishment logic. */
    /**
     * Webcam (ux 2026-11-22), routed Mac only, over the encrypted session. A request never turns the
     * camera on by itself: the phone shows a notification and the user taps Start (Android also
     * allows a camera service to start only from the foreground). Controls act on a running webcam.
     */
    private fun receiveWebcamMessage(inbound: FeatureRouter.Inbound) {
        val payload = inbound.payload
        // Labs: with Webcam off on the phone, a request shows nothing (a running webcam still obeys Stop).
        if (inbound.kind == "webcam.request" && !settings.state.value.webcamEnabled) return
        if (inbound.kind == "webcam.request") {
            if (webcam.isActive.value) { sendWebcamState(); return }
            val declined = webcamDeclinedAt[inbound.sender]
            if (declined != null && System.currentTimeMillis() - declined < WEBCAM_DECLINE_COOLDOWN_MS) { sendWebcamState(); return }
            val peerName = displayName(inbound.sender)
            android.util.Log.i("Telun", "WEBCAM request from ${inbound.sender.take(8)}")
            mutableWebcamRequest.value = WebcamRequest(inbound.sender, peerName, payload.optString("lens").ifEmpty { null }?.take(12),
                                                       payload.optString("quality").ifEmpty { null }?.take(12))
            sendWebcamState()
            return
        }
        when (payload.optString("action")) {
            "stop" -> { if (mutableWebcamRequest.value != null) clearWebcamRequest(declined = true); webcam.stop() }
            "pause" -> webcam.setPaused(true, CameraStreamManager.PauseBy.MAC)
            // The Mac lifts only its own pause, never the user's on the phone or a call's (W2).
            "resume" -> webcam.setPaused(false, CameraStreamManager.PauseBy.MAC)
            "lens" -> webcam.lenses().firstOrNull { it.label == payload.optString("lens") }?.let(webcam::switchTo)
        }
    }

    /** The webcam as the Mac shows it: waiting for the user, on, paused or off, lens, notice. */
    private fun sendWebcamState() {
        val state = when {
            webcam.isActive.value && webcam.paused.value -> "paused"
            webcam.isActive.value -> "on"
            mutableWebcamRequest.value != null -> "waiting"
            else -> "off"
        }
        val payload = JSONObject().put("version", 1).put("state", state)
            .put("lenses", org.json.JSONArray(webcam.lenses().map { it.label }))
        webcam.lens.value?.let { payload.put("lens", it.label) }
        (webcam.notice.value ?: if (state == "off") webcam.takeEndReason() else null)?.let { payload.put("notice", it) }
        sendQuickPayload("webcam.state", payload)
    }

    private fun receiveVideoChannelMessage(inbound: FeatureRouter.Inbound) {
        val payload = inbound.payload
        // REL-29: a release build has no input (KVM) channel, whatever the settings say; this does not rely on isEnabled alone.
        if (!LabsBuild.ENABLED && inbound.kind.startsWith("input.")) {
            if (inbound.kind == "input.offer") {
                val channelId = payload.optString("channelId")
                if (channelId.isNotEmpty()) {
                    sendQuickPayload("input.reject", JSONObject().put("version", 1).put("channelId", channelId).put("reason", "unavailable"))
                }
            }
            return
        }
        // KVM PART 3: unlike video (only Android ever offers), Mac is the initiator of "input.offer"
        // - so unlike video's channel-level available() (connection-only), an incoming input.offer
        // must additionally be gated on the user having explicitly opted in to KVM_INPUT. A rejected
        // offer is answered exactly the way VideoChannelManager itself would (same wire shape), so
        // the channel cleanly settles back to idle on the Mac side too.
        if (inbound.kind == "input.offer" && !settings.isEnabled(TelunFeature.KVM_INPUT, inbound.sender)) {
            val channelId = payload.optString("channelId")
            if (channelId.isNotEmpty()) {
                sendQuickPayload(
                    "input.reject",
                    JSONObject().put("version", 1).put("channelId", channelId).put("reason", "unavailable"),
                )
            }
            return
        }
        videoChannel.receive(inbound.kind, payload)
    }

    // region BLE CONTROL PLANE: messages from a Mac over its authenticated BLE link (no session envelope:
    // the link's AEAD sequence already refuses replay and reordering). Same checks as over TCP.

    private fun receiveBleControlMessage(sender: String, kind: String, plaintext: ByteArray) {
        if (sender !in registry.trustedDeviceIds()) return // forgotten while this message was queued
        peerReachedOverLink(sender)
        when (kind) {
            "notifications.action" -> receiveLinkCallAction(sender, plaintext)
            "notifications.dismiss", "notifications.dismissMany" ->
                receiveLinkNotificationDismiss(sender, plaintext, many = kind == "notifications.dismissMany")
            "clipboard.update", "clipboard.rich" -> receiveLinkClipboard(sender, plaintext, rich = kind == "clipboard.rich")
            "clipboard.ack", "clipboard.rejected" -> {
                val messageId = parseBleClipboard(plaintext)?.first ?: return
                if (kind == "clipboard.ack") {
                    finishClipboardSend(messageId, ClipboardSendResult.DELIVERED, "Delivered to ${displayName(sender)}") {
                        clipboardSends.acknowledge(messageId, from = sender)
                    }
                } else {
                    finishClipboardSend(messageId, ClipboardSendResult.DISABLED, "Clipboard is turned off on ${displayName(sender)}") {
                        clipboardSends.reject(messageId, from = sender)
                    }
                }
            }
            "battery.update" -> receiveLinkBattery(sender, plaintext)
            "phone.request", "sms.send" -> receiveLinkPhoneApps(sender, kind, plaintext)
            "calls.request" -> receiveLinkCallRequest(sender, plaintext)
            "telemetry.update" -> if (!applyTelemetryUpdate(sender, plaintext) { settings.isEnabled(it, sender) && linkCapabilities.has(sender, it.key) }) {
                diagnostics.record("telemetry", "ble_message_ignored", outcome = "invalid", peer = sender)
            }
            "telemetry.subscribe" -> telemetrySubscribed(sender)
            "telemetry.unsubscribe" -> removeTelemetrySubscriber(sender)
            "find.start", "find.stop" -> handleFindCommand(sender, plaintext, start = kind == "find.start", session = null)
            "attention.report" -> receiveAttentionReportOverLink(sender, plaintext)
            "attention.setting" -> receiveAttentionSettingOverLink(sender, plaintext)
            "find.started", "find.stopped" -> {
                if (findAlertId(plaintext) != "active") return
                synchronized(findLock) {
                    find.remoteReported(sender, kind == "find.started")
                    mutableRemoteRinging.value = find.remoteRinging()
                }
            }
            else -> diagnostics.record("transport", "ble_message_ignored", outcome = "no_handler", peer = sender)
        }
    }

    /** Over BLE only a call's own actions (answer / decline / hang up) - never any other notification action. */
    private fun receiveLinkCallAction(sender: String, plaintext: ByteArray) {
        // Identity-only log lines (never the notification's content): which gate refused a BLE call action.
        fun ignored(reason: String) {
            android.util.Log.i("Telun", "PLUGIN call action over BLE ignored reason=$reason peer=${sender.take(8)}")
            diagnostics.record("notification", "ble_message_ignored", outcome = reason, peer = sender)
        }
        if (!settings.isEnabled(TelunFeature.NOTIFICATIONS, sender)) return ignored("not_granted")
        if (!acceptsNotificationCommand(sender, notificationTargetId())) return ignored("not_target") // BCS-2 target rule, as over TCP
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull() ?: return ignored("invalid")
        val notificationId = payload.optString("notificationId")
        val actionToken = payload.optString("actionToken")
        val route = payload.optString("route").takeIf { payload.has("route") }
        if (payload.has("replyText") || !isValidNotificationActionPayload(notificationId, actionToken, null) || !isValidAudioRoute(route)) {
            return ignored("invalid")
        }
        if (!TelunNotificationListenerService.isCallNotification(notificationId)) return ignored("not_a_call")
        val performed = TelunNotificationListenerService.perform(notificationId, actionToken, null, route)
        android.util.Log.i("Telun", "PLUGIN call action over BLE performed=$performed peer=${sender.take(8)}")
        diagnostics.record("notification", "action_requested", outcome = if (performed) "ble" else "ble_not_performed", peer = sender)
    }

    /**
     * D3 (HW 2026-11-17): a dismissal or Clear All from the target Mac over its BLE link - the checks of
     * the `notifications.dismiss` / `notifications.dismissMany` routes (registerNotificationCommandRoutes) without the session envelope.
     */
    private fun receiveLinkNotificationDismiss(sender: String, plaintext: ByteArray, many: Boolean) {
        fun ignored(reason: String) {
            android.util.Log.i("Telun", "PLUGIN notification dismiss over BLE ignored reason=$reason peer=${sender.take(8)}")
            diagnostics.record("notification", "ble_message_ignored", outcome = reason, peer = sender)
        }
        if (!settings.isEnabled(TelunFeature.NOTIFICATIONS, sender)) return ignored("not_granted")
        if (!acceptsNotificationCommand(sender, notificationTargetId())) return ignored("not_target")
        val text = plaintext.toString(Charsets.UTF_8)
        if (many) {
            val ids = parseNotificationDismissManyPayload(text) ?: return ignored("invalid")
            ids.forEach(::releaseAttentionCallLock)
            val outcomes = ids.map(TelunNotificationListenerService::dismissFromMacClearAll)
            android.util.Log.i(
                "${ProductName.DISPLAY}",
                "PLUGIN notification dismissMany over BLE received=${ids.size} " +
                    "dismissed=${outcomes.count { it == MacClearAllDismissOutcome.DISMISSED }}",
            )
            diagnostics.record("notification", "dismiss_many_received", outcome = "ble", peer = sender)
        } else {
            val notificationId = runCatching { JSONObject(text).getString("notificationId") }.getOrNull()
                ?.takeIf { it.isNotBlank() && it.length <= 512 } ?: return ignored("invalid")
            releaseAttentionCallLock(notificationId)
            TelunNotificationListenerService.dismiss(notificationId)
            android.util.Log.i("Telun", "PLUGIN notification dismiss over BLE peer=${sender.take(8)}")
            diagnostics.record("notification", "dismiss_requested", outcome = "ble", peer = sender)
        }
    }

    private fun receiveLinkClipboard(sender: String, plaintext: ByteArray, rich: Boolean) {
        val (messageId, body) = parseBleClipboard(plaintext) ?: return
        val senderAccepted = device(sender)?.let { ClipboardReceiveAction.acceptsSender(it.profile, localProfile) } ?: false
        if (!senderAccepted || !settings.isEnabled(TelunFeature.CLIPBOARD, sender)) {
            send(sender, "clipboard.rejected", ByteArray(0), messageId, DeliveryClass.SMALL_CONTROL)
            return
        }
        // A retry of a message already applied is acknowledged again, never applied twice.
        if (!linkClipboardIds.accept(sender, messageId)) {
            send(sender, "clipboard.ack", ByteArray(0), messageId, DeliveryClass.SMALL_CONTROL)
            return
        }
        val clip = if (rich) {
            val content = RichClipboardContent.decode(body) ?: return
            ClipData.newHtmlText("${ProductName.DISPLAY}", content.text, content.html)
        } else {
            val text = body.toString(Charsets.UTF_8)
            if (text.isEmpty() || !clipboardTextFits(text)) return
            ClipData.newPlainText("${ProductName.DISPLAY}", text)
        }
        appContext.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        mutableClipboardArrivals.update { it + 1 }
        diagnostics.record("clipboard", if (rich) "rich_received" else "text_received", outcome = "ble")
        send(sender, "clipboard.ack", ByteArray(0), messageId, DeliveryClass.SMALL_CONTROL)
        userActedOn(sender, session = null) // a clipboard sent from that Mac is a user action there
    }

    private fun receiveLinkBattery(sender: String, plaintext: ByteArray) {
        if (!settings.isEnabled(TelunFeature.BATTERY, sender)) return
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull() ?: return
        val level = payload.optInt("level", -1)
        if (level !in 0..100 || payload.opt("isCharging") !is Boolean) return
        val battery = RemoteBatteryStatus(level, payload.getBoolean("isCharging"))
        mutableTelemetry.update { DeviceTelemetryStore.update(it, sender) { values -> values.copy(battery = battery) } }
    }

    private fun findAlertId(plaintext: ByteArray): String? =
        runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)).getString("alertId") }.getOrNull()

    // endregion


    private fun receiveClipboard(current: Session, message: Message, rich: Boolean) {
        // MD-5: accepted from any connected peer the clipboard is offered with (direction and its own
        // grant, checked below); the sender is the session it arrived on, never the routed peer.
        // Unauthenticated sessions get no reply at all.
        val senderId = peers.connectedDeviceId(current) ?: return
        if (message.sessionId != current.id) return
        val senderAccepted = device(senderId)?.let { ClipboardReceiveAction.acceptsSender(it.profile, localProfile) } ?: false
        if (!senderAccepted || !settings.isEnabled(TelunFeature.CLIPBOARD, senderId)) {
            current.send(Message(kind = "clipboard.rejected", sessionId = current.id, messageId = message.messageId))
            sendFeatureState()
            return
        }
        val messageId = message.messageId ?: return
        // A retransmission (the sender retried before our ack arrived) is acknowledged again, not
        // applied twice.
        if (ClipboardReceiveAction.forMessage(current.acceptMessageId(messageId)) == ClipboardReceiveAction.ACKNOWLEDGE_AGAIN) {
            current.send(Message(kind = "clipboard.ack", sessionId = current.id, messageId = messageId))
            return
        }
        val plaintext = openPayload(current, message) ?: return failSession(current, "Invalid clipboard message")
        val clip = if (rich) {
            val content = RichClipboardContent.decode(plaintext)
                ?: return failSession(current, "Invalid rich clipboard message")
            ClipData.newHtmlText("${ProductName.DISPLAY}", content.text, content.html)
        } else {
            val text = plaintext.toString(Charsets.UTF_8)
            if (!clipboardTextFits(text)) return failSession(current, "Invalid clipboard message")
            ClipData.newPlainText("${ProductName.DISPLAY}", text)
        }
        appContext.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        mutableClipboardArrivals.update { it + 1 }
        diagnostics.record("clipboard", if (rich) "rich_received" else "text_received")
        android.util.Log.i("Telun", "PLUGIN clipboard received")
        current.send(Message(kind = "clipboard.ack", sessionId = current.id, messageId = messageId))
        userActedOn(senderId, current) // a clipboard sent from that Mac is a user action there
    }


    /** MD-6: the transfer a files.* message refers to - always the authenticated sender's own. */
    private fun fileKey(current: Session, transferId: String?): FileTransferKey? {
        val sender = peers.connectedDeviceId(current) ?: return null
        return FileTransferKey(sender, transferId ?: return null)
    }

    /** Counts a message that failed its checks; a burst of them is a broken or hostile peer (InvalidMessageBudget, as on the Mac). */
    private fun messageDropped(current: Session, reason: String) {
        diagnostics.record("protocol", "message_dropped", reason)
        if (current.invalidMessages.spend()) {
            diagnostics.record("protocol", "message_flood", "session_closed")
            failSession(current, "Too many invalid messages")
        }
    }

    private fun receiveFileOffer(current: Session, message: Message, sender: String) {
        // Per session only: the app-wide state (another device pairing, routing) is irrelevant here.
        if (message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = openPayload(current, message) ?: return messageDropped(current, "files.offer: no payload")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return messageDropped(current, "files.offer: not JSON")
        val transferId = payload.optString("transferId")
        val name = payload.optString("name")
        val mimeType = payload.optString("mimeType", "application/octet-stream")
        val size = payload.optLong("size", -1)
        val hash = payload.optString("sha256")
        if (runCatching { UUID.fromString(transferId) }.isFailure || name.isBlank() || size !in 0..OutgoingFile.MAX_SIZE ||
            runCatching { Base64.decode(hash, Base64.DEFAULT).size == 32 }.getOrDefault(false).not() ||
            incomingFiles.contains(FileTransferKey(sender, transferId))
        ) return messageDropped(current, "files.offer: invalid")
        // A file from a sent folder: its checked path, the top folder renamed once per batch if a
        // folder of that name is already there ("Holiday (2)"), never merged.
        val folderBatch = payload.optString("folderBatch").takeIf { runCatching { UUID.fromString(it) }.isSuccess }
        // User 2026-11-23: a folder stops at the limit in Settings ▸ General (5 GB by default); the
        // files already saved stay, the rest of the batch is cancelled.
        if (folderBatch != null && !folderBatchFits(sender, folderBatch, size, payload.optString("folder"))) {
            current.send(Message(kind = "files.cancel", sessionId = current.id, transferId = transferId))
            return
        }
        val folder = FolderPaths.safe(payload.optString("folder").takeIf { folderBatch != null })?.let { parts ->
            val top = folderRoots.getOrPut("$sender:$folderBatch:${parts[0]}") {
                // Also a name another batch is still filling (its rows are pending, MediaStore hides them).
                FolderPaths.unique(parts[0]) { candidate ->
                    candidate in folderRoots.values || MediaStoreDownload.folderExists(appContext, candidate)
                }
            }
            (listOf(top) + parts.drop(1)).joinToString("/")
        }
        val transfer = runCatching {
            val offer = IncomingFileOffer(transferId, name, mimeType, size, hash, folder, folderBatch)
            IncomingFileTransfer(offer, MediaStoreDownload(appContext, offer.displayName, mimeType, folder))
        }.getOrElse {
            // A local failure ends this offer only: the sender is told at once, the session goes on.
            android.util.Log.w("Telun", "PLUGIN file could not be created in Downloads: ${it.javaClass.simpleName}")
            diagnostics.record("transfer", "receive_failed", "local_error")
            current.send(Message(kind = "files.cancel", sessionId = current.id, transferId = transferId))
            return
        }
        val key = FileTransferKey(sender, transferId)
        incomingFiles.insert(key, transfer)
        val status = FileTransferText.receiving(transfer.displayName, displayName(sender), transfer.progress.status(0, force = true).orEmpty())
        updateFileTransfer(key, transfer.displayName, status, true, outgoing = false)
        current.send(Message(kind = "files.accept", sessionId = current.id, transferId = transferId))
        android.util.Log.i("Telun", "PLUGIN file accepted name=${transfer.displayName} size=$size from=${sender.take(8)}")
    }

    private fun folderBatchFits(sender: String, folderBatch: String, size: Long, folder: String): Boolean {
        val batch = "$sender:$folderBatch"
        if (batch in folderBatchStopped) return false
        val limitGb = settings.state.value.folderLimitGb
        val total = folderBatchBytes.merge(batch, size, Long::plus) ?: size
        if (limitGb <= 0 || total <= limitGb * 1024L * 1024 * 1024) return true
        folderBatchStopped += batch
        val name = FolderPaths.safe(folder)?.firstOrNull() ?: "A folder"
        updateFileTransfer(FileTransferKey(sender, "limit-$folderBatch"), name,
                           FileTransferText.folderLimit(name, displayName(sender), limitGb), false, outgoing = false)
        android.util.Log.i("Telun", "PLUGIN folder stopped at the limit (${limitGb} GB) from=${sender.take(8)}")
        return false
    }

    /** A chunk that does not fit its transfer ends that transfer only: the partial file goes, the sender is told, the session stays. */
    private fun abandonIncoming(current: Session, key: FileTransferKey, transfer: IncomingFileTransfer, reason: String) {
        incomingFiles.remove(key, transfer)
        transfer.cancel()
        cancelledFileTransfers.add(key)
        current.send(Message(kind = "files.cancel", sessionId = current.id, transferId = key.transferId))
        mutableFileTransferStatus.value = "File could not be received"
        removeFileTransfer(key.rowId, "File could not be received")
        messageDropped(current, reason)
    }

    private fun receiveFileChunk(current: Session, message: Message) {
        if (message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val key = fileKey(current, message.transferId) ?: return
        val transferId = key.transferId
        val transfer = incomingFiles[key] ?: run {
            if (key in cancelledFileTransfers) return
            return messageDropped(current, "files.chunk: unknown transfer")
        }
        val chunk = openPayload(current, message) ?: return abandonIncoming(current, key, transfer, "files.chunk: no payload")
        if (!runCatching { transfer.append(chunk, message.sequence ?: -1) }.isSuccess) {
            return abandonIncoming(current, key, transfer, "files.chunk: rejected")
        }
        transfer.progress.status(transfer.receivedSize)?.let {
            updateFileTransfer(key, transfer.displayName, FileTransferText.receiving(transfer.displayName, displayName(key.deviceId), it), true, outgoing = false)
        }
        current.send(
            Message(
                kind = "files.chunk.ack",
                sessionId = current.id,
                transferId = transferId,
                sequence = message.sequence,
            ),
        )
    }

    private fun receiveFileComplete(current: Session, message: Message) {
        val sender = peers.connectedDeviceId(current) ?: return
        if (message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = openPayload(current, message) ?: return messageDropped(current, "files.complete: no payload")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return messageDropped(current, "files.complete: not JSON")
        val transferId = payload.optString("transferId")
        val key = FileTransferKey(sender, transferId)
        val transfer = incomingFiles.remove(key) ?: run {
            if (key in cancelledFileTransfers) return
            return messageDropped(current, "files.complete: unknown transfer")
        }
        val savedUri = runCatching { Uri.parse(transfer.finish(payload.optString("sha256"))) }.getOrNull()
        if (savedUri == null) {
            cancelledFileTransfers.add(key)
            current.send(Message(kind = "files.cancel", sessionId = current.id, transferId = transferId))
            mutableFileTransferStatus.value = "File verification failed"
            removeFileTransfer(key.rowId, "File verification failed")
            return messageDropped(current, "files.complete: verification failed")
        }
        val peerName = displayName(sender)
        updateFileTransfer(key, transfer.displayName, FileTransferText.received(transfer.displayName, peerName), false, outgoing = false, succeeded = true)
        // One batch while the Mac is still sending: large files take longer than the window.
        val continuing = sender in receivingMore
        if (incomingFiles.keys().any { it.deviceId == sender }) receivingMore.add(sender) else receivingMore.remove(sender)
        mutableRecentFiles.update {
            RecentFiles.adding(RecentFile(savedUri.toString(), transfer.displayName, transfer.mimeType, peerName, System.currentTimeMillis(),
                                          batch = transfer.folderBatch.orEmpty(), folder = transfer.folder.orEmpty()),
                               it, continuing)
        }
        // A sent folder arrives as one folder (user 2026-11-22): one notification for it, not one per file.
        val folder = transfer.folder
        if (folder != null && transfer.folderBatch != null) {
            val count = mutableRecentFiles.value.count { it.batch == transfer.folderBatch }
            ReceivedFileNotifier.showFolder(appContext, folder.substringBefore('/'), count, savedUri, transfer.folderBatch, from = peerName)
        } else {
            ReceivedFileNotifier.show(appContext, transfer.displayName, transfer.mimeType, savedUri, from = peerName)
        }
        recentFilesStore.save(mutableRecentFiles.value)
        current.send(Message(kind = "files.complete.ack", sessionId = current.id, transferId = transferId))
        android.util.Log.i("Telun", "PLUGIN file received name=${transfer.displayName} from=${sender.take(8)}")
    }

    private fun receiveFileCancel(current: Session, transferId: String?) {
        val key = fileKey(current, transferId) ?: return
        // Only a transfer that exists is remembered as cancelled (a peer cannot flush the list).
        if (incomingFiles.contains(key) || outgoingFileJobs.contains(key)) cancelledFileTransfers.add(key)
        incomingFiles.remove(key)?.cancel()
        outgoingFileJobs.remove(key)?.cancel()
        pendingFileAccepts.remove(key)?.complete(false)
        pendingFileCompletions.remove(key)?.complete(false)
        removeFileTransfer(key.rowId, FileTransferText.cancelledBy(displayName(key.deviceId)))
        current.send(Message(kind = "files.cancel.ack", sessionId = current.id, transferId = key.transferId))
        android.util.Log.i("Telun", "PLUGIN file cancellation received transfer=${key.transferId.take(8)}")
    }

    // Rows are written from several session threads, IO jobs and the UI: every write is one atomic
    // update of the whole map (MD-6 makes concurrent transfers with several peers the normal case).
    private fun updateFileTransfer(key: FileTransferKey, name: String, status: String, active: Boolean, outgoing: Boolean, succeeded: Boolean = false) {
        // A late progress update of a cancelled/interrupted transfer must not make its row active again.
        if (active && key in cancelledFileTransfers) return
        val id = key.rowId
        val percent = Regex("(\\d{1,3})%").find(status)?.groupValues?.get(1)?.toIntOrNull()?.coerceIn(0, 100)
        val peerName = displayName(key.deviceId)
        val retryable = !active && outgoingFileSources.containsKey(key)
        mutableFileTransfers.update { rows ->
            prunedTransferHistory(rows + (id to FileTransferState(
                id = id,
                name = name,
                status = status,
                active = active,
                progressPercent = percent,
                startedAtMillis = rows[id]?.startedAtMillis ?: System.currentTimeMillis(),
                retryable = retryable,
                deviceId = key.deviceId,
                peerName = peerName,
                outgoing = outgoing,
                succeeded = succeeded,
            )))
        }
        refreshFileTransferSummary(status)
    }

    private fun removeFileTransfer(id: String, status: String) {
        val retryable = FileTransferKey.fromRowId(id)?.let(outgoingFileSources::containsKey) == true
        mutableFileTransfers.update { rows ->
            val previous = rows[id] ?: return@update rows
            prunedTransferHistory(rows + (id to previous.copy(
                status = status,
                active = false,
                progressPercent = null,
                retryable = retryable,
            )))
        }
        refreshFileTransferSummary(status)
    }

    private fun prunedTransferHistory(rows: Map<String, FileTransferState>): Map<String, FileTransferState> {
        val active = rows.values.filter(FileTransferState::active)
        val history = rows.values.filterNot(FileTransferState::active)
            .sortedByDescending(FileTransferState::startedAtMillis)
            .take(MAX_TRANSFER_HISTORY)
        return (active + history).associateBy(FileTransferState::id)
    }

    private fun refreshFileTransferSummary(fallback: String? = null) {
        val activeTransfers = mutableFileTransfers.value.values.filter { it.active }
        mutableFileTransferActive.value = activeTransfers.isNotEmpty()
        mutableFileTransferStatus.value = activeTransfers.firstOrNull()?.status ?: fallback
    }

    /**
     * Everything that follows a session becoming the device's connected one (its TLS registration): status marks cleared, connected, the usual
     * bookkeeping.
     */
    private fun sessionConnected(current: Session, id: String) {
        mutableBlockedDeviceIds.update { it - id }
        updateForgottenThere { clear(id) }
        mutablePeerIdentityLost.update { it - id }
        // R5 / Q-4: a completed connection clears every status mark of this device, also the
        // "still paired there" card (left over when this device was forgotten and paired again).
        mutableStillPairedThere.update { it - id }
        // A-5: a device that is paired again leaves the list, by id (two devices may share a name).
        pairAgain.pairedAgain(id)
        mutableDevicesToPairAgain.value = pairAgain.names()
        peers.markConnected(current)
        registry.recordConnection(id, current.peerName, System.currentTimeMillis())
        reconnectJobs.remove(id)?.cancel()
        // PROD-57: both devices tell their mode on every new session; the later change wins. A session that came although this
        // device is not Automatic ends unless the Mac's newer Automatic arrives first (its user pressed Connect).
        scope.launch(Dispatchers.IO) {
            sendConnectionMode(id, connectionModes.state(id))
            if (!connectionModes.mode(id).usesWiFi) applyConnectionMode(id, RetryTrigger.SESSION_LOST)
        }
        // C-16 (hardware 2026-12-26): the backoff is not reset here but when the session has lived SHORT_SESSION_MILLIS
        // (reconnectAfterLoss); reset at every connect, sessions closed right after they start never let it grow.
        failureMessage = null
        if (peerSleep.woke(id)) diagnostics.record("reconnect", "peer_woke", "session", peer = id)
        diagnostics.record(
            "session", "authenticated", peer = id, attempt = current.shadowAttempt, session = sessionPseudonym(current.id),
            data = mapOf("direction" to if (current.initiatedLocally) "outgoing" else "incoming"),
        )
        recordLink(linkOutages.connected(id))
        retryShadow.attemptAuthenticated(id, current.shadowAttempt, sessionPseudonym(current.id))
        // The feature state was already sent while waiting for the device's.
        // Direct calls (AS_SET) keep their pre-attention rule until their own permission exists:
        // the first Mac to connect, never moved by attention or a reconnect (CallRequestGate.kt).
        if (settings.state.value.directCallDeviceId == null) settings.setDirectCallDevice(id)
        recomputeActivePeer()
        peerLifecycle.sessionStarted(id, current) { peers.connectedSession(id) === current }
    }

    // region QR PAIRING V1 PHASE 2 (docs/QR_PAIRING_V1.md §6.0, §6.4, §6.5; QrPairingInitiator.kt)

    private val mutableQrState = MutableStateFlow<QrPhoneState>(QrPhoneState.Idle)
    internal val qrState: StateFlow<QrPhoneState> = mutableQrState.asStateFlow()
    @Volatile private var qrMode: QrScanMode? = null
    @Volatile private var qrRepairTarget: String? = null
    @Volatile private var qrJob: Job? = null
    @Volatile private var qrSocket: Socket? = null
    @Volatile private var qrReplaceDecision: CompletableDeferred<Boolean>? = null
    private val qrGeneration = java.util.concurrent.atomic.AtomicInteger()
    private val qrScanClaimed = java.util.concurrent.atomic.AtomicBoolean(false)

    init {
        // Heads-up while Telun is in the background and pairing needs the user or finished (§10.3).
        scope.launch { mutableQrState.collect { QrPairingNotifications.update(appContext, it) } }
    }

    /** A Mac pin can be re-paired from this phone (its row's "Re-pair <Mac>", R1). */
    internal fun canRepair(deviceId: String): Boolean = identity != null && registry.device(deviceId) != null

    /**
     * "Scan pairing code" (null) or "Re-pair <Mac>" for a locally chosen pin: the only way a scan and its
     * mode start (R1, R2). Nothing a peer sends calls this.
     */
    internal fun startQrScan(repairDeviceId: String? = null): Boolean {
        cancelQr(QrPhoneState.Idle)
        if (identity == null) {
            mutableQrState.value = QrPhoneState.Failed(QrPhoneOutcome.IDENTITY_UNAVAILABLE)
            return false
        }
        val mode = if (repairDeviceId == null) QrScanMode.New else {
            val pin = registry.device(repairDeviceId) ?: return false
            QrScanMode.Repair(pin.id, pin.name, pin.identityKey)
        }
        qrMode = mode
        qrRepairTarget = repairDeviceId
        qrScanClaimed.set(false)
        mutableQrState.value = QrPhoneState.Scanning((mode as? QrScanMode.Repair)?.storedName)
        diagnostics.record("qr", "scan_started", if (repairDeviceId == null) "new" else "repair")
        return true
    }

    /** "Scan again": the same mode and target as before. */
    internal fun restartQrScan() { startQrScan(qrRepairTarget) }

    /** A string from the in-app camera scanner (the only source, N7). Called for every decoded frame. */
    internal fun onQrScanned(raw: String) {
        val generation = qrGeneration.get()
        val mode = qrMode ?: return
        if (mutableQrState.value !is QrPhoneState.Scanning || !qrScanClaimed.compareAndSet(false, true)) return
        val repairName = (mode as? QrScanMode.Repair)?.storedName
        val payload = when (val result = QrPairingV1.scan(raw)) {
            is QrPairingV1.ScanResult.Code -> result.payload
            QrPairingV1.ScanResult.NotTelun -> return qrRescan(repairName, QrScanHint.NOT_TELUN, generation)
            QrPairingV1.ScanResult.NewerVersion -> return qrRescan(repairName, QrScanHint.NEWER_VERSION, generation)
        }
        val key = identity
        val publicKey = key?.let { runCatching { java.util.Base64.getDecoder().decode(it.publicKey()) }.getOrNull() }
        if (key == null || publicKey == null) return qrFail(QrPhoneOutcome.IDENTITY_UNAVAILABLE, null, generation)
        val initiator = QrPairingInitiator(
            payload, mode, localDeviceId, localDeviceName, publicKey,
            sign = { data -> runCatching { java.util.Base64.getDecoder().decode(key.sign(data)) }.getOrNull() },
            pinned = { id -> registry.pinnedMatchingUuid(id)?.let { QrPinned(it.id, it.name, it.identityKey) } },
        )
        when (val precheck = initiator.precheck()) {
            is QrPairingInitiator.Precheck.AlreadyPaired -> return qrFail(QrPhoneOutcome.ALREADY_PAIRED, precheck.storedName, generation)
            QrPairingInitiator.Precheck.OtherMac -> return qrRescan(repairName, QrScanHint.OTHER_MAC, generation)
            QrPairingInitiator.Precheck.Ok -> Unit
        }
        if (!qrSetState(generation, QrPhoneState.Connecting(repairName))) return
        // Pairing runs only as pair-v1 over TLS (TLS step 5): without the TLS transport there is no pairing.
        qrJob = scope.launch { runTlsQrHandshake(initiator, repairName, generation) }
    }

    /** CONFIRM_REPLACE: "Codes match · replace". */
    internal fun confirmQrReplace() { qrReplaceDecision?.complete(true) }

    /** Cancel / Close / Done: closes the QR connection (no unauthenticated cancel message, L12). */
    internal fun closeQr() = cancelQr(QrPhoneState.Idle)

    private fun cancelQr(next: QrPhoneState) {
        synchronized(qrGeneration) { qrGeneration.incrementAndGet() }
        qrReplaceDecision?.complete(false)
        qrReplaceDecision = null
        qrSocket?.let { runCatching { it.close() } }
        qrSocket = null
        qrJob?.cancel()
        qrJob = null
        qrMode = null
        mutableQrState.value = next
    }

    /** Sets [state] only while the scan [generation] is still the current one (Cancel wins). */
    private fun qrSetState(generation: Int, state: QrPhoneState): Boolean = synchronized(qrGeneration) {
        if (qrGeneration.get() != generation) return false
        mutableQrState.value = state
        true
    }

    private fun qrRescan(repairName: String?, hint: QrScanHint, generation: Int) {
        if (!qrSetState(generation, QrPhoneState.Scanning(repairName, hint))) return
        // Let the same code leave the frame before the next attempt.
        scope.launch {
            delay(QR_RESCAN_DELAY_MILLIS)
            if (qrGeneration.get() == generation) qrScanClaimed.set(false)
        }
    }

    private fun qrFail(outcome: QrPhoneOutcome, macName: String?, generation: Int) {
        if (!qrSetState(generation, QrPhoneState.Failed(outcome, macName))) return
        diagnostics.record("qr", "failed", outcome.name.lowercase())
        qrMode = null
    }

    /**
     * TLS STEP 4: the same scan over TLS (pair-v1, docs/architecture/security/tls13/pairing-tls.md): bind → offerer (check code) → scanner →
     * accept (verified) → pin write → done. No hand-over: once paired, the ordinary TLS control connection is dialled.
     */
    private suspend fun runTlsQrHandshake(initiator: QrPairingInitiator, repairName: String?, generation: Int) {
        val control = tlsControl ?: return qrFail(QrPhoneOutcome.STOPPED, repairName, generation)
        val endpoint = resolveQrEndpoint(initiator.macDeviceId) ?: return qrFail(QrPhoneOutcome.CANT_FIND, repairName, generation)
        // The Mac was found: a failed connect is a network hiccup (weak signal, a Wi-Fi band switch), not a missing Mac.
        // Nothing has been sent yet, so trying again opens a fresh connection and changes nothing else.
        val pairing = dialQrWithRetry(control, endpoint.host, generation) ?: return qrFail(QrPhoneOutcome.CANT_CONNECT, repairName, generation)
        val socket = pairing.socket
        if (qrGeneration.get() != generation) return run { runCatching { socket.close() }; Unit }
        qrSocket = socket
        var macName = repairName
        try {
            val input = socket.inputStream
            val output = socket.outputStream
            fun send(message: PairTls.Message) {
                output.write(PairTls.encode(message))
                output.flush()
            }
            send(initiator.tlsBind(pairing.exporter, pairing.ownLeaf, pairing.peerLeaf))
            var received = false
            var deadline = SystemClock.elapsedRealtime() + QR_STEP_MILLIS
            while (true) {
                if (qrGeneration.get() != generation) return
                val line = readQrLineBytes(input, deadline, SystemClock::elapsedRealtime) { remaining -> socket.soTimeout = remaining }
                    ?: return qrFail(if (received) QrPhoneOutcome.STOPPED else QrPhoneOutcome.NO_REPLY, macName, generation)
                received = true
                val message = PairTls.decode(line) ?: return qrFail(QrPhoneOutcome.STOPPED, macName, generation)
                when (val step = initiator.receiveTls(message)) {
                    null -> Unit
                    is QrPairingInitiator.TlsStep.ShowCode -> {
                        macName = step.macName
                        // PV1-2: a replacement is confirmed here, before pair.scanner: the Mac shows Accept and writes its pin only after it,
                        // so the Mac's wait for pair.done can never run out while this phone still asks.
                        if (step.confirmReplace) {
                            val decision = CompletableDeferred<Boolean>()
                            qrReplaceDecision = decision
                            if (!qrSetState(generation, QrPhoneState.ConfirmReplace(step.checkCode, step.macName, beforeAccept = true))) return
                            val confirmed = withTimeoutOrNull(QR_CONFIRM_MILLIS) { decision.await() } == true
                            qrReplaceDecision = null
                            if (!confirmed) return qrFail(QrPhoneOutcome.CANCELLED, macName, generation)
                        }
                        if (!qrSetState(generation, QrPhoneState.CheckCode(step.checkCode, step.macName, repair = repairName != null))) return
                        send(step.message)
                        deadline = SystemClock.elapsedRealtime() + QR_AWAIT_DONE_MILLIS
                    }
                    is QrPairingInitiator.TlsStep.Write -> {
                        if (qrGeneration.get() != generation) return
                        // The Mac already wrote its pin at Accept; this phone writes only after the verified accept MAC.
                        if (!writeQrPin(step.write)) return qrFail(QrPhoneOutcome.SAVE_FAILED, macName, generation)
                        send(initiator.tlsDone())
                        val pairedMac = step.write.deviceId
                        diagnostics.record("qr", "paired", "tls", peer = pairedMac)
                        qrMode = null
                        mutableQrState.value = QrPhoneState.Paired(step.write.name)
                        // The pair is used over the ordinary TLS control connection (tls.auth with the new pins).
                        control.dial(endpoint.host, step.write.deviceId)
                        return
                    }
                    is QrPairingInitiator.TlsStep.Fail -> return qrFail(
                        when (step.reason) {
                            QrPairingInitiator.Failure.WRONG_MAC -> QrPhoneOutcome.WRONG_MAC
                            QrPairingInitiator.Failure.DECLINED -> QrPhoneOutcome.DECLINED
                            QrPairingInitiator.Failure.EXPIRED -> QrPhoneOutcome.EXPIRED
                            QrPairingInitiator.Failure.BUSY -> QrPhoneOutcome.BUSY
                            QrPairingInitiator.Failure.UNSUPPORTED -> QrPhoneOutcome.NO_REPLY
                            QrPairingInitiator.Failure.REJECTED, QrPairingInitiator.Failure.PROTOCOL -> QrPhoneOutcome.STOPPED
                        },
                        macName, generation,
                    )
                }
            }
        } catch (_: CancellationException) {
            return
        } catch (_: Exception) {
            qrFail(QrPhoneOutcome.STOPPED, macName, generation)
        } finally {
            runCatching { socket.close() }
            if (qrSocket === socket) qrSocket = null
        }
    }

    /** The Mac's endpoint from discovery, by the UUID value of `mid` (RESOLVING, 15 s). */
    private suspend fun dialQrWithRetry(control: TlsControlTransport, host: String, generation: Int): TlsControlTransport.PairingConnection? {
        val started = SystemClock.elapsedRealtime()
        repeat(QR_DIAL_ATTEMPTS) { attempt ->
            if (qrGeneration.get() != generation) return null
            val connection = kotlinx.coroutines.withContext(Dispatchers.IO) { control.dialPairing(host) }
            if (connection != null) return connection
            diagnostics.record("qr", "dial_retry", "attempt_${attempt + 1}")
            if (SystemClock.elapsedRealtime() - started > QR_DIAL_BUDGET_MILLIS) return null
            delay(QR_DIAL_PAUSE_MILLIS)
        }
        return null
    }

    private suspend fun resolveQrEndpoint(macId: String): PeerEndpoint? = withTimeoutOrNull(QR_STEP_MILLIS.toLong()) {
        var found: PeerEndpoint? = null
        while (found == null) {
            found = registry.presence().entries.firstOrNull { QrPairingInitiator.sameUuid(it.key, macId) }?.value?.endpoints?.firstOrNull()
            if (found == null) delay(QR_RESOLVE_POLL_MILLIS)
        }
        found
    }


    /** The phone's compare-and-set pin write under the trust lock (§6.4), then the reset of a replacement (D6). */
    private fun writeQrPin(write: QrPhonePinWrite): Boolean {
        return trust.commitQrPin(write, System.currentTimeMillis(), object : QrPinEffects {
            override fun recorded(result: PinWriteResult) {
                diagnostics.record("qr", "pin_written", result.javaClass.simpleName.lowercase())
            }
            override fun endSessionsOf(deviceId: String) {
                // §7.2 in the same step, before M6: no older session of this Mac continues against the new pin.
                peers.session(deviceId)?.let { endSession(it, Reconnect.NONE) }
                peers.pendingSessions().filter { it.expectedDeviceId?.let { e -> QrPairingInitiator.sameUuid(e, deviceId) } == true }
                    .forEach { endSession(it, Reconnect.NONE) }
                updateForgottenThere { clear(deviceId) }   // paired again: whatever the Mac said before no longer holds
            }
            override fun resetDeviceState(deviceId: String) = this@PairingCoordinator.resetDeviceState(deviceId)
        })
    }

    // endregion

    // region MD-1 routing foundation (see core/messaging/README.md)

    /**
     * Read-only projection of trusted and connected devices for routing and UI. Identity and trust
     * stay in the registry; nothing here can change them.
     */
    internal fun deviceDirectory(): List<DeviceDirectoryEntry> {
        val connectedNames = peers.identifiedSessions().mapNotNull { session ->
            peers.connectedDeviceId(session)?.let { it to session.peerName }
        }.toMap()
        val trusted = registry.trustedDeviceIds().mapNotNull { id ->
            registry.device(id)?.let { DeviceDirectory.TrustedDevice(it.id, it.name, it.platform, it.deviceType) }
        }
        return DeviceDirectory.entries(
            trusted = trusted,
            presence = registry.presence(),
            connectedNames = connectedNames,
            state = peers::state,
            capabilities = peers::capabilities,
            routedDeviceId = activePeerId,
        )
    }

    /** One device of the directory, or null if it is neither trusted nor connected. */
    internal fun device(deviceId: String): DeviceDirectoryEntry? = deviceDirectory().firstOrNull { it.deviceId == deviceId }

    /**
     * Whether [feature] is offered between this device and [deviceId] in the given direction
     * (applicability, the peer's capability, the local per-device grant). Unknown device: not offered.
     */
    internal fun applicability(
        feature: FeatureApplicability.Feature,
        deviceId: String,
        localIsSource: Boolean,
    ): FeatureApplicabilityResult {
        val peer = device(deviceId) ?: return FeatureApplicabilityResult.NOT_APPLICABLE
        return FeatureApplicability.evaluate(feature, localProfile, peer, localIsSource) { key ->
            TelunFeature.entries.firstOrNull { it.key == key }?.let { settings.isEnabled(it, deviceId) } ?: true
        }
    }

    /**
     * UI: whether the card shows [feature] for [deviceId]. BLE CONTROL PLANE: a device reachable only
     * over its BLE link keeps everything it took in its last session - nothing disappears; a feature
     * that needs the session then asks for Wi-Fi ([requireNetwork]).
     */
    internal fun shownOnCard(feature: FeatureApplicability.Feature, deviceId: String): Boolean {
        val peer = device(deviceId) ?: return false
        val entry = if (peer.connection != PeerConnectionState.CONNECTED && transportState(deviceId).linkReady) {
            peer.copy(capabilities = linkCapabilities.of(deviceId))
        } else peer
        return FeatureApplicability.evaluate(feature, localProfile, entry, localIsSource = true) { key ->
            TelunFeature.entries.firstOrNull { it.key == key }?.let { settings.isEnabled(it, deviceId) } ?: true
        } == FeatureApplicabilityResult.OFFERED
    }

    private val mutableWifiRequired = MutableStateFlow<String?>(null)
    /** BLE CONTROL PLANE: the "connect to the same Wi-Fi" notice to show, or null. */
    val wifiRequired: StateFlow<String?> = mutableWifiRequired.asStateFlow()

    fun dismissWifiRequired() {
        mutableWifiRequired.value = null
    }

    /**
     * True when [deviceId] has a session (the feature may go ahead). With only its BLE link up, shows
     * the Wi-Fi notice and returns false - the feature does nothing.
     */
    fun requireNetwork(deviceId: String?): Boolean {
        if (deviceId == null || peers.connectedSession(deviceId) != null) return true
        if (!transportState(deviceId).linkReady) return true // not reachable at all: the feature reports it itself
        mutableWifiRequired.value = wifiRequiredNotice(displayName(deviceId))
        return false
    }

    /** The transport layer's view of one peer's routes: the only input [send] routes on. */
    private fun transportState(to: String): PeerTransportState = PeerTransportState(
        linkReady = synchronized(bleLock) { blePeripheral }?.status()?.links?.containsKey(to) == true,
        sessionSuspect = to in sessionSuspect,
    )

    /** The Mac just reached this phone over its BLE link: a session to it that still exists is suspect. */
    private fun peerReachedOverLink(deviceId: String) {
        if (peerSleep.woke(deviceId)) diagnostics.record("reconnect", "peer_woke", "link", peer = deviceId)
        if (peers.connectedSession(deviceId) != null && sessionSuspect.add(deviceId)) {
            diagnostics.record("transport", "tcp_suspected", outcome = "mac_uses_ble", peer = deviceId)
        }
    }

    /**
     * Addressed messaging: queues an encrypted feature message on exactly this device's connected
     * session (its own outbox), independent of the routed (active) peer. [deliveryClass] declares what
     * the message needs (PeerDelivery): the session when connected, else (P5, enabled media kinds
     * only) the device's BLE link - never both, never another peer. False when neither is available.
     */
    fun send(
        to: String, kind: String, payload: ByteArray, messageId: String = UUID.randomUUID().toString(),
        deliveryClass: DeliveryClass = DeliveryClass.SESSION_ONLY,
    ): Boolean = PeerDelivery.deliver(
        to, kind, deliveryClass, peers,
        transport = transportState(to),
        viaSessionIndependent = { sendOverBle(to, kind, payload, messageId) },
    ) { session ->
        session.outbox.enqueue { featureMessage(session, kind, payload, messageId)?.let(session::send) }
        true
    }

    /**
     * An enabled control message over [to]'s BLE link: a media state that does not fit drops only its
     * artwork (P5); a notification post loses icon and actions and is padded (BLE CONTROL PLANE).
     */
    private fun sendOverBle(to: String, kind: String, payload: ByteArray, messageId: String): Boolean {
        val category = kind.substringBefore('.')
        val plaintext = when {
            kind == "notifications.post" -> bleNotificationPlaintext(payload)
            kind in BLE_CLIPBOARD_KINDS -> bleClipboardPlaintext(messageId, payload)
            else -> bleMediaPlaintext(kind, payload)
        } ?: run {
            diagnostics.record(category, "ble_message_not_sent", outcome = "too_large", peer = to, data = mapOf("kind" to kind))
            return false
        }
        if (kind.startsWith("media.") && plaintext !== payload) diagnostics.record("media", "ble_artwork_omitted", peer = to)
        val deliver = {
            // A delayed (coalesced) state whose session came back meanwhile is not sent over BLE: the
            // session's own resync carries the current state, and a BLE message while the session is
            // up would make the Mac treat that session as not reaching this phone.
            if (peers.connectedSession(to) != null) true
            else synchronized(bleLock) { blePeripheral }?.sendMessage(to, kind, plaintext) == true
        }
        return if (kind == "media.remote.state") bleMediaStates.offer(to, deliver) else deliver()
    }

    private fun emitLocalAuthorizationChanges(state: TelunSettingsState) {
        val (oldGlobal, oldPerDevice) = authorizationSnapshot
        val changed = DeviceAuthorization.changedDevices(
            oldGlobal = oldGlobal,
            newGlobal = state.globalFeatures,
            oldPerDevice = oldPerDevice,
            newPerDevice = state.deviceFeatures,
            devices = registry.trustedDeviceIds() + peers.connectedInOrder().map { it.deviceId },
        )
        authorizationSnapshot = state.globalFeatures to state.deviceFeatures
        peerLifecycle.authorizationChanged(changed)
    }

    // endregion

    /** Sends every connected session its real local feature state; never depends on the active peer. */
    private fun sendFeatureState() {
        // Session isolation: each peer's features.update goes through that session's own outbox, so
        // one peer that stops reading cannot delay any other peer (or the settings collector).
        peers.identifiedSessions().forEach { session -> session.outbox.enqueue { sendFeatureState(session) } }
        // PROD-36: a Mac reachable only over its link hears it there.
        lastLinkDevices.filter { peers.connectedSession(it) == null }.forEach(::sendLinkFeatureState)
    }

    /** This phone's real feature state for [deviceId] (features.update / features.link payload). */
    private fun localFeatureStatePayload(deviceId: String): ByteArray {
        val featureValues = JSONObject()
        PeerFeatureState.payload(deviceId) { feature, id -> settings.isEnabled(feature, id) }
            .forEach { (key, enabled) -> featureValues.put(key, enabled) }
        return JSONObject()
            .put("version", 1)
            .put("features", featureValues)
            .toString()
            .toByteArray()
    }

    /**
     * PROD-36: the feature state over the authenticated BLE link while there is no session. Before
     * this, a link knew only what the last TCP session had said, so a link without one carried
     * nothing ("connect to the same Wi-Fi once") and a setting changed meanwhile never arrived.
     */
    private fun sendLinkFeatureState(deviceId: String) {
        if (peers.connectedSession(deviceId) != null || deviceId !in registry.trustedDeviceIds()) return
        if (synchronized(bleLock) { blePeripheral }?.sendMessage(deviceId, "features.link", localFeatureStatePayload(deviceId)) == true) {
            diagnostics.record("ble", "features_sent", peer = deviceId)
        }
    }

    /** PROD-36: a Mac's feature state over its link; the session's features.update decides while there is one. */
    private fun receiveLinkFeatureState(sender: String, plaintext: ByteArray, linkSession: String) {
        if (sender !in registry.trustedDeviceIds()) return // forgotten while this message was queued
        peerReachedOverLink(sender)
        if (peers.connectedSession(sender) != null || sender !in registry.trustedDeviceIds()) return
        val capabilities = parseLinkFeatureState(plaintext) { featureEnabledByLegacyPeer(it) } ?: run {
            diagnostics.record("ble", "features_ignored", outcome = "invalid", peer = sender)
            return
        }
        val previous = linkCapabilities.of(sender)
        // Security review 2026-11-29 F1/F2 (as L1 on TCP): written only while this is still the current
        // link and no session has started, under the same lock as forget (Forget / QR replacement).
        var recorded = false
        linkCapabilities.recordIf(sender, capabilities) {
            (peers.connectedSession(sender) == null &&
                synchronized(bleLock) { blePeripheral }?.status()?.links?.get(sender)?.session == linkSession).also { recorded = it }
        }
        if (!recorded) {
            diagnostics.record("ble", "features_ignored", outcome = "stale_link", peer = sender)
            return
        }
        diagnostics.record("ble", "features_received", peer = sender)
        if (previous != capabilities) {
            peerLifecycle.authorizationChanged(setOf(sender))
            mutableDeviceDirectoryRevision.update { it + 1 }
            refreshAttention() // PROD-37: a Mac that takes media over its link becomes a candidate now
            refreshState()
        }
    }

    private fun sendFeatureState(current: Session) {
        if (peers.phase(current) != PeerSessionPhase.CONNECTED) return
        val payload = localFeatureStatePayload(current.remoteDeviceId)
        current.send(featureMessage(current, "features.update", payload) ?: return)
    }

    private fun receiveFeatureState(current: Session, message: Message) {
        if (peers.phase(current) != PeerSessionPhase.CONNECTED || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = openPayload(current, message) ?: return failSession(current, "Invalid feature state")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return failSession(current, "Invalid feature state")
        val values = payload.optJSONObject("features") ?: return failSession(current, "Invalid feature state")
        if (payload.optInt("version") != 1) return
        val received = TelunFeature.entries.associateWith { feature ->
            if (!values.has(feature.key)) {
                if (!featureEnabledByLegacyPeer(feature)) return@associateWith false
                return failSession(current, "Invalid feature state")
            }
            if (values.opt(feature.key) !is Boolean) return failSession(current, "Invalid feature state")
            values.getBoolean(feature.key)
        }
        // Core: every session keeps its own real negotiated capabilities. The Mac's protection of a code or password is
        // not a setting, but travels in the same map (absent: an older Mac, no codes or passwords to it).
        val capabilities = received.mapKeys { it.key.key } +
            (ClipboardSensitivity.MAC_CAPABILITY to (values.opt(ClipboardSensitivity.MAC_CAPABILITY) == true))
        val previousCapabilities = peers.capabilities(current.remoteDeviceId)
        peers.setCapabilities(capabilities, current)
        // BLE CONTROL PLANE: only while this session is still registered (an ended one may not persist).
        linkCapabilities.recordIf(current.remoteDeviceId, capabilities) { peers.contains(current) }
        // Features: only the routed session's capabilities drive today's single-peer features.
        if (current === activeSession) applyRemoteFeatures(received)
        if (previousCapabilities != capabilities) peerLifecycle.authorizationChanged(setOf(current.remoteDeviceId))
        // MD-4c: this peer's telemetry follows its own grant; it gets our battery right away.
        val peerId = current.remoteDeviceId
        mutableTelemetry.update { map ->
            DeviceTelemetryStore.prune(map) { id, metric -> id != peerId || received[metric.feature] != false }
        }
        publishBattery(peerId, force = true)
        if (peerId in telemetrySubscribers.deviceIds()) {
            // A re-enabled metric must not wait for the 100 MiB dead-band.
            telemetrySubscribers.resetDeadBand(peerId)
            publishLocalStorage()
            publishLocalMemory()
        }
        // MD-3: Ping/Find state of exactly this device follows its own grant.
        if (received[TelunFeature.PING] == false && pings.deviceEnded(current.remoteDeviceId)) {
            mutablePingStatus.value = "Ping is turned off on ${current.peerName}"
        }
        if (received[TelunFeature.FIND_DEVICE] == false) {
            synchronized(findLock) {
                if (find.deviceEnded(current.remoteDeviceId)) stopPhoneRinging()
                mutableRemoteRinging.value = find.remoteRinging()
            }
        }
        mutableDeviceDirectoryRevision.update { it + 1 }
    }

    /** Mirrors the routed session's capabilities into today's single-peer feature state. */
    private fun applyRemoteFeatures(received: Map<TelunFeature, Boolean>) {
        mutableRemoteFeatures.value = received
        quickActions.policyChanged()
        refreshAttention()
    }



    /**
     * Applies one telemetry.update from [sender] (its session or, BLE CONTROL PLANE, its link) for the
     * metrics [enabled] allows. False when the payload is invalid (the caller decides what that ends).
     */
    private fun applyTelemetryUpdate(sender: String, plaintext: ByteArray, enabled: (TelunFeature) -> Boolean): Boolean {
        fun store(change: (DeviceTelemetry) -> DeviceTelemetry) = mutableTelemetry.update { DeviceTelemetryStore.update(it, sender, change) }
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull() ?: return false
        if (enabled(TelunFeature.STORAGE) &&
            (payload.has("storageUsedBytes") || payload.has("storageTotalBytes"))
        ) {
            val usedBytes = payload.optLong("storageUsedBytes", -1)
            val totalBytes = payload.optLong("storageTotalBytes", -1)
            if (usedBytes < 0 || totalBytes <= 0 || usedBytes > totalBytes) return false
            store { it.copy(storage = RemoteStorageStatus(usedBytes, totalBytes)) }
            android.util.Log.i("Telun", "PLUGIN storage received usedBytes=$usedBytes totalBytes=$totalBytes")
        }
        if (enabled(TelunFeature.MEMORY) &&
            (payload.has("memoryUsedBytes") || payload.has("memoryTotalBytes"))
        ) {
            val usedBytes = payload.optLong("memoryUsedBytes", -1)
            val totalBytes = payload.optLong("memoryTotalBytes", -1)
            if (usedBytes < 0 || totalBytes <= 0 || usedBytes > totalBytes) return false
            store { it.copy(memory = RemoteMemoryStatus(usedBytes, totalBytes)) }
            android.util.Log.i("Telun", "PLUGIN memory received usedBytes=$usedBytes totalBytes=$totalBytes")
        }
        if (enabled(TelunFeature.CPU)) {
            if (payload.has("cpuUnavailable")) {
                store { it.copy(cpu = RemoteCpuStatus.Unavailable) }
                android.util.Log.i("Telun", "PLUGIN cpu received unavailable")
            } else if (payload.has("cpuPercent")) {
                val percent = payload.optInt("cpuPercent", -1)
                if (percent !in 0..100) return false
                store { it.copy(cpu = RemoteCpuStatus.Available(percent)) }
                android.util.Log.i("Telun", "PLUGIN cpu received percent=$percent")
            }
        }
        if (enabled(TelunFeature.TEMPERATURE)) {
            if (payload.has("temperatureUnavailable")) {
                store { it.copy(temperature = RemoteTemperatureStatus.Unavailable) }
                android.util.Log.i("Telun", "PLUGIN temperature received unavailable")
            } else if (payload.has("thermalState")) {
                val state = payload.optString("thermalState", "")
                if (state.isEmpty()) return false
                val celsius = if (payload.has("temperatureCelsius")) payload.optInt("temperatureCelsius", Int.MIN_VALUE) else null
                if (celsius == Int.MIN_VALUE) return false
                store { it.copy(temperature = RemoteTemperatureStatus.Known(state, celsius)) }
                android.util.Log.i("Telun", "PLUGIN temperature received state=$state celsius=$celsius")
            }
        }
        return true
    }

    /**
     * Per-device backoff. `Failed` is still not a dead end: after the delay the failure is cleared
     * and that device is dialled again via discovery (Reliability.kt's reconnectDelayMillis).
     * One device's retries never affect another device.
     */
    /** TLN-0018: set by the app to refresh discovery after a failed dial to a trusted peer. */
    var onDialFailed: (() -> Unit)? = null

    private fun scheduleReconnect(deviceId: String) {
        if (!connectionModes.mode(deviceId).usesWiFi) return // PROD-57: Bluetooth only / Disconnected
        if (peerSleep.isAsleep(deviceId, SystemClock.elapsedRealtime())) return // PROD-63: it dials when it wakes
        val attempt = reconnectAttempts[deviceId] ?: 0
        reconnectAttempts[deviceId] = (attempt + 1).coerceAtMost(30)
        // Jitter is added here (not inside reconnectDelayMillis, which stays a pure, tested
        // function) so two devices racing to reconnect at the same moment don't stay in lockstep
        // and keep colliding on every subsequent retry.
        val delayMillis = reconnectDelayMillis(attempt) + kotlin.random.Random.nextLong(1_000L)
        android.util.Log.i("Telun", "RECONNECT scheduling retry for peer=${deviceId.take(8)} in ${delayMillis}ms (attempt=$attempt)")
        diagnostics.record("reconnect", "scheduled", peer = deviceId, attempts = attempt, data = mapOf("delayMs" to delayMillis))
        val job = scope.launch {
            delay(delayMillis)
            reconnectJobs.remove(deviceId)
            android.util.Log.i("Telun", "RECONNECT attempt $attempt for peer=${deviceId.take(8)}: retrying discovery")
            diagnostics.record("reconnect", "attempt", peer = deviceId, attempts = attempt)
            failureMessage = null
            refreshState()
            connectTrustedPeersIfNeeded(RetryTrigger.BACKOFF)
        }
        reconnectJobs.put(deviceId, job)?.cancel()
    }

    /**
     * MD-6: a peer's session ended - only its transfers end (marked interrupted; outgoing ones can
     * be retried to the same peer). Other peers' transfers continue. Null ends every transfer (pause).
     */
    private fun endFileTransfers(deviceId: String?) {
        fun <V> FileTransferTable<V>.take() = if (deviceId == null) removeAll() else removeAll(deviceId)
        val incoming = incomingFiles.take()
        incoming.forEach { (key, transfer) ->
            cancelledFileTransfers.add(key)
            transfer.cancel()
        }
        val outgoing = outgoingFileJobs.take()
        outgoing.forEach { (key, job) ->
            cancelledFileTransfers.add(key)
            job.cancel()
        }
        pendingFileAccepts.take().forEach { it.second.complete(false) }
        pendingFileCompletions.take().forEach { it.second.complete(false) }
        var anyInterrupted = false
        mutableFileTransfers.update { rows ->
            val interrupted = rows.filterValues { it.active && (deviceId == null || it.deviceId == deviceId) }
            anyInterrupted = interrupted.isNotEmpty()
            rows + recoverInterruptedTransfers(interrupted).mapValues { (rowId, row) ->
                row.copy(retryable = FileTransferKey.fromRowId(rowId)?.let(outgoingFileSources::containsKey) == true)
            }
        }
        if (!anyInterrupted) return
        val status = deviceId?.let { "File transfer with ${displayName(it)} interrupted" } ?: "File transfer interrupted"
        refreshFileTransferSummary(status)
        mutableFileTransferStatus.value = status
        diagnostics.record("transfer", "interrupted", "retry_available")
    }

    private companion object {
        /** How long "Send codes to my Mac" still sends the refused code (code review 2026-12-28). */
        const val TWO_FACTOR_PROMPT_FRESH_MILLIS = 60_000L
        /** HOTSPOT: the (hidden) system broadcast for a tethering change, received by its documented action string. */
        const val TETHER_STATE_CHANGED = "android.net.conn.TETHER_STATE_CHANGED"
        /** C-17: how often the hotspot is looked at while a linked Mac has no session. */
        const val HOTSPOT_RECHECK_MILLIS = 15_000L
        /** Diagnostics: at most one discovery/candidates line per this long. */
        const val CANDIDATE_LOG_INTERVAL_MILLIS = 5_000L
        /** A call lock never outlives this, whatever ended the call (a ringing one, an ongoing one). */
        const val CALL_LOCK_RINGING_MAX_MS = 2 * 60_000L
        const val CALL_LOCK_ONGOING_MAX_MS = 3 * 60 * 60_000L

        fun defaultFeatureState(): Map<TelunFeature, Boolean> = TelunFeature.entries.associateWith(::featureEnabledByLegacyPeer)
        const val MAX_NOTIFICATION_ICON_BASE64_LENGTH = 28 * 1024
        const val HEARTBEAT_INTERVAL_MILLIS = 10_000L
        // QR Pairing v1 timers (§6.5), on socket timeouts and coroutine delays.
        const val QR_STEP_MILLIS = 15_000
        const val QR_AWAIT_DONE_MILLIS = 130_000
        const val QR_CONFIRM_MILLIS = 120_000L
        const val QR_RESCAN_DELAY_MILLIS = 1_500L
        const val QR_RESOLVE_POLL_MILLIS = 250L
        /** The connect to a Mac that was found is tried up to this many times, within this budget, with a short pause. */
        const val QR_DIAL_ATTEMPTS = 3
        const val QR_DIAL_BUDGET_MILLIS = 20_000L
        const val QR_DIAL_PAUSE_MILLIS = 700L
        private const val WEBCAM_REQUEST_TTL_MS = 120_000L
        private const val WEBCAM_DECLINE_COOLDOWN_MS = 30_000L
        private const val KEY_IDENTITY_CREATED = "identity.keyCreated"
        const val TELEMETRY_SAMPLING_INTERVAL_MILLIS = 3_000L
        /** BLE CONTROL PLANE: over the BLE link alone telemetry goes every 5th tick (15 s). */
        const val TELEMETRY_LINK_EVERY_TICKS = 5L
        const val STORAGE_CHANGE_THRESHOLD_BYTES = 100L * 1024 * 1024
        const val MEMORY_CHANGE_THRESHOLD_BYTES = 100L * 1024 * 1024
    }

    /**
     * The session's lines travel over an authenticated TLS session [tls] (the registry's use gate sits in `tls.send` and in the receiver), and [input] is
     * fed from it for the read loop and the heartbeat. [socket] is then the TLS socket underneath, kept for the
     * remote address only: nothing is read from or written to it directly.
     */
    private class Session(private val socket: Socket, val outbox: SessionWriter, val tls: TlsSession) {
        /** Security review S3: texts this session already sent, by clientId, for its whole life (a
         *  replay hours later on the same key sends nothing); bounded, gone with the session. */
        val sentClientIds = PhoneAppsSentIds(ttlMillis = Long.MAX_VALUE / 4, max = 2_048, now = android.os.SystemClock::elapsedRealtime)
        // Used by VideoChannelManager to dial the dedicated video/input socket to the same peer
        // this control session is already talking to - no separate discovery/addressing needed.
        val remoteHost: String? = socket.inetAddress?.hostAddress
        /** C-08: this phone's address of the session, to tell whether a lost network carried it. */
        val localAddress: java.net.InetAddress? = socket.localAddress
        private val tlsInput = TlsLineInput(HEARTBEAT_INTERVAL_MILLIS)
        val input = BufferedInputStream(tlsInput)

        init { tls.setReceiver { bytes, _ -> tlsInput.offer(bytes) } }

        /** The registry ended the TLS session: the read loop sees the end of the stream. */
        fun tlsEnded() { tlsInput.finish() }
        var id = ""
        var peerName = "Device"
        var remoteDeviceId = ""
        var remoteIdentityKey: String? = null
        var initiatedLocally = false
        /** Closed on purpose for a reason the UI shows elsewhere (blocked, not paired there, no identity). */
        @Volatile var closedWithExplanation = false
        @Volatile var lastReceivedAtMillis = SystemClock.elapsedRealtime()
        /** Diagnostics: when this side last wrote a line; with [lastReceivedAtMillis] it says who went quiet first. */
        @Volatile var lastSentAtMillis = SystemClock.elapsedRealtime()
        @Volatile var heartbeatSupported = false
        /** CONNECTIVITY DIAGNOSTICS V1: why this session ended, set where the cause is known. */
        @Volatile var closeReason: LinkReason? = null
        /** R3a shadow policy: the first post-authentication message was seen / the pinned key differed. */
        @Volatile var shadowActiveReported = false
        @Volatile var shadowIdentityMismatch = false
        /** R3a attempt journal: the outgoing attempt that opened this session (null for inbound). */
        @Volatile var shadowAttempt: Int? = null
        /** The device an outgoing dial targets (discovery hint) until the peer identifies itself. */
        var expectedDeviceId: String? = null
        val createdAtMillis = SystemClock.elapsedRealtime()
        var unconsumedFeatureMessages = 0
        val invalidMessages = InvalidMessageBudget()
        private val seenMessageIds = LinkedHashSet<String>()

        fun deviceIdForLog(): String = remoteDeviceId.ifEmpty { expectedDeviceId ?: "unknown" }.take(8)

        /** TLS-30: this phone is forgetting the Mac; only `trust.forgotten` goes out, and nothing received is handled. */
        @Volatile var revoking = false

        fun send(message: Message): Boolean = (!revoking || message.kind == "trust.forgotten") && sendLine(message)

        @Synchronized private fun sendLine(message: Message): Boolean =
            tls.send((message.encode() + "\n").toByteArray(Charsets.UTF_8)).also { if (it) lastSentAtMillis = SystemClock.elapsedRealtime() }

        fun close() {
            tls.close()
            tlsInput.finish()
        }

        val quickSequence = QuickRequestSequence()

        @Synchronized fun acceptMessageId(id: String): Boolean {
            if (!seenMessageIds.add(id)) return false
            while (seenMessageIds.size > 256) seenMessageIds.remove(seenMessageIds.first())
            return true
        }
    }
}

/**
 * S-2: finishing the Forgets that began and were not verified complete runs under the trust lock, like a user's Forget. Without it this could complete (and remove) the ledger entry
 * a user's Forget has just begun for the same device, and a crash after that would leave the device trusted although Forget was pressed. Extracted so a JVM test can drive it.
 */
internal fun resumePendingForgets(trust: TrustTransactions, deviceForget: DeviceForget): Map<String, DeviceForget.Result> =
    trust.underLock { deviceForget.resumePending() }
