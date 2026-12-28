package dev.telun.android

import android.Manifest
import android.app.NotificationManager
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import android.text.format.Formatter
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.ui.platform.LocalContext
import android.app.Activity
import android.widget.Toast
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.launch
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.ListItem
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.telun.core.discovery.DiscoveredPeer
import dev.telun.core.discovery.NsdDiscoveryService
import java.io.File

private enum class PermissionPrompt {
    TelunNotifications,
    NotificationForwarding,
    DirectCalls,
    PhotoSync,
}

private data class SharedContent(
    val text: String? = null,
    val files: List<Uri> = emptyList(),
    /** Direct Share: the Mac the user tapped in the share sheet's top row (sent without asking). */
    val directDeviceId: String? = null,
)

class MainActivity : ComponentActivity() {
    private lateinit var discovery: NsdDiscoveryService
    private lateinit var pairing: PairingCoordinator
    private lateinit var telunSettings: TelunSettings
    private var notificationAccessEnabled by mutableStateOf(false)
    private var appNotificationsEnabled by mutableStateOf(false)
    private var mediaPermissionGranted by mutableStateOf(false)
    private var kvmAccessibilityEnabled by mutableStateOf(false)
    private var backgroundUnrestricted by mutableStateOf(true)
    /** D2: the BLE transport runs but "Nearby devices" is not granted (BLE cannot start). */
    private var nearbyDevicesMissing by mutableStateOf(false)
    private var nearbyDevicesAsked = false
    private var sharedContent by mutableStateOf<SharedContent?>(null)
    private var showOnboarding by mutableStateOf(false)
    private var showBackgroundExplainer by mutableStateOf(false)
    private var setupStep by mutableStateOf(SetupStep.WELCOME)
    private var showSecurityInfo by mutableStateOf(false)
    private val notificationPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        refreshPermissionState()
    }
    private var phoneAppsAsking by mutableStateOf<String?>(null)
    private var phoneAppsPermissionFor: String? = null
    private val phoneAppsPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        val mac = phoneAppsPermissionFor ?: return@registerForActivityResult
        phoneAppsPermissionFor = null
        if (PhoneAppsData(this).hasPermissions()) pairing.allowPhoneApps(mac) else pairing.declinePhoneApps(mac, permissionRefused = true)
    }
    private val callPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        telunSettings.setDirectCallsEnabled(hasCallIntegrationPermissions())
        TelunNotificationListenerService.callPermissionsChanged()
    }
    private val nearbyDevicesLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        nearbyDevicesAsked = true
        refreshPermissionState() // a grant starts BLE right away (PairingCoordinator.blePermissionsChanged)
    }
    private val mediaPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        refreshPermissionState()
        if (mediaPermissionGranted) {
            telunSettings.setGlobal(TelunFeature.PHOTO_SYNC, true)
            (application as TelunApplication).photoSync.requestScan()
        } else {
            explainMediaPermissionDenied()
        }
    }
    /** The setup guide only asks for the access; it does not switch Photo sync on (that stays the user's choice). */
    private val setupPhotosLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { refreshPermissionState() }
    /** The camera ring takes files dropped from the Gallery; those are MediaStore items Telun may read only with the photo and video permission. */
    private val ringMediaPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        refreshPermissionState()
        if (!mediaPermissionGranted) {
            telunSettings.setCameraRingEnabled(false)   // a ring that cannot read what is dropped on it must not say it is on
            explainMediaPermissionDenied()
        }
    }
    private val screenCaptureLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val data = result.data
        if (result.resultCode == RESULT_OK && data != null) {
            startForegroundService(
                Intent(this, ScreenCaptureService::class.java)
                    .putExtra(ScreenCaptureService.EXTRA_RESULT_CODE, result.resultCode)
                    .putExtra(ScreenCaptureService.EXTRA_DATA, data),
            )
        }
    }
    private val overlayPermissionLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        if (Settings.canDrawOverlays(this)) telunSettings.setPocketModeEnabled(true)
    }
    private val notificationPolicyAccessLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        if (getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted) {
            telunSettings.setGlobal(TelunFeature.REMOTE_SCREEN_SHARE, true)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val telun = application as TelunApplication
        if (!telun.isPrimaryUser) {
            setContent { TelunTheme { UnsupportedProfile() } }
            return
        }
        // TLN-0037: opening the app (from the launcher, a tile or a share) never turns Telun back on; it shows that Telun is off.
        if (!telun.isTelunEnabled) {
            val sharing = intent.toSharedContent() != null
            setContent {
                TelunTheme {
                    TelunOff(sharing = sharing) {
                        telun.enableTelun()
                        recreate() // the same intent: a share goes on
                    }
                }
            }
            return
        }
        showOnboarding = !getSharedPreferences("telun_onboarding", MODE_PRIVATE)
            .getBoolean("completed", false)
        pairing = telun.pairing
        discovery = telun.discovery
        telunSettings = telun.settings
        sharedContent = intent.toSharedContent()
        handleRemoteStartIfRequested(intent)
        lifecycleScope.launch {
            repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.STARTED) {
                pairing.phoneAppsRequests.pending.collect { showPendingPhoneAppsRequest() }
            }
        }
        startForegroundService(Intent(this, TelunConnectionService::class.java))
        setContent {
            TelunTheme {
                TelunApp(
                    discovery = discovery,
                    pairing = pairing,
                    settings = telun.settings,
                    onDeviceNameChanged = telun::updateDeviceName,
                    appNotificationsEnabled = appNotificationsEnabled,
                    notificationAccessEnabled = notificationAccessEnabled,
                    backgroundUnrestricted = backgroundUnrestricted,
                    showBackgroundExplainer = showBackgroundExplainer,
                    onAllowBackground = { showBackgroundExplainer = true },
                    onBackgroundExplainerResult = { allow ->
                        showBackgroundExplainer = false
                        if (allow) BackgroundRunning.request(this)
                    },
                    nearbyDevicesMissing = nearbyDevicesMissing,
                    onAllowNearbyDevices = ::requestNearbyDevices,
                    onTurnOff = {
                        startService(Intent(this, TelunConnectionService::class.java).setAction(TelunConnectionService.ACTION_TURN_OFF))
                        finishAndRemoveTask()
                    },
                    onRequestAppNotifications = ::requestAppNotifications,
                    onOpenAppNotificationSettings = ::openAppNotificationSettings,
                    onOpenNotificationAccessSettings = {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    },
                    onRequestDirectCalls = ::requestDirectCalls,
                    onRequestPhoneApps = ::requestPhoneApps,
                    onPhoneAppsRevoke = pairing::revokePhoneApps,
                    phoneAppsPending = pairing.phoneAppsRequests.pending.collectAsState().value,
                    phoneAppsAskingFrom = phoneAppsAsking,
                    phoneAppsAskingName = phoneAppsAsking?.let { id -> pairing.trustedDevices.value.firstOrNull { it.id == id }?.let { "${it.name} (${id.take(4)})" } },
                    onPhoneAppsAnswer = { allow ->
                        val id = phoneAppsAsking
                        phoneAppsAsking = null
                        if (id != null) { if (allow) requestPhoneApps(id) else pairing.declinePhoneApps(id, permissionRefused = false) }
                    },
                    mediaPermissionGranted = mediaPermissionGranted,
                    onRequestPhotoSync = ::requestPhotoSync,
                    onRequestScreenShare = ::requestScreenShare,
                    onStopScreenShare = ::stopScreenShare,
                    onEnterPocketMode = ::enterPocketMode,
                    onRequestPocketMode = ::requestPocketMode,
                    onRequestRemoteScreenShare = ::requestRemoteScreenShare,
                    onRequestKvmInput = ::requestKvmInput,
                    onRequestCameraRing = ::setCameraRing,
                    onOpenKvmAccessibilitySettings = ::openKvmAccessibilitySettings,
                    kvmAccessibilityEnabled = kvmAccessibilityEnabled,
                    onExportDiagnostics = ::exportDiagnostics,
                    onShareDebugLog = if (DebugLogRecorder.isDebugBuild(this)) ::shareDebugLog else null,
                    sharedContent = sharedContent,
                    onSharedContentHandled = ::clearSharedContent,
                    setupStep = setupStep,
                    onSetupStep = { setupStep = it },
                    onSetupPrimary = ::setupPrimary,
                    onOpenSetup = { setupStep = SetupStep.WELCOME; showOnboarding = true },
                    showSecurityInfo = showSecurityInfo,
                    onSecurityInfo = { showSecurityInfo = it },
                    securityLevel = pairing.identitySecurityLevel(),
                    showOnboarding = showOnboarding,
                    onOnboardingComplete = {
                        getSharedPreferences("telun_onboarding", MODE_PRIVATE)
                            .edit().putBoolean("completed", true).apply()
                        showOnboarding = false
                    },
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        QrPairingNotifications.appVisible = true
        refreshPermissionState()
    }

    override fun onPause() {
        QrPairingNotifications.appVisible = false
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (!(application as TelunApplication).isTelunEnabled) return recreate() // TLN-0037: the off screen, with this intent kept
        sharedContent = intent.toSharedContent()
        handleRemoteStartIfRequested(intent)
    }

    /** Advanced Screen Continuity - Remote Start, Case B: the notification's "Start" action carries
     *  this extra. Tapping it IS the minimum legitimate user interaction the spec requires - it
     *  directly (and only) triggers the exact same unmodified requestScreenShare() a manual tap on
     *  the in-app Start button would, so Android's own mandatory MediaProjection consent dialog
     *  still requires its own separate tap right afterwards. Nothing here bypasses that. */
    private fun handleRemoteStartIfRequested(intent: Intent) {
        if (!intent.getBooleanExtra(EXTRA_REMOTE_START, false)) return
        intent.removeExtra(EXTRA_REMOTE_START)
        if (::pairing.isInitialized) pairing.clearRemoteScreenShareRequest()
        requestScreenShare()
    }

    private fun Intent.toSharedContent(): SharedContent? {
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null

        val streams = when (action) {
            Intent.ACTION_SEND_MULTIPLE -> streamUris()
            else -> listOfNotNull(streamUri())
        }.distinct()
        val sharedText = getCharSequenceExtra(Intent.EXTRA_TEXT)
            ?.toString()
            ?.takeIf { it.isNotBlank() && streams.isEmpty() }
        val direct = DirectShareTargets.deviceId(getStringExtra(Intent.EXTRA_SHORTCUT_ID))
        return SharedContent(text = sharedText, files = streams, directDeviceId = direct)
            .takeIf { it.text != null || it.files.isNotEmpty() }
    }

    @Suppress("DEPRECATION")
    private fun Intent.streamUri(): Uri? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else getParcelableExtra(Intent.EXTRA_STREAM)

    @Suppress("DEPRECATION")
    private fun Intent.streamUris(): List<Uri> =
        if (Build.VERSION.SDK_INT >= 33) {
            getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        } else {
            getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        }

    /** A Mac asked to use Phone & Messages: the dialog opens at once while Telun is open (the notification is only for when it is not). */
    private fun showPendingPhoneAppsRequest() {
        if (!::pairing.isInitialized || phoneAppsAsking != null) return
        val trusted = pairing.trustedDevices.value.map { it.id }.toSet()
        phoneAppsAsking = pairing.phoneAppsRequests.pending.value.keys.firstOrNull { it in trusted && pairing.phoneAppsRequests.isPending(it) }
    }

    /** The wizard's primary button on a permission step: ask the system; the wizard follows the live status. */
    private fun setupPrimary(step: SetupStep, again: Boolean) {
        when (step) {
            SetupStep.NOTIFICATIONS -> if (again) openAppNotificationSettings() else requestAppNotifications()
            SetupStep.BLUETOOTH -> { telunSettings.setBleTransportEnabled(true); requestNearbyDevices() }
            SetupStep.PAIR -> pairing.startQrScan()
            SetupStep.PHONE_APPS -> pairing.trustedDevices.value.singleOrNull()?.let { requestPhoneApps(it.id) }
            SetupStep.CALLS -> if (again) openAppSettings() else { telunSettings.setGlobal(TelunFeature.CALLS, true); requestDirectCalls() }
            SetupStep.BACKGROUND -> BackgroundRunning.request(this)
            SetupStep.PHOTOS -> if (again) openAppSettings() else setupPhotosLauncher.launch(MEDIA_SYNC_PERMISSIONS)
            SetupStep.NOTIFICATION_FORWARDING -> startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
            SetupStep.CAMERA_RING -> { telunSettings.setCameraRingEnabled(true); openKvmAccessibilitySettings() }
            SetupStep.CLIPBOARD_CODES, SetupStep.WELCOME, SetupStep.DONE -> Unit
        }
    }

    private fun refreshPermissionState() {
        appNotificationsEnabled = getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        notificationAccessEnabled = NotificationAccess.isEnabled(this)
        mediaPermissionGranted = hasMediaIntegrationPermissions()
        kvmAccessibilityEnabled = TelunAccessibilityService.isEnabled(this)
        backgroundUnrestricted = BackgroundRunning.isUnrestricted(this)
        showPendingPhoneAppsRequest()
        if (::pairing.isInitialized) {
            pairing.blePermissionsChanged()
            nearbyDevicesMissing = pairing.bleNeedsNearbyDevices()
        }
        // Ask once, after the first Mac is paired: without the exemption Samsung's Freecess may
        // freeze Telun in the background whenever its foreground service is not running.
        // Background running is asked in the setup wizard (and by its Settings card); no surprise dialog here.
        if (
            ::telunSettings.isInitialized && telunSettings.state.value.directCallsEnabled &&
            !hasCallIntegrationPermissions()
        ) {
            telunSettings.setDirectCallsEnabled(false)
            TelunNotificationListenerService.callPermissionsChanged()
        }
        if (
            ::telunSettings.isInitialized &&
            telunSettings.state.value.globalFeatures[TelunFeature.PHOTO_SYNC] != false &&
            !mediaPermissionGranted
        ) {
            telunSettings.setGlobal(TelunFeature.PHOTO_SYNC, false)
        }
    }

    private fun clearSharedContent() {
        sharedContent = null
        // Prevent a handled share intent from being replayed after configuration changes.
        setIntent(Intent(this, MainActivity::class.java))
    }

    /** D2: ask for "Nearby devices"; once Android stops showing the dialog, open the app's settings. */
    private fun requestNearbyDevices() {
        val dialogBlocked = nearbyDevicesAsked && BLE_RUNTIME_PERMISSIONS.none { shouldShowRequestPermissionRationale(it) }
        if (dialogBlocked) {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
        } else {
            nearbyDevicesLauncher.launch(BLE_RUNTIME_PERMISSIONS.toTypedArray())
        }
    }


    private fun requestAppNotifications() {
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            openAppNotificationSettings()
        }
    }

    /** Labs: Phone & Messages on the Mac turns on only with contacts, call log and SMS granted. */
    private fun requestPhoneApps(macId: String) {
        if (PhoneAppsData(this).hasPermissions()) pairing.allowPhoneApps(macId)
        else {
            phoneAppsPermissionFor = macId
            phoneAppsPermissionLauncher.launch(PhoneAppsData.PERMISSIONS)
        }
    }

    private fun requestDirectCalls() {
        if (hasCallIntegrationPermissions()) {
            telunSettings.setDirectCallsEnabled(true)
            TelunNotificationListenerService.callPermissionsChanged()
        } else {
            callPermissionLauncher.launch(CALL_INTEGRATION_PERMISSIONS)
        }
    }

    private fun requestScreenShare() {
        if (!LabsBuild.ENABLED) return   // REL-29: no screen share in a release build
        val manager = getSystemService(MediaProjectionManager::class.java)
        screenCaptureLauncher.launch(manager.createScreenCaptureIntent())
    }

    private fun stopScreenShare() {
        if (!LabsBuild.ENABLED) return
        startService(Intent(this, ScreenCaptureService::class.java).setAction(ScreenCaptureService.ACTION_STOP))
    }

    private fun enterPocketMode() {
        (application as TelunApplication).pocketGuard.engage()
    }

    /** Remote Start's notification is otherwise silenced by the user's own Do Not Disturb setting
     *  (confirmed on a real device) - "Do Not Disturb access" is the standard, legitimate mechanism
     *  alarms/calls use to ring through DND, requested only the first time the user opts in here. */
    private fun requestRemoteScreenShare(enabled: Boolean) {
        if (!enabled) {
            telunSettings.setGlobal(TelunFeature.REMOTE_SCREEN_SHARE, false)
            return
        }
        if (getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted) {
            telunSettings.setGlobal(TelunFeature.REMOTE_SCREEN_SHARE, true)
        } else {
            notificationPolicyAccessLauncher.launch(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))
        }
    }

    /** Pocket Mode's touch guard needs SYSTEM_ALERT_WINDOW - a standard "special app access"
     *  permission granted via Settings, requested only the first time the user opts in. */
    private fun requestPocketMode(enabled: Boolean) {
        if (!enabled) {
            telunSettings.setPocketModeEnabled(false)
            return
        }
        if (Settings.canDrawOverlays(this)) {
            telunSettings.setPocketModeEnabled(true)
        } else {
            overlayPermissionLauncher.launch(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }
    }

    /** KVM Input (Part 3 POC) needs no special permission at the Telun layer itself - this only
     *  toggles whether Android will accept an "input.offer" from a paired Mac at all (see
     *  PairingCoordinator.receiveVideoChannelMessage). Actual gesture injection additionally requires
     *  TelunAccessibilityService to be enabled under Settings > Accessibility, a separate,
     *  independent, revocable consent step this only links out to - Android has no API for an app to
     *  request that enablement directly, unlike overlay/notification-policy access. */
    private fun requestKvmInput(enabled: Boolean) {
        telunSettings.setGlobal(TelunFeature.KVM_INPUT, enabled)
    }

    private fun openKvmAccessibilitySettings() {
        startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
    }

    private fun requestPhotoSync() {
        if (hasMediaIntegrationPermissions()) {
            telunSettings.setGlobal(TelunFeature.PHOTO_SYNC, true)
            (application as TelunApplication).photoSync.requestScan()
        } else {
            mediaPermissionLauncher.launch(MEDIA_SYNC_PERMISSIONS)
        }
    }

    /** Photo sync and the camera ring need all photos and videos ("Select photos" is not enough). When the system will not ask again (denied twice, or only
     *  some photos chosen), say what is missing and open the app's own permission page; a silent switch that does not turn on looks broken. */
    private fun explainMediaPermissionDenied() {
        // "Select photos" on Android 14+ grants only READ_MEDIA_VISUAL_USER_SELECTED; the system then asks no more, so go straight to the settings.
        val partialGrant = Build.VERSION.SDK_INT >= 34 &&
            checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED
        val opensSettings = partialGrant || MEDIA_SYNC_PERMISSIONS.none { shouldShowRequestPermissionRationale(it) }
        android.widget.Toast.makeText(
            this,
            if (opensSettings) "${ProductName.DISPLAY} needs access to all photos and videos. Allow it under Permissions ▸ Photos and videos."
            else "${ProductName.DISPLAY} needs access to all photos and videos.",
            android.widget.Toast.LENGTH_LONG,
        ).show()
        if (opensSettings) startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
    }

    /** Turning the ring on asks for the photo and video permission once, so a drop from the Gallery can be read (no Photo sync is switched on by it). */
    private fun setCameraRing(enabled: Boolean) {
        telunSettings.setCameraRingEnabled(enabled)
        if (enabled && !hasMediaIntegrationPermissions()) ringMediaPermissionLauncher.launch(MEDIA_SYNC_PERMISSIONS)
    }

    private fun hasMediaIntegrationPermissions(): Boolean =
        MEDIA_SYNC_PERMISSIONS.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private fun hasCallIntegrationPermissions(): Boolean =
        CALL_INTEGRATION_PERMISSIONS.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private fun openAppSettings() {
        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
    }

    private fun openAppNotificationSettings() {
        startActivity(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName),
        )
    }

    /** Debug builds only (TLN-0013/0014): the app's own log, to send from a phone adb can't reach. */
    private fun shareDebugLog() {
        Thread({
            val file = DebugLogRecorder.exportFile(this)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                if (file == null) {
                    android.widget.Toast.makeText(this, "No debug log yet", android.widget.Toast.LENGTH_LONG).show()
                    return@runOnUiThread
                }
                val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                startActivity(Intent.createChooser(
                    Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_SUBJECT, "${ProductName.DISPLAY} debug log")
                        putExtra(Intent.EXTRA_STREAM, uri)
                        clipData = ClipData.newUri(contentResolver, "${ProductName.DISPLAY} debug log", uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    },
                    "Share ${ProductName.DISPLAY} debug log",
                ))
            }
        }, "telun-debug-log-share").start()
    }

    private fun exportDiagnostics() {
        // PERSISTENT DIAGNOSTICS V1: the report includes the on-disk history, so it is built off
        // the main thread; only the share sheet runs on it.
        Thread({
            val reportFile = runCatching {
                val report = pairing.diagnosticsReport()
                val diagnosticsDirectory = File(cacheDir, "diagnostics")
                check(diagnosticsDirectory.exists() || diagnosticsDirectory.mkdirs())
                File(diagnosticsDirectory, "${ProductName.DISPLAY}-Diagnostics.json").apply { writeText(report, Charsets.UTF_8) }
            }.getOrNull()
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                if (reportFile == null) {
                    android.widget.Toast.makeText(this, "Could not create diagnostics file", android.widget.Toast.LENGTH_LONG).show()
                    return@runOnUiThread
                }
                val reportUri = FileProvider.getUriForFile(
                    this,
                    "$packageName.fileprovider",
                    reportFile,
                )
                startActivity(Intent.createChooser(
                    Intent(Intent.ACTION_SEND).apply {
                        type = "application/json"
                        putExtra(Intent.EXTRA_SUBJECT, "${ProductName.DISPLAY} diagnostics")
                        putExtra(Intent.EXTRA_STREAM, reportUri)
                        clipData = ClipData.newUri(contentResolver, "${ProductName.DISPLAY} diagnostics", reportUri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    },
                    "Export ${ProductName.DISPLAY} diagnostics",
                ))
            }
        }, "telun-diagnostics-export").start()
    }

    companion object {
        const val EXTRA_REMOTE_START = "dev.telun.android.REMOTE_START"
    }
}

@Composable
private fun TelunTheme(content: @Composable () -> Unit) = InkTheme(content)

@Composable
private fun UnsupportedProfile() = Surface(Modifier.fillMaxSize()) {
    Column(Modifier.padding(28.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("${ProductName.DISPLAY}", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
        Text("Already active in the main phone profile", style = MaterialTheme.typography.titleLarge)
        Text("Open ${ProductName.DISPLAY} from the main profile to avoid showing this phone twice.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** TLN-0037: what the app shows while Telun is turned off; Turn on is the only way back (opening the app is not). */
@Composable
private fun TelunOff(sharing: Boolean, onTurnOn: () -> Unit) = Surface(Modifier.fillMaxSize()) {
    Column(Modifier.padding(28.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("${ProductName.DISPLAY} is off", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold,
             modifier = Modifier.semantics { heading() })
        Text("Your Macs can't reach this phone. Nothing is shared and ${ProductName.DISPLAY} isn't running in the background. Your pairings are kept.",
             color = MaterialTheme.colorScheme.onSurfaceVariant)
        Button(onClick = onTurnOn, modifier = Modifier.fillMaxWidth()) { Text("Turn on ${ProductName.DISPLAY}") }
        if (sharing) Text("Turn on ${ProductName.DISPLAY} to send this to your Mac.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
@OptIn(ExperimentalMaterial3Api::class)
private fun TelunApp(
    discovery: NsdDiscoveryService,
    pairing: PairingCoordinator,
    settings: TelunSettings,
    onDeviceNameChanged: (String) -> Unit,
    appNotificationsEnabled: Boolean,
    notificationAccessEnabled: Boolean,
    backgroundUnrestricted: Boolean,
    showBackgroundExplainer: Boolean,
    onAllowBackground: () -> Unit,
    onBackgroundExplainerResult: (allow: Boolean) -> Unit,
    nearbyDevicesMissing: Boolean,
    onAllowNearbyDevices: () -> Unit,
    onTurnOff: () -> Unit,
    onRequestAppNotifications: () -> Unit,
    onOpenAppNotificationSettings: () -> Unit,
    onOpenNotificationAccessSettings: () -> Unit,
    onRequestDirectCalls: () -> Unit,
    onRequestPhoneApps: (String) -> Unit,
    onPhoneAppsRevoke: (String) -> Unit,
    phoneAppsPending: Map<String, Long>,
    phoneAppsAskingFrom: String?,
    phoneAppsAskingName: String?,
    onPhoneAppsAnswer: (allow: Boolean) -> Unit,
    mediaPermissionGranted: Boolean,
    onRequestPhotoSync: () -> Unit,
    onRequestScreenShare: () -> Unit,
    onStopScreenShare: () -> Unit,
    onEnterPocketMode: () -> Unit,
    onRequestPocketMode: (Boolean) -> Unit,
    onRequestRemoteScreenShare: (Boolean) -> Unit,
    onRequestKvmInput: (Boolean) -> Unit,
    onRequestCameraRing: (Boolean) -> Unit,
    onOpenKvmAccessibilitySettings: () -> Unit,
    kvmAccessibilityEnabled: Boolean,
    onExportDiagnostics: () -> Unit,
    onShareDebugLog: (() -> Unit)? = null,
    sharedContent: SharedContent?,
    onSharedContentHandled: () -> Unit,
    setupStep: SetupStep,
    onSetupStep: (SetupStep) -> Unit,
    onSetupPrimary: (SetupStep, Boolean) -> Unit,
    onOpenSetup: () -> Unit,
    showSecurityInfo: Boolean,
    onSecurityInfo: (Boolean) -> Unit,
    securityLevel: IdentitySecurityLevel?,
    showOnboarding: Boolean,
    onOnboardingComplete: () -> Unit,
) {
    // Phase 2 state model: what the dashboard shows, projected from the core (docs/ui-state-model.md).
    val appStateStore = remember(pairing, discovery, settings) { AppStateStore(pairing, discovery, settings) }
    val appState by appStateStore.states.collectAsStateWithLifecycle(initialValue = remember(appStateStore) { appStateStore.current() })
    val actions: AppActions = remember(pairing) { PairingActions(pairing) }
    val features = remember(pairing) { pairing.featureSurfaces }
    // MD-4: every connected device, and the user's selection (UI state only, never routing).
    val deviceItems = appState.devices.map { it.item }
    var selectedDeviceId by rememberSaveable { mutableStateOf<String?>(null) }
    val selection = DeviceList.reconcile(selectedDeviceId, deviceItems)
    LaunchedEffect(selection) { selectedDeviceId = selection }
    val settingsState by settings.state.collectAsStateWithLifecycle()
    val qrState by pairing.qrState.collectAsStateWithLifecycle()
    var permissionPrompt by remember { mutableStateOf<PermissionPrompt?>(null) }
    var showingSettings by remember { mutableStateOf(false) }
    // Reskin: Settings is a list of sections; each section (and a device) opens its own screen.
    var settingsPage by rememberSaveable { mutableStateOf<String?>(null) }
    val settingsBack = {
        val page = settingsPage
        when {
            page == null -> showingSettings = false
            page.startsWith("device:") -> settingsPage = SettingsPage.DEVICES
            page == SettingsPage.APPS -> settingsPage = SettingsPage.FEATURES
            else -> settingsPage = null
        }
    }

    // Battery-conscious: telemetry (storage/memory/CPU) is only sampled/sent while this screen is
    // actually visible - opening the app subscribes, backgrounding it unsubscribes immediately.
    // MD-4c: the subscription is for the selected peer only, and follows the selection.
    LifecycleStartEffect(selection) {
        actions.screenShows(selection)
        onStopOrDispose { actions.screenShows(null) }
    }

    val snackbar = remember { androidx.compose.material3.SnackbarHostState() }
    val messages = rememberCoroutineScope()
    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        snackbarHost = { androidx.compose.material3.SnackbarHost(snackbar) },
        topBar = {
            // Reskin §5.2: the product name with the status dot and words; Settings is its own screen
            // with a back arrow (system Back too).
            val connectedCount = appState.devices.count { it.item.isConnected }
            val (headerDot, headerWords) = DeviceBand.status(
                connected = connectedCount,
                attention = appState.identityLost || appState.devices.any { !it.item.isConnected && it.item.needsAttention },
                connecting = appState.pairingFlow is PairingFlow.Connecting,
            )
            TopAppBar(
                navigationIcon = {
                    if (showingSettings) {
                        TextButton(onClick = settingsBack, modifier = Modifier.semantics { contentDescription = "Back" }) {
                            Text("‹", style = MaterialTheme.typography.headlineSmall)
                        }
                    }
                },
                title = {
                    if (showingSettings) {
                        Text(SettingsPage.title(settingsPage, appState.pairedDevices), fontWeight = FontWeight.SemiBold, maxLines = 1)
                    } else {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(ProductName.DISPLAY, fontWeight = FontWeight.Bold)
                            Spacer(Modifier.width(4.dp))
                            InkStatusDot(headerDot)
                            Text(headerWords, style = MaterialTheme.typography.labelLarge, color = Ink.muted)
                        }
                    }
                },
                actions = {
                    if (!showingSettings) TextButton(onClick = { settingsPage = null; showingSettings = true }) { Text("Settings") }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
            )
        },
    ) { padding ->
      androidx.compose.runtime.CompositionLocalProvider(
          LocalMessages provides { text: String -> messages.launch { snackbar.showSnackbar(text) } },
      ) {
        if (qrState !is QrPhoneState.Idle) {
            // QR Pairing v1: the scanner and its states replace the screen until Cancel / Done.
            androidx.activity.compose.BackHandler { actions.closeQr() }
            QrPairingScreen(pairing, qrState, Modifier.padding(padding))
        } else if (showingSettings) {
            androidx.activity.compose.BackHandler { settingsBack() }
            SettingsScreen(
                page = settingsPage,
                onNavigate = { settingsPage = it },
                deviceStatus = { id -> appState.device(id)?.let(DeviceBand::statusLine) ?: "Not connected" },
                state = settingsState,
                pairedDevices = appState.pairedDevices,
                phoneAlerts = appState.phoneAlerts,
                onAttentionAuto = actions::setAttentionAuto,
                onSendAlertsHere = { deviceId ->
                    if (!actions.chooseAttentionMac(deviceId)) {
                        messages.launch { snackbar.showSnackbar("Can't switch now. That Mac is asleep, disconnected or on a call.") }
                    }
                },
                onDeviceNameChanged = onDeviceNameChanged,
                onGlobalFeatureChanged = { feature, enabled ->
                    if (feature == TelunFeature.PHOTO_SYNC && enabled && !mediaPermissionGranted) {
                        permissionPrompt = PermissionPrompt.PhotoSync
                    } else if (feature == TelunFeature.REMOTE_SCREEN_SHARE) {
                        onRequestRemoteScreenShare(enabled)
                    } else if (feature == TelunFeature.KVM_INPUT) {
                        onRequestKvmInput(enabled)
                    } else {
                        settings.setGlobal(feature, enabled)
                        if (feature == TelunFeature.FIND_DEVICE && !enabled) actions.stopFinding(null)
                        if (feature == TelunFeature.CALLS && !enabled) {
                            settings.setDirectCallsEnabled(false)
                            TelunNotificationListenerService.callPermissionsChanged()
                        }
                        // HW 2026-12-27: Calls on without its call controls left the Mac with no Answer: ask for them at once.
                        if (feature == TelunFeature.CALLS && enabled && !settings.state.value.directCallsEnabled) {
                            permissionPrompt = PermissionPrompt.DirectCalls
                        }
                    }
                },
                onDeviceFeatureChanged = { deviceId, feature, enabled ->
                    settings.setForDevice(deviceId, feature, enabled)
                    if (feature == TelunFeature.FIND_DEVICE && !enabled) actions.stopFinding(deviceId)
                },
                onNotificationApplicationChanged = { packageName, enabled ->
                    settings.setNotificationApplicationEnabled(packageName, enabled)
                    TelunNotificationListenerService.filterChanged(packageName, enabled)
                },
                onDirectCallsChanged = { enabled ->
                    if (enabled) permissionPrompt = PermissionPrompt.DirectCalls
                    else {
                        settings.setDirectCallsEnabled(false)
                        TelunNotificationListenerService.callPermissionsChanged()
                    }
                },
                onSyncExistingLibraryChanged = settings::setSyncExistingLibraryEnabled,
                onPocketModeChanged = onRequestPocketMode,
                onAutoPocketDetectionChanged = settings::setAutoPocketDetectionEnabled,
                onRefuseSensitiveClipboardChanged = settings::setRefuseSensitiveClipboard,
                onAllowTwoFactorCodesChanged = settings::setAllowTwoFactorCodes,
                onOpenDocumentsInGoogleAppsChanged = settings::setOpenDocumentsInGoogleApps,
                onFilesAppChanged = settings::setFilesApp,
                onFolderLimitChanged = settings::setFolderLimitGb,
                onCameraRingChanged = onRequestCameraRing,
                onWebcamChanged = settings::setWebcamEnabled,
                phoneAppsPending = phoneAppsPending,
                onPhoneAppsMacChanged = { id, on -> if (on) onRequestPhoneApps(id) else onPhoneAppsRevoke(id) },
                onOpenKvmAccessibilitySettings = onOpenKvmAccessibilitySettings,
                kvmAccessibilityEnabled = kvmAccessibilityEnabled,
                onForget = actions::forget,
                onRepair = { actions.scanPairingCode(repair = it) },
                onScanPairingCode = { actions.scanPairingCode() },
                onExportDiagnostics = onExportDiagnostics,
                onShareDebugLog = onShareDebugLog,
                appNotificationsEnabled = appNotificationsEnabled,
                notificationAccessEnabled = notificationAccessEnabled,
                notificationsFeatureOn = settingsState.globalFeatures[TelunFeature.NOTIFICATIONS] != false,
                onAppNotifications = {
                    if (appNotificationsEnabled) onOpenAppNotificationSettings()
                    else permissionPrompt = PermissionPrompt.TelunNotifications
                },
                onOpenSetup = onOpenSetup,
                onOpenSecurityInfo = { onSecurityInfo(true) },
                onNotificationForwarding = {
                    if (notificationAccessEnabled) onOpenNotificationAccessSettings()
                    else permissionPrompt = PermissionPrompt.NotificationForwarding
                },
                onTurnOff = onTurnOff,
                modifier = Modifier.padding(padding),
            )
        } else {
            DeviceScreen(
                appState = appState,
                deviceItems = deviceItems,
                selectedDeviceId = selection,
                onSelectDevice = { selectedDeviceId = if (selection == it) null else it },
                // Changes the legacy routed peer only; the selection is untouched.
                onUseForFeatures = { settings.setLegacyFeaturesDevice(it) },
                enabledFeatures = TelunFeature.entries.associateWith { feature ->
                    settings.isEnabled(feature, appState.sessionDeviceId) && feature !in appState.sessionRemoteOff
                },
                actions = actions,
                features = features,
                appNotificationsEnabled = appNotificationsEnabled,
                notificationAccessEnabled = notificationAccessEnabled,
                backgroundUnrestricted = backgroundUnrestricted,
                onAllowBackground = onAllowBackground,
                nearbyDevicesMissing = nearbyDevicesMissing,
                onAllowNearbyDevices = onAllowNearbyDevices,
                onAppNotifications = {
                    if (appNotificationsEnabled) onOpenAppNotificationSettings()
                    else permissionPrompt = PermissionPrompt.TelunNotifications
                },
                onNotificationForwarding = {
                    if (notificationAccessEnabled) onOpenNotificationAccessSettings()
                    else permissionPrompt = PermissionPrompt.NotificationForwarding
                },
                onTurnOff = onTurnOff,
                onRequestScreenShare = onRequestScreenShare,
                onStopScreenShare = onStopScreenShare,
                pocketModeSettingEnabled = settingsState.pocketModeEnabled,
                onEnterPocketMode = onEnterPocketMode,
                modifier = Modifier.padding(padding),
            )
        }
      }
    }

    if (phoneAppsAskingFrom != null) {
        val mac = phoneAppsAskingName ?: "A Mac"
        AlertDialog(
            onDismissRequest = { onPhoneAppsAnswer(false) },
            title = { Text("$mac wants to use Phone & Messages") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("If you allow it, $mac can see this phone's contacts, recent calls and texts, and send texts through it.")
                    Text("Android will ask for access to contacts, the call log and texts. You can turn it off any time under Settings \u2192 Phone & Messages.")
                }
            },
            confirmButton = { Button(onClick = { onPhoneAppsAnswer(true) }) { Text("Allow") } },
            dismissButton = { TextButton(onClick = { onPhoneAppsAnswer(false) }) { Text("Not now") } },
        )
    }

    if (showBackgroundExplainer) {
        AlertDialog(
            onDismissRequest = { onBackgroundExplainerResult(false) },
            title = { Text("Keep ${ProductName.DISPLAY} connected in the background?") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("${ProductName.DISPLAY} stays connected to your Mac in the background, so notifications, the clipboard, files and calls arrive right away.")
                    Text("Android can pause apps it thinks are idle; Samsung's \"Sleeping apps\" does it most. Without this permission the connection may drop or arrive late, and ${ProductName.DISPLAY} may not work reliably when the screen is off.")
                    Text("If you allow it, ${ProductName.DISPLAY} is not limited by battery optimisation. That can use a little more battery. You can change it any time in Settings \u2192 Apps \u2192 ${ProductName.DISPLAY} \u2192 Battery.")
                    Text("It is your decision: ${ProductName.DISPLAY} also works without it, just less reliably.")
                }
            },
            confirmButton = { Button(onClick = { onBackgroundExplainerResult(true) }) { Text("Allow") } },
            dismissButton = { TextButton(onClick = { onBackgroundExplainerResult(false) }) { Text("Not now") } },
        )
    }

    // First-run setup (and "Setup guide" in Settings): one screen per permission. It steps aside while the QR scanner is open.
    val setupQr by pairing.qrState.collectAsStateWithLifecycle()
    val setupPaired by pairing.trustedDevices.collectAsStateWithLifecycle()
    if (showOnboarding && setupQr is QrPhoneState.Idle) {
        SetupWizard(
            step = setupStep,
            status = SetupStatus(
                notifications = appNotificationsEnabled,
                bluetooth = settingsState.bleTransportEnabled && !nearbyDevicesMissing,
                paired = setupPaired.isNotEmpty(),
                background = backgroundUnrestricted,
                forwarding = notificationAccessEnabled,
                phoneApps = settingsState.phoneAppsEnabled,
                calls = settingsState.directCallsEnabled,
                photos = mediaPermissionGranted,
                cameraRingOffered = true,
                cameraRing = settingsState.cameraRingEnabled && kvmAccessibilityEnabled,
                pairedCount = setupPaired.size,
                onlyMacName = setupPaired.singleOrNull()?.name,
                twoFactorCodesChosen = settingsState.twoFactorCodesChosen,
                codesMacTooOld = setupPaired.singleOrNull()?.let { pairing.macProtectsSensitiveClipboard(it.id) == false } ?: false,
            ),
            onPrimary = onSetupPrimary,
            onStep = onSetupStep,
            onFinish = onOnboardingComplete,
            onSecurityInfo = { onSecurityInfo(true) },
            onTwoFactorCodes = settings::setAllowTwoFactorCodes,
        )
    }
    if (showSecurityInfo) SecurityInfoScreen(securityLevel) { onSecurityInfo(false) }

    // ux 2026-12-28: a 2FA code was refused and the setup guide never asked (an existing user): ask once, here.
    val codesPrompt by pairing.twoFactorCodesPrompt.collectAsStateWithLifecycle()
    var codesProtection by remember { mutableStateOf(false) }
    if (codesPrompt != null && !showOnboarding) {
        AlertDialog(
            onDismissRequest = { pairing.answerTwoFactorCodesPrompt(false) }, // no answer counts as "keep", and is not asked again
            title = { Text(SetupSteps.copy(SetupStep.CLIPBOARD_CODES, SetupStatus(false, false, true, false, false)).title) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(SetupSteps.copy(SetupStep.CLIPBOARD_CODES, SetupStatus(false, false, true, false, false)).body)
                    TextButton(onClick = { codesProtection = true }) { Text(ClipboardProtectionCopy.LINK) }
                }
            },
            confirmButton = { TextButton(onClick = { pairing.answerTwoFactorCodesPrompt(true) }) { Text("Send codes to my Mac") } },
            dismissButton = { TextButton(onClick = { pairing.answerTwoFactorCodesPrompt(false) }) { Text("Keep codes on this phone") } },
        )
        if (codesProtection) ClipboardProtectionDialog { codesProtection = false }
    }

    // BLE CONTROL PLANE: a feature that needs the network was used while only Bluetooth is up.
    appState.notices.wifiRequired?.let { notice ->
        AlertDialog(
            onDismissRequest = actions::dismissWifiRequired,
            title = { Text("Connected over Bluetooth") },
            text = { Text(notice) },
            confirmButton = { TextButton(onClick = actions::dismissWifiRequired) { Text("OK") } },
        )
    }
    when (val state = appState.pairingFlow) {
        is PairingFlow.Failed -> AlertDialog(
            onDismissRequest = actions::dismissFailure,
            title = { Text("Couldn’t connect") },
            text = { Text(state.message) },
            confirmButton = { Button(onClick = actions::dismissFailure) { Text("OK") } },
        )
        else -> Unit
    }

    // A Mac asked to turn automatic switching off (R-SET1): only this phone's user may allow it; never during a call.
    appState.phoneAlerts?.requests?.firstOrNull()?.let { macId ->
        // The name is the one the Mac gave when it paired: shortened, with the start of its ID, so a look-alike name is no proof (security review S-6).
        val name = (appState.knownDeviceNames[macId] ?: "A Mac").take(40) + " (${macId.take(4)})"
        AlertDialog(
            onDismissRequest = { actions.answerAttentionRequest(macId, false) },
            title = { Text("Turn off automatic switching?") },
            text = { Text("$name asked to stop moving phone alerts between Macs.") },
            confirmButton = { Button(onClick = { actions.answerAttentionRequest(macId, true) }) { Text("Turn off") } },
            dismissButton = { TextButton(onClick = { actions.answerAttentionRequest(macId, false) }) { Text("Keep") } },
        )
    }

    permissionPrompt?.let { prompt ->
        val isForwarding = prompt == PermissionPrompt.NotificationForwarding
        val isDirectCalls = prompt == PermissionPrompt.DirectCalls
        val isPhotoSync = prompt == PermissionPrompt.PhotoSync
        AlertDialog(
            onDismissRequest = { permissionPrompt = null },
            title = {
                Text(
                    when {
                        isForwarding -> "Forward Android notifications?"
                        isDirectCalls -> "Allow call status and controls?"
                        isPhotoSync -> "Allow photo & video sync?"
                        else -> "Allow ${ProductName.DISPLAY} notifications?"
                    },
                )
            },
            text = {
                Text(
                    when {
                        isForwarding -> "This optional access lets ${ProductName.DISPLAY} read notification titles and text and send them only to your paired Mac over the encrypted local connection."
                        isDirectCalls -> "These optional Phone permissions let an authenticated paired Mac start calls, distinguish ringing from active calls, and answer, decline, or hang up. ${ProductName.DISPLAY} does not read contacts or call history."
                        isPhotoSync -> "This optional access lets ${ProductName.DISPLAY} automatically send new photos and videos to your paired Mac over the encrypted local connection. ${ProductName.DISPLAY} does not read any other files."
                        else -> "${ProductName.DISPLAY} uses notifications to keep the connection visible and show file transfers, received files, and Find Device. It does not use notifications for advertising."
                    },
                )
            },
            confirmButton = {
                Button(onClick = {
                    permissionPrompt = null
                    when {
                        isForwarding -> onOpenNotificationAccessSettings()
                        isDirectCalls -> onRequestDirectCalls()
                        isPhotoSync -> onRequestPhotoSync()
                        else -> onRequestAppNotifications()
                    }
                }) { Text("Continue") }
            },
            dismissButton = { TextButton(onClick = { permissionPrompt = null }) { Text("Not now") } },
        )
    }

    sharedContent?.let { content ->
        // MD-6: the recipient is explicit. The selected peer is preselected when it can receive
        // this content, a single eligible peer is chosen automatically; never a routed fallback.
        val recipients = if (content.files.isNotEmpty()) appState.fileTargets else appState.textTargets
        // Direct Share: the Mac was chosen in the share sheet; send at once and step back to the
        // app the user shared from. If it can't receive now, the dialog below explains and offers others.
        val direct = content.directDeviceId?.takeIf { id -> recipients.any { it.deviceId == id } }
        if (direct != null) {
            val context = LocalContext.current
            LaunchedEffect(content) {
                content.text?.let { actions.sendText(direct, it) }
                content.files.forEach { actions.sendFile(direct, it) }
                val name = recipients.first { it.deviceId == direct }.name
                DirectShareTargets.reportUsed(context, direct)
                Toast.makeText(context, "Sending to $name", Toast.LENGTH_SHORT).show()
                onSharedContentHandled()
                (context as? Activity)?.moveTaskToBack(true)
            }
            return@let
        }
        // ux 2026-11-21: files shared to a Mac that is away wait for it and go when it's back.
        val away = content.directDeviceId?.takeIf { content.files.isNotEmpty() && content.text == null }
            ?.let { id -> appState.devices.firstOrNull { it.id == id && !it.item.isConnected } }
        if (away != null) {
            val context = LocalContext.current
            LaunchedEffect(content) {
                content.files.forEach { actions.sendFile(away.id, it) }
                DirectShareTargets.reportUsed(context, away.id)
                Toast.makeText(context, FileTransferText.queued(away.item.name), Toast.LENGTH_LONG).show()
                onSharedContentHandled()
                (context as? Activity)?.moveTaskToBack(true)
            }
            return@let
        }
        var recipient by remember(content) { mutableStateOf(FileTransferTarget.initial(selection, recipients.map { it.deviceId })) }
        val chosen = recipient?.takeIf { id -> recipients.any { it.deviceId == id } }
        val summary = when {
            content.files.size == 1 -> "Send the selected file?"
            content.files.isNotEmpty() -> "Send ${content.files.size} selected files?"
            else -> "Send the shared text?"
        }
        AlertDialog(
            onDismissRequest = onSharedContentHandled,
            title = { Text("Share with ${ProductName.DISPLAY}") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(summary)
                    if (recipients.isEmpty()) {
                        Text(
                            "No connected device can receive this right now.",
                            color = MaterialTheme.colorScheme.error,
                        )
                    } else {
                        Text("Send to", style = MaterialTheme.typography.labelLarge)
                        recipients.forEach { device ->
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .selectable(
                                        selected = chosen == device.deviceId,
                                        onClick = { recipient = device.deviceId },
                                        role = Role.RadioButton,
                                    ),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                RadioButton(selected = chosen == device.deviceId, onClick = null)
                                Text(device.name, Modifier.padding(start = 8.dp))
                            }
                        }
                    }
                }
            },
            confirmButton = {
                Button(
                    enabled = chosen != null,
                    onClick = {
                        // The recipient is captured now; later selection/routing changes do not move it.
                        val target = chosen ?: return@Button
                        content.text?.let { actions.sendText(target, it) }
                        content.files.forEach { actions.sendFile(target, it) }
                        onSharedContentHandled()
                    },
                ) { Text("Send") }
            },
            dismissButton = {
                Row {
                    // MD-7: the link goes to the recipient chosen above, never another Mac.
                    if (content.files.isEmpty() && content.text?.let(::validatedWebLink) != null && chosen != null &&
                        chosen in appState.webHandoffTargets) {
                        TextButton(onClick = {
                            features.quickActions.sendLink(chosen, content.text.orEmpty())
                            onSharedContentHandled()
                        }) { Text("Send as link") }
                    }
                    TextButton(onClick = onSharedContentHandled) { Text("Cancel") }
                }
            },
        )
    }
}

/** The Settings screens: the same sections, names and order as on the Mac. */
internal object SettingsPage {
    const val GENERAL = "general"
    const val DEVICES = "devices"
    const val FEATURES = "features"
    const val APPS = "apps"
    const val PRIVACY = "privacy"
    const val LABS = "labs"

    fun device(id: String) = "device:$id"

    fun title(page: String?, devices: List<PairedDevice>): String = when {
        page == null -> "Settings"
        page.startsWith("device:") -> devices.firstOrNull { it.id == page.removePrefix("device:") }?.name ?: "Device"
        page == GENERAL -> "General"
        page == DEVICES -> "Devices"
        page == FEATURES -> "Features"
        page == APPS -> "Notification apps"
        page == PRIVACY -> "Privacy"
        page == LABS -> "Labs"
        else -> "Settings"
    }
}

/** One line under a feature's switch: what it does, in plain words (the Mac says the same). */
internal val TelunFeature.settingsSubtitle: String
    get() = when (this) {
        TelunFeature.CLIPBOARD -> "Send and receive copied text."
        TelunFeature.FILES -> "Send and receive files."
        TelunFeature.NOTIFICATIONS -> "Show this phone's notifications on your Mac."
        TelunFeature.BATTERY -> "Show a device's battery level."
        TelunFeature.FIND_DEVICE -> "Ring a lost device, and let it ring this phone."
        TelunFeature.PING -> "Play a short alert on a device."
        TelunFeature.LINKS -> "Open a link from one device on the other."
        TelunFeature.MEDIA -> "Control your Mac's music from this phone."
        TelunFeature.CALLS -> "See calls on your Mac, answer them and place them."
        TelunFeature.PHOTO_SYNC -> "Copy new photos and videos from this phone to your Mac."
        TelunFeature.REMOTE_SCREEN_SHARE -> "Let a trusted Mac start showing this phone's screen."
        TelunFeature.KVM_INPUT -> "Let a trusted Mac move the pointer and tap on this phone."
        TelunFeature.STORAGE -> "Show how much storage a device has free."
        TelunFeature.MEMORY -> "Show how much memory a device uses."
        TelunFeature.CPU -> "Show how busy a device's processor is."
        TelunFeature.TEMPERATURE -> "Show whether a device is running hot."
    }

private val LABS_FEATURES = setOf(TelunFeature.REMOTE_SCREEN_SHARE, TelunFeature.KVM_INPUT)

@Composable
private fun SettingsScreen(
    page: String?,
    onNavigate: (String?) -> Unit,
    deviceStatus: (String) -> String,
    state: TelunSettingsState,
    pairedDevices: List<PairedDevice>,
    phoneAlerts: PhoneAlertsControl?,
    onAttentionAuto: (Boolean) -> Unit,
    onSendAlertsHere: (String) -> Unit,
    onDeviceNameChanged: (String) -> Unit,
    onGlobalFeatureChanged: (TelunFeature, Boolean) -> Unit,
    onDeviceFeatureChanged: (String, TelunFeature, Boolean) -> Unit,
    onNotificationApplicationChanged: (String, Boolean) -> Unit,
    onDirectCallsChanged: (Boolean) -> Unit,
    onSyncExistingLibraryChanged: (Boolean) -> Unit,
    onPocketModeChanged: (Boolean) -> Unit,
    onAutoPocketDetectionChanged: (Boolean) -> Unit,
    onRefuseSensitiveClipboardChanged: (Boolean) -> Unit,
    onAllowTwoFactorCodesChanged: (Boolean) -> Unit,
    onOpenDocumentsInGoogleAppsChanged: (Boolean) -> Unit,
    onFilesAppChanged: (String) -> Unit,
    onFolderLimitChanged: (Int) -> Unit,
    onCameraRingChanged: (Boolean) -> Unit,
    onWebcamChanged: (Boolean) -> Unit,
    phoneAppsPending: Map<String, Long>,
    onPhoneAppsMacChanged: (String, Boolean) -> Unit,
    onOpenKvmAccessibilitySettings: () -> Unit,
    kvmAccessibilityEnabled: Boolean,
    onForget: (String) -> Unit,
    onRepair: (String) -> Unit,
    onScanPairingCode: () -> Unit,
    onExportDiagnostics: () -> Unit,
    onShareDebugLog: (() -> Unit)? = null,
    appNotificationsEnabled: Boolean,
    notificationAccessEnabled: Boolean,
    notificationsFeatureOn: Boolean,
    onAppNotifications: () -> Unit,
    onNotificationForwarding: () -> Unit,
    onOpenSetup: () -> Unit,
    onOpenSecurityInfo: () -> Unit,
    onTurnOff: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var editedName by remember(state.deviceName) { mutableStateOf(state.deviceName) }
    var forgetTarget by remember { mutableStateOf<Pair<String, String>?>(null) }
    var appQuery by rememberSaveable { mutableStateOf("") }
    val context = LocalContext.current
    val global = { feature: TelunFeature -> state.globalFeatures[feature] != false }
    LazyColumn(
        modifier = modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp),
    ) {
        when {
            page == null -> {
                val on = TelunFeature.entries.filterNot { it in LABS_FEATURES }
                // TLN-0037: the main switch, first, with what turning off means (it used to be a bare button at the end of General).
                item { UseTelunSwitch(onTurnOff) }
                item { SettingsLink("General", "Name, notifications, background", onClick = { onNavigate(SettingsPage.GENERAL) }) }
                item {
                    SettingsLink("Devices", when (pairedDevices.size) { 0 -> "No paired devices"; 1 -> "1 paired device"; else -> "${pairedDevices.size} paired devices" },
                                 onClick = { onNavigate(SettingsPage.DEVICES) })
                }
                item { SettingsLink("Features", "${on.count(global)} of ${on.size} on", onClick = { onNavigate(SettingsPage.FEATURES) }) }
                item { SettingsLink("Privacy", "Diagnostics", onClick = { onNavigate(SettingsPage.PRIVACY) }) }
                item { SettingsLink("Labs", "Early features", onClick = { onNavigate(SettingsPage.LABS) }) }
            }

            page == SettingsPage.GENERAL -> {
                item { SettingsHeader("Opening files") }
                item {
                    SettingsSwitch("Open documents in Google apps",
                                   "PDFs in Drive; Word, Excel and PowerPoint files in Docs, Sheets and Slides, when installed. Otherwise your phone's default app opens them.",
                                   state.openDocumentsInGoogleApps, true, onChanged = onOpenDocumentsInGoogleAppsChanged)
                }
                // "Show in Files" opens this app (user 2026-11-22). Drive is not offered: it can't show this phone's folders.
                item { SettingsNote("Show in Files opens", "Google Drive isn't here: it shows only your cloud, not this phone's folders.") }
                val filesChoices = FilesApp.choices(context)
                val filesChosen = FilesApp.resolve(context, state.filesApp)
                filesChoices.forEach { (value, label) ->
                    item(key = "files-app-$value") {
                        ListItem(
                            headlineContent = { Text(label, color = Ink.ink) },
                            trailingContent = { if (value == filesChosen) Text("✓", color = Ink.filament, fontWeight = FontWeight.SemiBold) },
                            colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                            modifier = Modifier.selectable(selected = value == filesChosen, role = Role.RadioButton) { onFilesAppChanged(value) },
                        )
                    }
                }
                // User 2026-11-23: a folder from a Mac stops at this size (5 GB by default).
                item { SettingsNote("Folders from a Mac stop at", "Files already saved stay in Download. The rest of the folder isn't sent.") }
                TelunSettings.FOLDER_LIMIT_CHOICES_GB.forEach { gb ->
                    item(key = "folder-limit-$gb") {
                        ListItem(
                            headlineContent = { Text(if (gb == 0) "No limit" else "$gb GB", color = Ink.ink) },
                            trailingContent = { if (gb == state.folderLimitGb) Text("✓", color = Ink.filament, fontWeight = FontWeight.SemiBold) },
                            colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                            modifier = Modifier.selectable(selected = gb == state.folderLimitGb, role = Role.RadioButton) { onFolderLimitChanged(gb) },
                        )
                    }
                }
                item { SettingsHeader("This phone") }
                item {
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(
                            value = editedName,
                            onValueChange = { editedName = it.take(64) },
                            label = { Text("Name") },
                            singleLine = true,
                            keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(imeAction = androidx.compose.ui.text.input.ImeAction.Done),
                            keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = {
                                if (editedName.trim().isNotEmpty()) onDeviceNameChanged(editedName)
                            }),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        if (editedName.trim().isNotEmpty() && editedName.trim() != state.deviceName) {
                            Button(onClick = { onDeviceNameChanged(editedName) }) { Text("Save name") }
                        }
                    }
                }
                item {
                    SettingsAction(
                        "${ProductName.DISPLAY} notifications",
                        if (appNotificationsEnabled) "Connection, transfer, and Find Device controls are visible" else "Optional, but recommended for background controls",
                        if (appNotificationsEnabled) "Manage" else "Enable",
                        onAppNotifications,
                    )
                }
                item {
                    SettingsAction("Setup guide", "Walk through notifications, Bluetooth, pairing and background running again, with an explanation for each.",
                                   "Open", onClick = onOpenSetup)
                }
                item {
                    SettingsAction(SecurityInfoCopy.link, "What the key, pairing, the network and Bluetooth do, in plain words, and what ${ProductName.DISPLAY} does not cover.",
                                   "Read", onClick = onOpenSecurityInfo)
                }
                item {
                    SettingsNote(
                        "Background reliability",
                        "Some phones (including Samsung's \"Sleeping apps\") pause apps in the background over long periods, which delays reconnecting and syncing. For reliable sync, exclude ${ProductName.DISPLAY} from battery optimization in Settings → Apps → Battery.",
                    )
                }
                item { SettingsNote("Quick Settings", "Edit the tiles in your notification shade and add ‘${ProductName.DISPLAY} clipboard’ to send copied text.") }
                item { QuickActionsSettings(state.hiddenQuickActions) }
            }

            page == SettingsPage.DEVICES -> {
                item {
                    OutlinedButton(onClick = onScanPairingCode, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                        Text("Scan pairing code")
                    }
                }
                if (pairedDevices.isEmpty()) item { SettingsNote("No paired devices", "Scan the code a Mac shows under Pair New Phone….") }
                items(pairedDevices, key = { it.id }) { device ->
                    SettingsLink(device.name, deviceStatus(device.id), onClick = { onNavigate(SettingsPage.device(device.id)) })
                }
            }

            page.startsWith("device:") -> {
                val device = pairedDevices.firstOrNull { it.id == page.removePrefix("device:") }
                if (device == null) {
                    item { SettingsNote("Not paired", "This device is no longer paired.") }
                } else {
                    item { SettingsNote(deviceStatus(device.id), "Choose what this phone may use with ${device.name}.") }
                    if (phoneAlerts != null) {
                        val target = phoneAlerts.targetDeviceId
                        val here = target == device.id
                        item(key = "alerts.where") {
                            SettingsNote(
                                "Phone alerts",
                                when {
                                    target == null -> "No Mac is receiving phone alerts now."
                                    here -> "Alerts go to this Mac. " + when {
                                        phoneAlerts.onCall -> "On a call here."
                                        phoneAlerts.chosenByUser -> "Chosen by you."
                                        else -> "You're using this Mac, or no Mac is in use and this one is the default."
                                    }
                                    else -> "Alerts go to ${pairedDevices.firstOrNull { it.id == target }?.name ?: "another Mac"}."
                                },
                            )
                        }
                        item(key = "alerts.auto") {
                            SettingsSwitch(
                                title = "Choose Mac automatically",
                                subtitle = "Alerts and calls go to the Mac you're using. Turn off to keep them on one Mac.",
                                checked = phoneAlerts.auto,
                                enabled = true,
                                onChanged = onAttentionAuto,
                            )
                        }
                        if (!here) item(key = "alerts.here") {
                            TextButton(onClick = { onSendAlertsHere(device.id) }, modifier = Modifier.padding(horizontal = 8.dp)) {
                                Text("Send alerts here")
                            }
                        }
                    }
                    items(TelunFeature.entries.toList(), key = { "device.${it.key}" }) { feature ->
                        val globallyOn = global(feature)
                        val remotelyOff = feature in device.offRemotely
                        val caption = when {
                            !globallyOn -> "Turned off in Features"
                            remotelyOff -> "Off on ${device.name}"
                            else -> null
                        }
                        // Multi-Mac attention: this grant decides whether phone alerts may come here.
                        val alerts = feature == TelunFeature.NOTIFICATIONS
                        SettingsSwitch(
                            title = if (alerts) "Show phone alerts on this Mac" else feature.title,
                            subtitle = caption ?: if (alerts) "Notifications, calls and Now Playing appear on the Mac you're using." else feature.settingsSubtitle,
                            // The switch shows what is in effect: off here, or off on the other device.
                            checked = globallyOn && !remotelyOff && state.deviceFeatures[device.id]?.get(feature) != false,
                            enabled = globallyOn && !remotelyOff,
                            onChanged = { onDeviceFeatureChanged(device.id, feature, it) },
                        )
                    }
                    // QR Pairing v1 R1: "Re-pair <Mac>" on that Mac's screen, a local choice only.
                    if (device.canRepair) item {
                        TextButton(onClick = { onRepair(device.id) }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Re-pair ${device.name}") }
                    }
                    item {
                        TextButton(onClick = { forgetTarget = device.id to device.name }, modifier = Modifier.padding(horizontal = 8.dp)) {
                            Text("Forget", color = MaterialTheme.colorScheme.error)
                        }
                    }
                }
            }

            page == SettingsPage.FEATURES -> {
                item { SettingsNote(null, "Turn a feature off here to turn it off with every paired device. To turn it off with one device, use Devices.") }
                TelunFeature.entries.filterNot { it in LABS_FEATURES }.forEach { feature ->
                    item(key = "global.${feature.key}") {
                        // Off on every paired device (the other side turned it off): the switch still shows and changes THIS side's setting, with who is
                        // off in the caption. It must stay usable: both sides can be off by default, and a switch that waits for the other one never turns on.
                        val remotelyOff = pairedDevices.isNotEmpty() && pairedDevices.all { feature in it.offRemotely }
                        SettingsSwitch(
                            feature.title,
                            if (remotelyOff) "Off on ${pairedDevices.joinToString(", ") { it.name }}. Turn it on there too." else feature.settingsSubtitle,
                            global(feature),
                            true,
                        ) { onGlobalFeatureChanged(feature, it) }
                    }
                    // Each feature's options sit right under its switch.
                    if (feature == TelunFeature.NOTIFICATIONS && global(feature)) {
                        item(key = "notifications.access") {
                            SettingsAction(
                                "Notification access",
                                if (notificationAccessEnabled) "Android notifications appear on your Mac" else "Permission is required to forward notifications",
                                if (notificationAccessEnabled) "Manage" else "Enable",
                                onNotificationForwarding,
                                indent = true,
                            )
                        }
                        item(key = "notifications.apps") {
                            val allowed = state.notificationApplications.keys.count { it !in state.disabledNotificationPackages }
                            SettingsLink("Apps", "$allowed of ${state.notificationApplications.size} allowed", indent = true,
                                         onClick = { onNavigate(SettingsPage.APPS) })
                        }
                    }
                    if (feature == TelunFeature.CALLS && global(feature)) {
                        item(key = "calls.controls") {
                            SettingsSwitch("Call status and controls", "Lets your paired Mac start, identify, answer, decline, and end cellular calls.",
                                           state.directCallsEnabled, true, indent = true, onChanged = onDirectCallsChanged)
                        }
                    }
                    if (feature == TelunFeature.PHOTO_SYNC && global(feature)) {
                        item(key = "photos.existing") {
                            SettingsSwitch("Sync existing photos & videos too", "Off by default: only new photos and videos are synced. Turn this on to send your whole gallery once.",
                                           state.syncExistingLibraryEnabled, true, indent = true, onChanged = onSyncExistingLibraryChanged)
                        }
                    }
                }
            }

            page == SettingsPage.APPS -> {
                item {
                    OutlinedTextField(
                        value = appQuery,
                        onValueChange = { appQuery = it },
                        label = { Text("Search apps") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                    )
                }
                if (state.notificationApplications.isEmpty()) {
                    item { SettingsNote(null, "Apps appear here after they post a notification.") }
                }
                val apps = state.notificationApplications.entries
                    .filter { appQuery.isBlank() || it.value.contains(appQuery.trim(), ignoreCase = true) }
                    .sortedBy { "${it.value.lowercase()}\u0000${it.key}" }
                val (allowed, blocked) = apps.partition { it.key !in state.disabledNotificationPackages }
                if (allowed.isNotEmpty()) {
                    item { SettingsHeader("Allowed") }
                    items(allowed, key = { "allowed.${it.key}" }) { app ->
                        SettingsSwitch(app.value, null, true, true) { onNotificationApplicationChanged(app.key, it) }
                    }
                }
                if (blocked.isNotEmpty()) {
                    item { SettingsHeader("Not allowed") }
                    items(blocked, key = { "blocked.${it.key}" }) { app ->
                        SettingsSwitch(app.value, null, false, true) { onNotificationApplicationChanged(app.key, it) }
                    }
                }
            }

            page == SettingsPage.PRIVACY -> {
                item { SettingsHeader("Clipboard") }
                item {
                    SettingsSwitch(ClipboardProtectionCopy.PASSWORDS_TITLE, ClipboardProtectionCopy.PASSWORDS_SUBTITLE,
                                   state.refuseSensitiveClipboard, true, onChanged = onRefuseSensitiveClipboardChanged)
                }
                item {
                    // ux 2026-12-28: under "Don't send passwords"; with passwords sent, codes go too (shown on, not editable).
                    val follows = !state.refuseSensitiveClipboard
                    SettingsSwitch(ClipboardProtectionCopy.CODES_TITLE,
                                   if (follows) ClipboardProtectionCopy.CODES_FOLLOW_PASSWORDS else ClipboardProtectionCopy.CODES_SUBTITLE,
                                   follows || state.allowTwoFactorCodes, !follows, indent = true, onChanged = onAllowTwoFactorCodesChanged)
                }
                item {
                    var protection by remember { mutableStateOf(false) }
                    SettingsLink(ClipboardProtectionCopy.LINK, null) { protection = true }
                    if (protection) ClipboardProtectionDialog { protection = false }
                }
                item {
                    SettingsNote("Diagnostics", "Export a bounded event log without clipboard text, notification content, file names, addresses, or device identifiers.")
                }
                item {
                    OutlinedButton(onClick = onExportDiagnostics, modifier = Modifier.padding(horizontal = 16.dp)) { Text("Share diagnostics file") }
                }
                // Debug builds only (TLN-0013/0014): the full app log, kept across restarts.
                if (onShareDebugLog != null) item {
                    OutlinedButton(onClick = onShareDebugLog, modifier = Modifier.padding(horizontal = 16.dp)) { Text("Share debug log (debug build)") }
                }
                item {
                    SettingsNote(null, "${ProductName.DISPLAY} connects your devices directly, over your local network or Bluetooth. Nothing goes through a server.")
                }
            }

            page == SettingsPage.LABS -> {
                item { SettingsNote(null, "Early features. They may change or go away.") }
                item { SettingsHeader("Camera ring") }
                item {
                    SettingsSwitch("Camera ring · Beta", "A thin ring around the camera shows what your Mac sends; tap it for your Mac, the last file and quick actions.",
                                   state.cameraRingEnabled, true, onChanged = onCameraRingChanged)
                }
                // The ring is drawn by Telun's accessibility service. REL-29: in a release build it has no gesture capability (KVM is Labs).
                if (state.cameraRingEnabled && !kvmAccessibilityEnabled) item {
                    SettingsAction("Needs Telun's accessibility service", "Android draws over the status bar only for an accessibility service. It does not read the screen.",
                                   "Open", onOpenKvmAccessibilitySettings)
                }
                item { SettingsHeader("Webcam") }
                item {
                    SettingsSwitch("Webcam · Labs", "Use this phone's camera on your Mac. Preparation for a coming feature.",
                                   state.webcamEnabled, true, onChanged = onWebcamChanged)
                }
                if (state.webcamEnabled) item {
                    // Webcam (ux 2026-11-22): this tap is what lets Android start the camera service; the
                    // Mac can also ask (its Webcam button), which shows a notification with Start.
                    SettingsAction("Use as webcam", "Your Mac shows this phone's camera. Phone on its side, on a stand. You can also start it from the Mac.",
                                   "Start", onClick = { WebcamService.start(context) })
                }
                item { SettingsHeader("Phone & Messages") }
                item {
                    SettingsNote(
                        "Phone & Messages on a Mac · Labs",
                        "A Mac you switch on can show this phone's contacts, recent calls and texts, and send texts through it. " +
                            "You can also turn it on from the Mac: it asks here and you decide. Needs access to contacts, call log and texts.",
                    )
                }
                pairedDevices.forEach { mac ->
                    item(key = "phoneApps.${mac.id}") {
                        val allowed = mac.id in state.phoneAppsMacs
                        val asking = mac.id in phoneAppsPending
                        SettingsSwitch(
                            mac.name,
                            when {
                                allowed -> "On: can see contacts, calls and texts, and send texts"
                                asking -> "Asked to use it: tap to decide"
                                else -> "Off"
                            },
                            allowed || asking, true,
                        ) { onPhoneAppsMacChanged(mac.id, it) }
                    }
                }
                // REL-29: screen share and Control from Mac are Labs only (not in a release build).
                if (LabsBuild.ENABLED) {
                    item { SettingsHeader("Screen") }
                    item {
                        SettingsSwitch("Remote Start · Beta", "Let a trusted Mac start showing this phone's screen without opening ${ProductName.DISPLAY}.",
                                       global(TelunFeature.REMOTE_SCREEN_SHARE), true) { onGlobalFeatureChanged(TelunFeature.REMOTE_SCREEN_SHARE, it) }
                    }
                    item {
                        SettingsSwitch("Pocket Mode · Beta", "Blocks accidental touches while the screen is shown on your Mac. Unlock: swipe down with two fingers.",
                                       state.pocketModeEnabled, true, onChanged = onPocketModeChanged)
                    }
                    if (state.pocketModeEnabled) item {
                        SettingsSwitch("Automatic Pocket Detection", "Use the proximity sensor to enter Pocket Mode after a short delay.",
                                       state.autoPocketDetectionEnabled, true, indent = true, onChanged = onAutoPocketDetectionChanged)
                    }
                    item {
                        SettingsNote(null, "Showing the screen stops when the phone locks: Android ends screen sharing the moment the lock screen comes up.")
                    }
                    item { SettingsHeader("Control from Mac") }
                    item {
                        SettingsSwitch("Control from Mac · Beta", "Let a trusted Mac move the pointer and tap on this phone, with or without showing the screen.",
                                       global(TelunFeature.KVM_INPUT), true) { onGlobalFeatureChanged(TelunFeature.KVM_INPUT, it) }
                    }
                    if (global(TelunFeature.KVM_INPUT)) item {
                        SettingsAction(
                            if (kvmAccessibilityEnabled) "Accessibility service is on" else "Accessibility service is off",
                            "Needed to move the pointer or tap. ${ProductName.DISPLAY} never reads what is on the screen.",
                            "Open",
                            onOpenKvmAccessibilitySettings,
                            indent = true,
                        )
                    }
                }
            }
        }
        item { Spacer(Modifier.height(16.dp)) }
    }
    forgetTarget?.let { (id, name) ->
        ForgetDialog(name, onConfirm = {
            onForget(id)
            onNavigate(SettingsPage.DEVICES)
            android.widget.Toast.makeText(context, "$name forgotten", android.widget.Toast.LENGTH_SHORT).show()
        }, onDismiss = { forgetTarget = null })
    }
}

@Composable
private fun SettingsHeader(title: String) {
    Text(title, style = MaterialTheme.typography.labelLarge, color = Ink.muted,
         modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp).semantics { heading() })
}

@Composable
private fun SettingsLink(title: String, summary: String?, indent: Boolean = false, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = summary?.let { { Text(it, color = Ink.muted) } },
        trailingContent = { Text("›", style = MaterialTheme.typography.titleLarge, color = Ink.muted) },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = Modifier.clickable(onClick = onClick).padding(start = if (indent) 16.dp else 0.dp),
    )
}

/** Phone & Messages with several paired Macs: which of them may see your texts (none ticked in advance). */
@Composable
private fun PhoneAppsMacsDialog(macs: List<PairedDevice>, onDismiss: () -> Unit, onAllow: (Set<String>) -> Unit) {
    var chosen by remember { mutableStateOf(emptySet<String>()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Which Macs can see your texts?") },
        text = {
            Column {
                Text("They can read your contacts, recent calls and texts, and send texts from this phone.")
                macs.forEach { mac ->
                    val ticked = mac.id in chosen
                    Row(
                        Modifier.fillMaxWidth().toggleable(ticked, role = androidx.compose.ui.semantics.Role.Checkbox) {
                            chosen = if (it) chosen + mac.id else chosen - mac.id
                        }.padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Checkbox(checked = ticked, onCheckedChange = null)
                        Text(mac.name)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { onAllow(chosen) }, enabled = chosen.isNotEmpty()) { Text("Allow") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun SettingsSwitch(title: String, subtitle: String?, checked: Boolean, enabled: Boolean, indent: Boolean = false, onChanged: (Boolean) -> Unit) {
    ListItem(
        headlineContent = { Text(title, color = if (enabled) Ink.ink else Ink.muted) },
        supportingContent = subtitle?.let { { Text(it, color = Ink.muted) } },
        trailingContent = { Switch(checked = checked, onCheckedChange = null, enabled = enabled) },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        // One TalkBack element: title, caption and the switch's state.
        modifier = Modifier
            .toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChanged)
            .padding(start = if (indent) 16.dp else 0.dp),
    )
}

@Composable
private fun SettingsAction(title: String, detail: String, action: String, onClick: () -> Unit, indent: Boolean = false) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = { Text(detail, color = Ink.muted) },
        trailingContent = { TextButton(onClick = onClick) { Text(action) } },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = Modifier.padding(start = if (indent) 16.dp else 0.dp),
    )
}

/**
 * PROD-57: which tiles the Mac cards show (the same set on every card, kept on this phone). Disconnect is not here: it is fixed
 * on the card so the way back is always there. Bluetooth only starts hidden.
 */
@Composable
private fun QuickActionsSettings(hidden: Set<String>) {
    val settings = (LocalContext.current.applicationContext as TelunApplication).settings
    Column {
        Text("Quick actions", style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
        Text("Choose which buttons appear on each Mac's card.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
             modifier = Modifier.padding(horizontal = 16.dp))
        listOf(
            DeviceCommand.CLIPBOARD to "Clipboard", DeviceCommand.SEND_FILE to "Send Files", DeviceCommand.PING to "Ping",
            DeviceCommand.RING to "Ring", DeviceCommand.BLUETOOTH_ONLY to "Bluetooth only",
        ).forEach { (command, title) ->
            val shown = command.name !in hidden
            ListItem(
                headlineContent = { Text(title) },
                trailingContent = { Switch(checked = shown, onCheckedChange = null) },
                modifier = Modifier.toggleable(value = shown, role = Role.Switch) { settings.setQuickActionShown(command.name, it) },
            )
        }
    }
}

/** TLN-0037: "Use Telun" (always on while the app shows its pages); turning it off asks first, because calls and notifications stop. */
@Composable
private fun UseTelunSwitch(onTurnOff: () -> Unit) {
    var asking by remember { mutableStateOf(false) }
    ListItem(
        headlineContent = { Text("Use ${ProductName.DISPLAY}") },
        supportingContent = { Text("Off: your Macs can't reach this phone") },
        trailingContent = { Switch(checked = true, onCheckedChange = { if (!it) asking = true }) },
        modifier = Modifier.toggleable(value = true, role = Role.Switch, onValueChange = { if (!it) asking = true }),
    )
    if (asking) AlertDialog(
        onDismissRequest = { asking = false },
        title = { Text("Turn off ${ProductName.DISPLAY}?") },
        text = { Text("Your Macs won't be able to reach this phone. Notifications, calls and clipboard stop until you turn ${ProductName.DISPLAY} on again. Your Macs stay paired.") },
        confirmButton = { TextButton(onClick = { asking = false; onTurnOff() }) { Text("Turn off") } },
        dismissButton = { TextButton(onClick = { asking = false }) { Text("Cancel") } },
    )
}

@Composable
private fun SettingsNote(title: String?, detail: String) {
    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        title?.let { Text(it, style = MaterialTheme.typography.titleSmall) }
        Text(detail, style = MaterialTheme.typography.bodySmall, color = Ink.muted)
    }
}

private val CALL_INTEGRATION_PERMISSIONS = arrayOf(
    Manifest.permission.CALL_PHONE,
    Manifest.permission.READ_PHONE_STATE,
    Manifest.permission.ANSWER_PHONE_CALLS,
)

private val MEDIA_SYNC_PERMISSIONS = if (Build.VERSION.SDK_INT >= 33) {
    arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
} else {
    arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
}

@Composable
private fun FeatureToggle(title: String, enabled: Boolean, onChanged: (Boolean) -> Unit, subtitle: String? = null) {
    Card(shape = RoundedCornerShape(18.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(horizontal = 18.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(title, fontWeight = FontWeight.Medium)
                subtitle?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Switch(checked = enabled, onCheckedChange = onChanged)
        }
    }
}

/** Shown only while this phone's own security key is lost; Reset identity is the only recovery. */
@Composable
private fun IdentityRecoveryCard(onResetIdentity: () -> Unit) {
    var confirming by rememberSaveable { mutableStateOf(false) }
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Pair your Macs again", fontWeight = FontWeight.Medium, color = MaterialTheme.colorScheme.tertiary, modifier = Modifier.semantics { heading() })
            Text(
                "${ProductName.DISPLAY} on this phone can no longer recognise your Macs. To keep them safe, each Mac needs to be paired again with a code.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Button(onClick = { confirming = true }) { Text("Start over") }
        }
    }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("Forget all Macs on this phone?") },
            text = { Text("They can't connect to this phone now anyway. Next, you pair each one again with a code.") },
            confirmButton = {
                TextButton(onClick = { confirming = false; onResetIdentity() }) {
                    Text("Forget all", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { confirming = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun DeviceScreen(
    appState: AppState,
    deviceItems: List<DeviceListItem>,
    selectedDeviceId: String?,
    onSelectDevice: (String) -> Unit,
    onUseForFeatures: (String) -> Unit,
    enabledFeatures: Map<TelunFeature, Boolean>,
    actions: AppActions,
    features: FeatureSurfaces,
    appNotificationsEnabled: Boolean,
    notificationAccessEnabled: Boolean,
    backgroundUnrestricted: Boolean,
    onAllowBackground: () -> Unit,
    nearbyDevicesMissing: Boolean,
    onAllowNearbyDevices: () -> Unit,
    onAppNotifications: () -> Unit,
    onNotificationForwarding: () -> Unit,
    onTurnOff: () -> Unit,
    onRequestScreenShare: () -> Unit,
    onStopScreenShare: () -> Unit,
    pocketModeSettingEnabled: Boolean,
    onEnterPocketMode: () -> Unit,
    modifier: Modifier = Modifier,
) {
    // MD-6: the picker sends to the peer whose card opened it (captured before the picker opens).
    var fileTarget by rememberSaveable { mutableStateOf<String?>(null) }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val target = fileTarget
        fileTarget = null
        if (uri != null && target != null) actions.sendFile(target, uri)
    }
    val screenSharing = appState.screenSharing
    val receivedLinks by features.quickActions.receivedLinks.collectAsStateWithLifecycle()
    val identityLost = appState.identityLost
    val stillPairedThere = appState.stillPairedThere
    val devicesToPairAgain = appState.devicesToPairAgain
    val trustedIds = appState.trustedDeviceIds
    // Connected devices apart from devices that only need attention (never shown as connected or hidden).
    val connectedItems = deviceItems.filter { it.isConnected }
    // Facts before guesses (ux 2026-12-13: the refused-connections hint comes last); stable within each group.
    val attentionItems = deviceItems.filter { !it.isConnected && it.needsAttention }.sortedBy { if (it.isHint) 1 else 0 }
    // PROD-57: Macs the user (or the Mac) disconnected: listed with Connect, never as connected.
    val disconnectedItems = deviceItems.filter { it.mode == ConnectionMode.DISCONNECTED && !it.needsAttention }
    // Files dragged in from another app (split screen, DeX) go to the selected Mac, else the routed one.
    val dropTarget = appState.fileTargets.firstOrNull { it.deviceId == selectedDeviceId }
        ?: appState.fileTargets.firstOrNull { it.deviceId == appState.routedDeviceId }
        ?: appState.fileTargets.singleOrNull()
    FileDropBox(dropTarget?.name?.let(::shownName), { uris -> dropTarget?.let { t -> uris.forEach { actions.sendFile(t.deviceId, it) } } }, modifier.fillMaxSize()) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // MD-4b device-centric shell: the peers, the selected peer's card, and where legacy single-peer
        // features currently go. The selected peer never shows another peer's feature state.
        val context = SelectedDeviceContext.make(
            deviceItems,
            selectedDeviceId,
            appState.routedDeviceId,
        )
        // BLE CONTROL PLANE: a Mac reachable only over Bluetooth keeps its whole card (nothing disappears).
        val legacy = context.legacyFeaturesApply || context.selected?.bluetoothOnly == true
        // Only while this phone's own key is lost (never because of a peer).
        if (identityLost) item(key = "identity-recovery") { IdentityRecoveryCard(actions::resetIdentity) }
        // A-6: "pair again" is offered only when its action exists: scanning needs this phone's key, which is lost
        // until the reset has completed.
        if (devicesToPairAgain.isNotEmpty() && !identityLost) item(key = "pair-again") {
            NoticeCard(
                title = "Pair your Macs again",
                detail = "Pair ${devicesToPairAgain.joinToString(", ")} again: on each Mac click Pair New Phone…, then tap Scan pairing code here.",
                action = "Done" to actions::dismissPairAgain,
            )
        }
        stillPairedThere.forEach { (id, name) ->
            item(key = "still-paired-$id") {
                NoticeCard(
                    title = "Waiting for $name",
                    detail = "$name still lists this phone. To pair them, click Pair New Phone… on $name and scan the code here.",
                    action = "Scan pairing code" to { actions.scanPairingCode() },
                )
            }
        }
        // Reskin §5.2: what needs the user comes first, as on the Mac panel.
        if (attentionItems.isNotEmpty()) {
            item { SectionTitle("Needs attention") }
            items(attentionItems, key = { "attention-${it.deviceId}" }) { item ->
                AttentionCard(
                    item,
                    onRepair = if (appState.device(item.deviceId)?.canRepair == true) ({ actions.scanPairingCode(repair = item.deviceId) }) else null,
                    // TLS-30: Forget only after the Mac said so over its own authenticated session (never for a guess or a blocked mark).
                    onForget = if (item.forgotThisPhone) ({ actions.forget(item.deviceId) }) else null,
                )
            }
        }
        if (disconnectedItems.isNotEmpty()) {
            items(disconnectedItems, key = { "disconnected-${it.deviceId}" }) { item ->
                NoticeCard(
                    title = item.name,
                    detail = "${item.statusText}. Still paired. Tap Connect to use it again.",
                    action = "Connect" to { actions.connect(item.deviceId) },
                )
            }
        }
        // MD-7: links from every Mac, each naming its sender (also after it disconnected).
        if (receivedLinks.isNotEmpty()) item { ReceivedLinksCard(features.quickActions) }
        if (connectedItems.isNotEmpty()) {
            if (connectedItems.size > 1) item { DeviceListSection(connectedItems, selectedDeviceId, onSelectDevice) }
            val selected = context.selected
            if (selected == null) {
                item { Text("Select a device to see it and act on it.", style = MaterialTheme.typography.bodySmall) }
            } else {
                item {
                    ConnectedDeviceCard(
                        device = selected,
                        legacy = legacy,
                        clipboardStatus = appState.notices.clipboard,
                        phoneRinging = appState.phoneRinging,
                        // MD-4c: telemetry is this peer's own, whether or not it is the routed peer.
                        // MD-5/6: clipboard and files go to this peer, whichever peer legacy features use.
                        deviceState = appState.device(selected.deviceId),
                        pingStatus = appState.notices.ping,
                        onCommand = { command ->
                            if (command != DeviceCommand.SEND_FILE) {
                                actions.perform(command, selected.deviceId)
                            } else if (actions.networkReady(selected.deviceId)) {
                                fileTarget = selected.deviceId
                                filePicker.launch(arrayOf("*/*"))
                            }
                        },
                        onSilenceThisPhone = actions::stopLocalRinging,
                        onDisconnect = actions::disconnect,
                        onSetMode = actions::setConnectionMode,
                    )
                }
            }
            context.legacyFeaturesUseOtherPeer?.let { routed ->
                item {
                    LegacyRoutingRow(
                        routedName = routed.name,
                        selected = context.selected,
                        transferActive = appState.transferActive,
                        onUseForFeatures = onUseForFeatures,
                    )
                }
            }
            // MD-7: "Send copied link" goes to the selected Mac; Mac media stays with the routed peer.
            val linkTarget = context.selected?.takeIf { appState.device(it.deviceId)?.takesWebLinks == true }
            val mediaEnabled = legacy && enabledFeatures[TelunFeature.MEDIA] == true
            if (linkTarget != null || mediaEnabled) {
                item { QuickActionsCard(features.quickActions, linkTarget, mediaEnabled) }
            }
            if (legacy && LabsBuild.ENABLED) item {
                ServiceCard(
                    enabled = screenSharing,
                    title = "Screen sharing",
                    detail = if (screenSharing) "Streaming this screen to your Mac" else "Show this phone's screen on your Mac",
                    action = if (screenSharing) "Stop" else "Start",
                    onClick = if (screenSharing) onStopScreenShare else {
                        { if (actions.networkReady(context.selected?.deviceId)) onRequestScreenShare() }
                    },
                )
            }
            if (legacy && screenSharing && pocketModeSettingEnabled) {
                item {
                    ServiceCard(
                        enabled = false,
                        title = "Pocket Mode",
                        detail = "Blocks touch while this phone is put away - stream keeps running. Unlock: swipe down with two fingers.",
                        action = "Enable now",
                        onClick = onEnterPocketMode,
                    )
                }
            }
        } else if (attentionItems.isEmpty() && stillPairedThere.isEmpty() && !identityLost) {
            item { DiscoveryHeader(appState.pairingFlow, appState.nearby.isEmpty()) }
        }
        // QR Pairing v1 (§10.3): the entry for a new pairing.
        if (!identityLost) {
            item {
                OutlinedButton(onClick = { actions.scanPairingCode() }, modifier = Modifier.fillMaxWidth()) { Text("Scan pairing code") }
            }
        }

        // Files from Macs, to open or share on (the Mac's Recently Received).
        if (appState.recentFiles.isNotEmpty()) item(key = "recent-files") {
            RecentFilesSection(appState.recentFiles, actions::removeRecentFiles)
        }
        // Only what is still running or can be retried; finished incoming files are in Recently Received.
        val transferRows = appState.transfers.filter { it.active || it.retryable || it.outgoing }
        if (transferRows.isNotEmpty()) {
            item {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    SectionTitle("Recent transfers")
                    Spacer(Modifier.weight(1f))
                    if (appState.transfers.any { !it.active }) {
                        TextButton(onClick = actions::clearTransferHistory) { Text("Clear") }
                    }
                }
            }
            items(transferRows, key = { it.id }) { transfer ->
                TransferCard(
                    transfer = transfer,
                    cancel = { actions.cancelTransfer(transfer.id) },
                    retry = { actions.retryTransfer(transfer.id) },
                )
            }
        }

        val visiblePeers = appState.nearby
        if (visiblePeers.isNotEmpty()) {
            item { SectionTitle("Nearby") }
            items(visiblePeers, key = { it.key }) { peer ->
                PeerCard(peer, peer.deviceIdHint in trustedIds, onPair = { actions.pair(peer) }, enabled = !identityLost)
            }
        }

        // Only what is missing stays on the home screen; the "Manage" states, Forget and Turn off
        // live in Settings.
        val notificationForwardingMissing = enabledFeatures[TelunFeature.NOTIFICATIONS] != false && !notificationAccessEnabled
        if (!appNotificationsEnabled || nearbyDevicesMissing || !backgroundUnrestricted || notificationForwardingMissing) {
            item { SectionTitle("Needs your OK") }
        }
        if (!appNotificationsEnabled) item {
            ServiceCard(
                enabled = false,
                title = "${ProductName.DISPLAY} notifications",
                detail = "Optional, but recommended for background controls",
                action = "Enable",
                onClick = onAppNotifications,
            )
        }
        if (nearbyDevicesMissing) {
            item {
                ServiceCard(
                    enabled = false,
                    title = "Nearby devices",
                    detail = "Allow Nearby devices so this phone stays connected to your Mac over Bluetooth when Wi-Fi is not available",
                    action = "Allow",
                    onClick = onAllowNearbyDevices,
                )
            }
        }
        if (!backgroundUnrestricted) {
            item {
                ServiceCard(
                    enabled = false,
                    title = "Background running",
                    detail = "Let ${ProductName.DISPLAY} run without battery restrictions so the phone never freezes the connection",
                    action = "Allow",
                    onClick = onAllowBackground,
                )
            }
        }
        if (notificationForwardingMissing) {
            item {
                ServiceCard(
                    enabled = false,
                    title = "Notification forwarding",
                    detail = "Permission is required to forward notifications",
                    action = "Enable",
                    onClick = onNotificationForwarding,
                )
            }
        }
        item { Spacer(Modifier.height(12.dp)) }
    }
    }
}

/** A short notice with an optional action (stale pairing on a Mac, after a reset, forgot without reaching). */
@Composable
private fun NoticeCard(title: String, detail: String, action: Pair<String, () -> Unit>?) {
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Column(Modifier.semantics(mergeDescendants = true) {}) {
                Text(title, fontWeight = FontWeight.Medium)
                Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            action?.let { (label, onClick) -> TextButton(onClick = onClick) { Text(label) } }
        }
    }
}

/** A Mac that is not connected and needs the user: never shown as connected, never hidden. */
@Composable
private fun AttentionCard(item: DeviceListItem, onRepair: (() -> Unit)? = null, onForget: (() -> Unit)? = null) {
    var confirmingForget by remember { mutableStateOf(false) }
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Column(Modifier.semantics(mergeDescendants = true) {}) {
                Text(item.name, style = MaterialTheme.typography.titleMedium)
                // TLS-30 (ux 2026-12-13): a guess (refused connections) looks quieter than a fact, with another mark, not only another colour.
                Text(
                    "${if (item.isHint) "?" else "⚠"} ${item.statusText}",
                    style = MaterialTheme.typography.bodySmall,
                    color = if (item.isHint) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.tertiary,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
                Text(item.attentionDetail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            // A blocked device is never offered Forget here: anyone on the network can cause that mark (and a refusal, for the hint).
            // QR R2: a hint may show the local "Re-pair <Mac>" entry of a pinned Mac, never open it itself.
            if (onRepair != null || onForget != null) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (onRepair != null) Button(onClick = onRepair) { Text("Re-pair ${item.name}") }
                    if (onForget != null) {
                        OutlinedButton(
                            onClick = { confirmingForget = true },
                            modifier = Modifier.semantics { contentDescription = "Forget ${item.name}" },
                        ) { Text("Forget") }
                    }
                }
            }
        }
    }
    if (confirmingForget && onForget != null) ForgetDialog(item.name, onConfirm = onForget, onDismiss = { confirmingForget = false })
}

@Composable
private fun ForgetDialog(name: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Forget “$name”?") },
        text = {
            Text(
                "This phone stops connecting to $name and deletes its settings. $name keeps listing this phone " +
                    "until you forget it there too. To use them together again, pair them again.",
            )
        },
        confirmButton = { TextButton(onClick = { onDismiss(); onConfirm() }) { Text("Forget", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ConnectedDeviceCard(
    device: DeviceListItem,
    /** Legacy feature state below belongs to this peer only when it is the routed peer. */
    legacy: Boolean,
    clipboardStatus: String?,
    phoneRinging: Boolean,
    /** Telemetry, commands and the BLE note of this device (state model); null only between two snapshots. */
    deviceState: DeviceState?,
    pingStatus: String?,
    onCommand: (DeviceCommand) -> Unit,
    onSilenceThisPhone: () -> Unit,
    onDisconnect: (String) -> Unit,
    onSetMode: (String, ConnectionMode) -> Unit,
) {
    var showingStorageDetails by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val remoteBattery = deviceState?.battery?.current
    val remoteStorage = deviceState?.storage?.current
    val remoteMemory = deviceState?.memory?.current
    val remoteCpu = deviceState?.cpu?.current
    val remoteTemperature = deviceState?.temperature?.current
    val storageEnabled = deviceState?.storage?.isOff == false
    val memoryEnabled = deviceState?.memory?.isOff == false
    val cpuEnabled = deviceState?.cpu?.isOff == false
    val temperatureEnabled = deviceState?.temperature?.isOff == false
    // Reskin §5.2: one band (glyph, name, one status line), the commands as tiles with the Mac's
    // labels, one notice line. Transport detail, telemetry and Disconnect live in the details sheet.
    Card(shape = RoundedCornerShape(16.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { showingStorageDetails = true }
                    .semantics(mergeDescendants = true) {
                        contentDescription = deviceState?.let(DeviceBand::accessibilityLabel) ?: device.name
                    },
            ) {
                Surface(shape = RoundedCornerShape(12.dp), color = Ink.chip, modifier = Modifier.size(44.dp)) {
                    Box(contentAlignment = Alignment.Center) { LaptopGlyph() }
                }
                Column(Modifier.weight(1f)) {
                    Text(device.name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1)
                    Text(
                        deviceState?.let(DeviceBand::statusLine) ?: device.statusText,
                        style = MaterialTheme.typography.bodySmall,
                        color = Ink.muted,
                        maxLines = 1,
                    )
                }
                Text("›", style = MaterialTheme.typography.headlineSmall, color = Ink.muted)
            }
            val commands = deviceState?.commands.orEmpty()
            if (commands.isNotEmpty()) {
                commands.chunked(4).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        row.forEach { command ->
                            val (title, label) = DeviceBand.look(command, device.name)
                            InkTile(title, label, Modifier.weight(1f),
                                    selected = if (command == DeviceCommand.BLUETOOTH_ONLY) device.mode == ConnectionMode.BLUETOOTH_ONLY else null) { onCommand(command) }
                        }
                        repeat(4 - row.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
            if (phoneRinging) InkTile("Silence", "Silence this phone", Modifier.fillMaxWidth(), action = onSilenceThisPhone)
            // PROD-57: Disconnect is fixed on the card (never hidden: the way back must always be there), also over Bluetooth.
            OutlinedButton(onClick = { onDisconnect(device.deviceId) }, modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Disconnect ${device.name}" }) {
                Text("Disconnect")
            }
            if (deviceState?.quickActionsTurnedOff == true) {
                Text("Quick actions are turned off in Settings on one of your devices.", style = MaterialTheme.typography.bodySmall, color = Ink.muted)
            }
            // One notice line, the newest kind first.
            (clipboardStatus ?: pingStatus)?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Ink.muted) }
            // BLE CONTROL PLANE: still paired and connected, only the large features need the network.
            if (device.bluetoothOnly) {
                Text(
                    deviceState?.bluetoothNote ?: bluetoothOnlyNote(device.name, capabilitiesKnown = false),
                    style = MaterialTheme.typography.bodySmall,
                    color = Ink.muted,
                )
            }
        }
    }
    if (showingStorageDetails) {
        ModalBottomSheet(onDismissRequest = { showingStorageDetails = false }, containerColor = Ink.panel) {
            Column(Modifier.padding(horizontal = 20.dp, vertical = 8.dp).padding(bottom = 24.dp)) {
                Text(device.name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(8.dp))
                Text(listOf(device.detail, device.statusText).filter { it.isNotEmpty() }.joinToString(" · "),
                     style = MaterialTheme.typography.bodyMedium, color = Ink.muted)
                remoteBattery?.let { battery ->
                    Text("Battery ${battery.level}%${if (battery.isCharging) " · Charging" else ""}",
                         style = MaterialTheme.typography.bodyMedium, color = Ink.muted)
                }
                Spacer(Modifier.height(20.dp))
                if (storageEnabled) {
                    Text("Storage", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.height(12.dp))
                    if (remoteStorage != null) {
                        val used = remoteStorage.usedBytes.toFloat()
                        val total = remoteStorage.totalBytes.coerceAtLeast(1).toFloat()
                        LinearProgressIndicator(progress = { (used / total).coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                        Spacer(Modifier.height(8.dp))
                        Text(
                            "${formattedByteCount(context, remoteStorage.usedBytes)} used of ${formattedByteCount(context, remoteStorage.totalBytes)}",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        Text(
                            "${formattedByteCount(context, (remoteStorage.totalBytes - remoteStorage.usedBytes).coerceAtLeast(0))} available",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        Text("Waiting for storage status…", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Spacer(Modifier.height(20.dp))
                }
                if (memoryEnabled) {
                    Text("Memory", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.height(12.dp))
                    if (remoteMemory != null) {
                        val used = remoteMemory.usedBytes.toFloat()
                        val total = remoteMemory.totalBytes.coerceAtLeast(1).toFloat()
                        LinearProgressIndicator(progress = { (used / total).coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                        Spacer(Modifier.height(8.dp))
                        Text(
                            "${formattedByteCount(context, remoteMemory.usedBytes)} used of ${formattedByteCount(context, remoteMemory.totalBytes)}",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        Text(
                            "${formattedByteCount(context, (remoteMemory.totalBytes - remoteMemory.usedBytes).coerceAtLeast(0))} free",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        Text("Waiting for memory status…", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Spacer(Modifier.height(20.dp))
                }
                if (cpuEnabled) {
                    Text("CPU", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.height(12.dp))
                    when (remoteCpu) {
                        is RemoteCpuStatus.Available -> {
                            LinearProgressIndicator(
                                progress = { (remoteCpu.percent / 100f).coerceIn(0f, 1f) },
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Spacer(Modifier.height(8.dp))
                            Text("${remoteCpu.percent}%", style = MaterialTheme.typography.bodyMedium)
                        }
                        is RemoteCpuStatus.Unavailable -> Text(
                            "Not available on this device",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        else -> Text("Waiting for CPU status…", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Spacer(Modifier.height(20.dp))
                }
                if (temperatureEnabled) {
                    Text("Temperature", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.height(12.dp))
                    when (remoteTemperature) {
                        is RemoteTemperatureStatus.Known -> {
                            val (label, _) = thermalDisplayLabel(remoteTemperature.thermalState)
                            Text(
                                remoteTemperature.celsius?.let { "Temperature $it°C" } ?: "Temperature $label",
                                style = MaterialTheme.typography.bodyMedium,
                            )
                            if (remoteTemperature.celsius != null) {
                                Text(label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        is RemoteTemperatureStatus.Unavailable -> Text(
                            "Not available on this device",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        else -> Text("Waiting for temperature status…", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Spacer(Modifier.height(20.dp))
                }
                // PROD-57: the full mode picker (the card has the Disconnect button and the Bluetooth only tile).
                Text("Connection", style = MaterialTheme.typography.titleSmall)
                listOf(
                    ConnectionMode.AUTOMATIC to ("Automatic" to "Wi‑Fi and Bluetooth. Everything works."),
                    ConnectionMode.BLUETOOTH_ONLY to ("Bluetooth only" to "Notifications, calls, clipboard, battery and Ring. Files and media need Wi‑Fi."),
                    ConnectionMode.DISCONNECTED to ("Disconnected" to "Nothing is shared. Connect on either device to resume."),
                ).forEach { (mode, words) ->
                    ListItem(
                        headlineContent = { Text(words.first) },
                        supportingContent = { Text(words.second) },
                        leadingContent = { RadioButton(selected = device.mode == mode, onClick = null) },
                        modifier = Modifier.selectable(selected = device.mode == mode, role = Role.RadioButton) {
                            if (mode == ConnectionMode.DISCONNECTED) showingStorageDetails = false
                            onSetMode(device.deviceId, mode)
                        },
                    )
                }
            }
        }
    }
}

/** A command tile, the same as on the Mac: chip fill, the label, the accessible name naming the Mac. */
@Composable
private fun InkTile(title: String, label: String, modifier: Modifier, selected: Boolean? = null, action: () -> Unit) {
    Surface(
        onClick = action,
        // PROD-57: a toggle tile (Bluetooth only) says its state, never by colour alone.
        modifier = modifier.heightIn(min = 52.dp).semantics {
            contentDescription = label
            if (selected != null) { stateDescription = if (selected) "On" else "Off"; role = Role.Switch }
        },
        shape = RoundedCornerShape(12.dp),
        color = if (selected == true) Ink.ink.copy(alpha = 0.16f) else Ink.chip,
        border = if (selected == true) androidx.compose.foundation.BorderStroke(1.5.dp, Ink.ink) else null,
    ) {
        Box(contentAlignment = Alignment.Center, modifier = Modifier.padding(vertical = 14.dp, horizontal = 6.dp)) {
            Text(title, style = MaterialTheme.typography.labelLarge, color = Ink.ink, maxLines = 1)
        }
    }
}

/** A small laptop drawn in Ink (no icon library in the app): screen outline over a base line. */
@Composable
private fun LaptopGlyph() {
    androidx.compose.foundation.Canvas(Modifier.size(22.dp, 16.dp).clearAndSetSemantics {}) {
        val stroke = 1.6.dp.toPx()
        drawRoundRect(
            color = Ink.ink,
            topLeft = androidx.compose.ui.geometry.Offset(size.width * 0.12f, 0f),
            size = androidx.compose.ui.geometry.Size(size.width * 0.76f, size.height * 0.72f),
            cornerRadius = androidx.compose.ui.geometry.CornerRadius(2.dp.toPx()),
            style = androidx.compose.ui.graphics.drawscope.Stroke(stroke),
        )
        drawLine(Ink.ink, androidx.compose.ui.geometry.Offset(0f, size.height - stroke / 2),
                 androidx.compose.ui.geometry.Offset(size.width, size.height - stroke / 2), stroke * 1.2f)
    }
}

private fun formattedByteCount(context: Context, bytes: Long): String = Formatter.formatShortFileSize(context, bytes)

/**
 * MD-4b: explains the compatibility routing of features that are not multi-device yet and offers
 * the explicit switch (setLegacyFeaturesDevice). Selection and routing stay separate. Phone alerts
 * are not among these features: they follow the attention Mac (Attention.kt).
 */
@Composable
private fun LegacyRoutingRow(routedName: String, selected: DeviceListItem?, transferActive: Boolean, onUseForFeatures: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            "Files, links, media and screen sharing currently use $routedName.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (selected != null) {
            TextButton(onClick = { onUseForFeatures(selected.deviceId) }) { Text("Use ${selected.name} for these features") }
            if (transferActive) {
                Text("Switching stops the file transfer in progress.", style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

/** MD-4: the connected devices; tapping a row selects that device (UI state only). No feature logic. */
@Composable
private fun DeviceListSection(items: List<DeviceListItem>, selectedDeviceId: String?, onSelect: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        SectionTitle("Devices")
        items.forEach { item ->
            val selected = item.deviceId == selectedDeviceId
            Surface(
                onClick = { onSelect(item.deviceId) },
                shape = RoundedCornerShape(14.dp),
                color = if (selected) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceVariant.copy(alpha = .6f),
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = "${item.name}, ${item.detail}, ${item.statusText}" },
            ) {
                Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(item.name, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)
                        Text(
                            listOf(item.detail, item.statusText).filter { it.isNotEmpty() }.joinToString(" · "),
                            style = MaterialTheme.typography.labelSmall,
                            color = if (item.needsAttention) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    if (item.needsAttention) Text("⚠", color = MaterialTheme.colorScheme.tertiary)
                    if (selected) Text("✓", color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}

@Composable
private fun QuickAction(title: String, subtitle: String, modifier: Modifier, action: () -> Unit) {
    Surface(
        onClick = action,
        modifier = modifier.semantics { contentDescription = "$title, $subtitle" },
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surface.copy(alpha = .86f),
    ) {
        Column(Modifier.padding(vertical = 13.dp, horizontal = 10.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(title, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)
            Text(subtitle, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun DiscoveryHeader(state: PairingFlow, empty: Boolean) {
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant), shape = RoundedCornerShape(24.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(if (state is PairingFlow.Connecting) "Connecting…" else "Looking for your Mac", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            Text(if (empty) "Keep ${ProductName.DISPLAY} open on both devices and use the same Wi‑Fi network." else "Choose a nearby device to connect securely.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun PeerCard(peer: DiscoveredPeer, trusted: Boolean, onPair: () -> Unit, enabled: Boolean = true) {
    Card(
        onClick = onPair,
        enabled = enabled,
        shape = RoundedCornerShape(20.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(Modifier.padding(18.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(peer.deviceNameHint, fontWeight = FontWeight.SemiBold)
                Text(
                    when {
                        !enabled -> "Reset this phone's identity first"
                        trusted -> "Paired · tap to reconnect"
                        else -> "New device · tap to pair"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Text("›", style = MaterialTheme.typography.headlineSmall, color = MaterialTheme.colorScheme.primary)
        }
    }
}

@Composable
private fun TransferCard(transfer: FileTransferState, cancel: () -> Unit, retry: () -> Unit) {
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(Modifier.weight(1f)) {
                    Text(transfer.name, fontWeight = FontWeight.Medium, maxLines = 1)
                    Text(
                        compactTransferStatus(transfer),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                    )
                }
                when {
                    transfer.active -> TextButton(onClick = cancel) { Text("Cancel") }
                    transfer.retryable -> TextButton(onClick = retry) { Text("Retry") }
                }
            }
            val percent = transfer.progressPercent
            if (percent != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    androidx.compose.material3.LinearProgressIndicator(
                        progress = { percent / 100f },
                        modifier = Modifier.weight(1f).height(6.dp),
                        strokeCap = androidx.compose.ui.graphics.StrokeCap.Round,
                    )
                    Text("$percent%", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                }
            } else if (transfer.active) {
                androidx.compose.material3.LinearProgressIndicator(modifier = Modifier.fillMaxWidth().height(6.dp))
            }
        }
    }
}

private fun compactTransferStatus(transfer: FileTransferState): String = transfer.status
    .substringAfter(": ", transfer.status)
    .replace(Regex("^(Sending|Receiving)\\s+${Regex.escape(transfer.name)}:?\\s*"), "")
    .ifBlank { if (transfer.active) "Preparing…" else transfer.status }

@Composable
private fun ServiceCard(enabled: Boolean, title: String, detail: String, action: String, onClick: () -> Unit) {
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            InkStatusDot(if (enabled) InkStatus.CONNECTED else InkStatus.NOT_CONNECTED)
            Column(Modifier.weight(1f)) {
                Text(title, fontWeight = FontWeight.Medium)
                Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            TextButton(onClick = onClick) { Text(action) }
        }
    }
}

@Composable
private fun SectionTitle(value: String) = Text(value, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
