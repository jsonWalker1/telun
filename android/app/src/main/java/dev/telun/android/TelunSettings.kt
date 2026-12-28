package dev.telun.android

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

enum class TelunFeature(val key: String, val title: String) {
    CLIPBOARD("clipboard", "Clipboard"),
    FILES("files", "File transfer"),
    NOTIFICATIONS("notifications", "Notification forwarding"),
    BATTERY("battery", "Battery status"),
    FIND_DEVICE("find_device", "Find Device"),
    PING("ping", "Ping"),
    LINKS("links", "Web links"),
    MEDIA("media", "Mac media controls"),
    CALLS("calls", "Calls from Mac"),
    PHOTO_SYNC("photo_sync", "Photo & video sync"),
    REMOTE_SCREEN_SHARE("remote_screen_share", "Remote Start from Trusted Mac"),
    KVM_INPUT("kvm_input", "Control from Mac"),
    STORAGE("storage", "Storage information"),
    MEMORY("memory", "Memory (RAM) information"),
    CPU("cpu", "CPU usage"),
    TEMPERATURE("temperature", "Temperature / thermal status"),
}

internal fun featureEnabledByLegacyPeer(feature: TelunFeature): Boolean =
    feature !in setOf(
        TelunFeature.CALLS,
        TelunFeature.PING,
        TelunFeature.LINKS,
        TelunFeature.MEDIA,
        TelunFeature.PHOTO_SYNC,
        TelunFeature.REMOTE_SCREEN_SHARE,
        TelunFeature.KVM_INPUT,
        TelunFeature.STORAGE,
        TelunFeature.MEMORY,
        TelunFeature.CPU,
        TelunFeature.TEMPERATURE,
    )

/** Features that default to OFF (opt-in) rather than Telun's usual default-on convenience
 *  features - anything that lets a peer trigger local device behavior, or sends the user's own data
 *  (Photo sync), without the user first having explicitly turned it on. */
private val OPT_IN_FEATURES = setOf(TelunFeature.REMOTE_SCREEN_SHARE, TelunFeature.KVM_INPUT, TelunFeature.PHOTO_SYNC)

data class TelunSettingsState(
    val deviceName: String,
    val globalFeatures: Map<TelunFeature, Boolean>,
    val deviceFeatures: Map<String, Map<TelunFeature, Boolean>>,
    val notificationApplications: Map<String, String>,
    val disabledNotificationPackages: Set<String>,
    val directCallsEnabled: Boolean,
    val syncExistingLibraryEnabled: Boolean,
    val pocketModeEnabled: Boolean,
    /** Clips the system marks sensitive (passwords) are never sent; on by default, can be turned off. */
    val refuseSensitiveClipboard: Boolean = true,
    /** 2FA codes (6-8 digits) go even while passwords are refused; off by default, the setup guide asks (owner 2026-12-28). */
    val allowTwoFactorCodes: Boolean = false,
    /** The user answered the setup guide's 2FA codes step (either way): it is not asked again. */
    val twoFactorCodesChosen: Boolean = false,
    /** Received PDFs and Office files open in Google's apps when no default is set (ux 2026-11-22). Off. */
    val openDocumentsInGoogleApps: Boolean = false,
    /** Which app "Show in Files" opens (user 2026-11-22): see [FilesApp]. */
    val filesApp: String = FilesApp.AUTO,
    /** Labs: the camera ring + island; needs the accessibility service. Off by default. */
    val cameraRingEnabled: Boolean = false,
    /** PROD-57: the quick-action tiles the user hid from the Mac cards (DeviceCommand names); Bluetooth only is hidden until added. */
    val hiddenQuickActions: Set<String> = TelunSettings.DEFAULT_HIDDEN_QUICK_ACTIONS,
    /** Labs (2026-11-23): the phone as the Mac's webcam; off, the Mac's requests are ignored. */
    val webcamEnabled: Boolean = false,
    /** Review 2026-11-24 (P1): the Macs Phone & Messages serves; a Mac paired later has no access. */
    val phoneAppsMacs: Set<String> = emptySet(),
    /** User 2026-11-23: a folder from a Mac stops at this size; 0 = no limit. */
    val folderLimitGb: Int = TelunSettings.DEFAULT_FOLDER_LIMIT_GB,
    val autoPocketDetectionEnabled: Boolean,
    /** Multi-device routing preference (no UI yet). Routing only: never identity or trust. */
    val deviceRoutingMode: DeviceRoutingMode = DeviceRoutingMode.SINGLE_ACTIVE,
    /**
     * The Mac the user chose for legacy single-peer features (screen sharing, Mac media controls,
     * Photo Sync, dropped files) when it is connected; set only by the user ("Use X for these
     * features"). Never phone alerts: those follow the attention Mac (Attention.kt).
     */
    val legacyFeaturesDeviceId: String? = null,
    /**
     * The Mac whose call requests may be placed as set (AS_SET, CallRequestGate.kt): the first Mac
     * that connected (the pre-attention rule, kept until direct calls get their own permission).
     * Never moved by attention or a reconnect.
     */
    val directCallDeviceId: String? = null,
    /** BLE transport: the authenticated BLE link behind the BLE control plane. On by default. */
    val bleTransportEnabled: Boolean = false,
) {
    /** Phone & Messages is on exactly while a Mac is allowed (one switch per Mac, no global one). */
    val phoneAppsEnabled: Boolean get() = phoneAppsMacs.isNotEmpty()
}

internal fun effectiveFeatureEnabled(
    globalEnabled: Boolean,
    deviceEnabled: Boolean?,
): Boolean = globalEnabled && deviceEnabled != false

internal fun effectiveFeatureAvailable(localEnabled: Boolean, remoteEnabled: Boolean): Boolean =
    localEnabled && remoteEnabled

class TelunSettings internal constructor(private val preferences: SharedPreferences, defaultDeviceName: String) {
    constructor(context: Context, defaultDeviceName: String) :
        this(context.getSharedPreferences("telun.settings", Context.MODE_PRIVATE), defaultDeviceName)

    private val mutableState = MutableStateFlow(load(defaultDeviceName))
    val state: StateFlow<TelunSettingsState> = mutableState.asStateFlow()

    fun setDeviceName(value: String) {
        val name = value.trim().take(64).ifBlank { "Android device" }
        preferences.edit().putString(KEY_DEVICE_NAME, name).apply()
        mutableState.value = mutableState.value.copy(deviceName = name)
    }

    fun setGlobal(feature: TelunFeature, enabled: Boolean) {
        if (enabled && !LabsBuild.offers(feature)) return   // REL-29
        preferences.edit().putBoolean("global.${feature.key}", enabled).apply()
        mutableState.value = mutableState.value.copy(
            globalFeatures = mutableState.value.globalFeatures + (feature to enabled),
        )
    }

    fun setForDevice(deviceId: String, feature: TelunFeature, enabled: Boolean) {
        if (enabled && !LabsBuild.offers(feature)) return   // REL-29
        preferences.edit().putBoolean("device.$deviceId.${feature.key}", enabled).apply()
        val current = mutableState.value.deviceFeatures[deviceId].orEmpty() + (feature to enabled)
        mutableState.value = mutableState.value.copy(
            deviceFeatures = mutableState.value.deviceFeatures + (deviceId to current),
        )
    }

    fun isEnabled(feature: TelunFeature, deviceId: String?): Boolean {
        if (!LabsBuild.offers(feature)) return false   // REL-29: a release build never turns KVM or Remote Start on, whatever an old setting says
        val snapshot = mutableState.value
        return effectiveFeatureEnabled(
            globalEnabled = snapshot.globalFeatures[feature] != false,
            deviceEnabled = deviceId?.let { snapshot.deviceFeatures[it]?.get(feature) },
        )
    }

    @Synchronized
    fun observeNotificationApplication(packageName: String, applicationName: String) {
        val safePackage = packageName.take(256)
        val safeName = applicationName.take(128)
        if (safePackage.isBlank() || safeName.isBlank() || mutableState.value.notificationApplications[safePackage] == safeName) return
        preferences.edit().putString("$KEY_NOTIFICATION_APPLICATION_PREFIX$safePackage", safeName).apply()
        mutableState.value = mutableState.value.copy(
            notificationApplications = mutableState.value.notificationApplications + (safePackage to safeName),
        )
    }

    @Synchronized
    fun setNotificationApplicationEnabled(packageName: String, enabled: Boolean) {
        if (!mutableState.value.notificationApplications.containsKey(packageName)) return
        val disabled = if (enabled) {
            mutableState.value.disabledNotificationPackages - packageName
        } else {
            mutableState.value.disabledNotificationPackages + packageName
        }
        preferences.edit().putStringSet(KEY_DISABLED_NOTIFICATION_PACKAGES, disabled).apply()
        mutableState.value = mutableState.value.copy(disabledNotificationPackages = disabled)
    }

    @Synchronized
    fun isNotificationApplicationEnabled(packageName: String): Boolean =
        packageName !in mutableState.value.disabledNotificationPackages

    fun setDirectCallsEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_DIRECT_CALLS_ENABLED, enabled).apply()
        mutableState.value = mutableState.value.copy(directCallsEnabled = enabled)
    }

    /**
     * Multi-Mac attention, Phase 2 (spec R-T1): whether claims from a Mac may move phone alerts to it.
     * On by default; off leaves only the fallback and the manual choice. Not part of the state flow: the
     * attention tracker reads it at start and the coordinator writes it.
     */
    var attentionAutoSwitching: Boolean
        get() = preferences.getBoolean(KEY_ATTENTION_AUTO_SWITCHING, true)
        set(value) {
            preferences.edit().putBoolean(KEY_ATTENTION_AUTO_SWITCHING, value).apply()
        }

    fun setSyncExistingLibraryEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_SYNC_EXISTING_LIBRARY, enabled).apply()
        mutableState.value = mutableState.value.copy(syncExistingLibraryEnabled = enabled)
    }

    fun setPocketModeEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_POCKET_MODE_ENABLED, enabled).apply()
        mutableState.value = mutableState.value.copy(pocketModeEnabled = enabled)
        if (!enabled) setAutoPocketDetectionEnabled(false)
    }

    fun setWebcamEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_WEBCAM_ENABLED, enabled).apply()
        mutableState.value = mutableState.value.copy(webcamEnabled = enabled)
    }

    @Synchronized // S4: never races removeDevice into keeping a grant
    fun setPhoneAppsMac(deviceId: String, allowed: Boolean) {
        val macs = mutableState.value.phoneAppsMacs.let { if (allowed) it + deviceId else it - deviceId }
        // The old global switch is gone for good: a stale "off" must not hide a grant made now.
        preferences.edit().putStringSet(KEY_PHONE_APPS_MACS, macs).remove(KEY_PHONE_APPS_ENABLED).apply()
        mutableState.value = mutableState.value.copy(phoneAppsMacs = macs)
    }

    fun setFolderLimitGb(gb: Int) {
        val value = gb.takeIf { it in FOLDER_LIMIT_CHOICES_GB } ?: DEFAULT_FOLDER_LIMIT_GB
        preferences.edit().putInt(KEY_FOLDER_LIMIT_GB, value).apply()
        mutableState.value = mutableState.value.copy(folderLimitGb = value)
    }

    /** PROD-57: show or hide one quick-action tile on the Mac cards. */
    fun setQuickActionShown(name: String, shown: Boolean) {
        val hidden = if (shown) mutableState.value.hiddenQuickActions - name else mutableState.value.hiddenQuickActions + name
        preferences.edit().putStringSet(KEY_HIDDEN_QUICK_ACTIONS, hidden).apply()
        mutableState.value = mutableState.value.copy(hiddenQuickActions = hidden)
    }

    fun setCameraRingEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_CAMERA_RING_ENABLED, enabled).apply()
        mutableState.value = mutableState.value.copy(cameraRingEnabled = enabled)
    }

    fun setFilesApp(app: String) {
        preferences.edit().putString(KEY_FILES_APP, app).apply()
        mutableState.value = mutableState.value.copy(filesApp = app)
    }

    fun setOpenDocumentsInGoogleApps(open: Boolean) {
        preferences.edit().putBoolean(KEY_GOOGLE_DOCUMENT_APPS, open).apply()
        mutableState.value = mutableState.value.copy(openDocumentsInGoogleApps = open)
    }

    /** The Received screen offers Google's apps once, the first time the picker would appear. */
    var googleAppsOffered: Boolean
        get() = preferences.getBoolean(KEY_GOOGLE_APPS_OFFERED, false)
        set(value) { preferences.edit().putBoolean(KEY_GOOGLE_APPS_OFFERED, value).apply() }

    fun setRefuseSensitiveClipboard(refuse: Boolean) {
        preferences.edit().putBoolean(KEY_REFUSE_SENSITIVE_CLIPBOARD, refuse).apply()
        mutableState.value = mutableState.value.copy(refuseSensitiveClipboard = refuse)
    }

    /** Also the setup guide's answer: either value counts as chosen. */
    fun setAllowTwoFactorCodes(allow: Boolean) {
        preferences.edit().putBoolean(KEY_ALLOW_TWO_FACTOR_CODES, allow).putBoolean(KEY_TWO_FACTOR_CODES_CHOSEN, true).apply()
        mutableState.value = mutableState.value.copy(allowTwoFactorCodes = allow, twoFactorCodesChosen = true)
    }

    fun setAutoPocketDetectionEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_AUTO_POCKET_DETECTION_ENABLED, enabled).apply()
        mutableState.value = mutableState.value.copy(autoPocketDetectionEnabled = enabled)
    }

    fun setDeviceRoutingMode(mode: DeviceRoutingMode) {
        preferences.edit().putString(KEY_ROUTING_MODE, mode.key).apply()
        mutableState.value = mutableState.value.copy(deviceRoutingMode = mode)
    }

    /** Off until the user turns it on (setup wizard, Settings); the debug test receiver can turn it off (and on again). */
    fun setBleTransportEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_BLE_TRANSPORT_ENABLED, enabled).apply()
        mutableState.value = mutableState.value.copy(bleTransportEnabled = enabled)
    }

    @Synchronized
    fun setLegacyFeaturesDevice(deviceId: String?) {
        if (mutableState.value.legacyFeaturesDeviceId == deviceId) return
        preferences.edit().putString(KEY_LEGACY_FEATURES_DEVICE_ID, deviceId).apply()
        mutableState.value = mutableState.value.copy(legacyFeaturesDeviceId = deviceId)
    }

    @Synchronized
    fun setDirectCallDevice(deviceId: String?) {
        if (mutableState.value.directCallDeviceId == deviceId) return
        preferences.edit().putString(KEY_DIRECT_CALL_DEVICE_ID, deviceId).apply()
        mutableState.value = mutableState.value.copy(directCallDeviceId = deviceId)
    }

    /**
     * One-time (per-Mac grant, 2026-11-24): an install that had Phone & Messages on before the grant
     * existed keeps working for the Mac it used (the former preferred Mac, now [directCallDeviceId],
     * else its only Mac); with several Macs and none of them that Mac, nothing is allowed and the
     * user chooses.
     */
    @Synchronized
    fun migratePhoneAppsMacs(trustedDeviceIds: Set<String>) {
        if (preferences.contains(KEY_PHONE_APPS_MACS)) return
        val macs = phoneAppsMacsAfterUpdate(preferences.getBoolean(KEY_PHONE_APPS_ENABLED, false), mutableState.value.directCallDeviceId, trustedDeviceIds)
        // The old global switch is gone for good: a stale "off" must not hide a grant made now.
        preferences.edit().putStringSet(KEY_PHONE_APPS_MACS, macs).remove(KEY_PHONE_APPS_ENABLED).apply()
        mutableState.value = mutableState.value.copy(phoneAppsMacs = macs)
    }

    /**
     * N4: removes everything this phone stores for [deviceId] in this file, in one `commit()`: every
     * `device.<id>.*` grant (KVM input, remote screen share, …; by prefix, not by the current feature list, so a
     * grant of a feature removed from the app cannot survive), the BLE capability record, the Phone & Messages
     * grant, and the routing preference. The in-memory state is cleared whatever the commit returned, so the
     * running process never keeps a permission it was asked to revoke. True only when the commit succeeded and a
     * re-read finds nothing left; false means a restart could bring the old values back (the caller keeps its
     * revocation entry and retries).
     */
    @Synchronized
    fun removeDevice(deviceId: String): Boolean {
        if (!isSupportedDeviceId(deviceId)) return false // never delete by a key that cannot be parsed back (A-1)
        val editor = preferences.edit()
        preferences.all.keys.filter { ownsKey(it, deviceId) }.forEach { editor.remove(it) }
        preferences.getStringSet(KEY_PHONE_APPS_MACS, null)?.let { stored ->
            editor.putStringSet(KEY_PHONE_APPS_MACS, stored.filterNot { sameDevice(it, deviceId) }.toSet()) // Forget ends the grant
        }
        // Routing references to the device: the Mac for legacy features, the Mac for direct calls, and the
        // pre-attention "preferred Mac" for as long as the migration key can still exist.
        referenceKeys.filter { referencesDevice(it, deviceId) }.forEach { editor.remove(it) }
        val committed = editor.commit()
        val state = mutableState.value
        mutableState.value = state.copy(
            deviceFeatures = state.deviceFeatures.filterKeys { !sameDevice(it, deviceId) },
            phoneAppsMacs = state.phoneAppsMacs.filterNot { sameDevice(it, deviceId) }.toSet(),
            legacyFeaturesDeviceId = state.legacyFeaturesDeviceId?.takeUnless { sameDevice(it, deviceId) },
            directCallDeviceId = state.directCallDeviceId?.takeUnless { sameDevice(it, deviceId) },
        )
        return committed && !hasDeviceState(deviceId)
    }

    /** Ids of every device this file holds ANYTHING for, with or without a pin (a pin may be gone while its grants remain). Recovery only. */
    internal fun allDeviceIds(): Set<String> {
        val ids = mutableSetOf<String>()
        preferences.all.keys.forEach { key ->
            when {
                key.startsWith("device.") -> ids += key.removePrefix("device.").substringBefore('.')
                key.startsWith(KEY_LINK_CAPABILITIES_PREFIX) && key.endsWith(KEY_LINK_CAPABILITIES_SUFFIX) -> ids += key.removePrefix(KEY_LINK_CAPABILITIES_PREFIX).removeSuffix(KEY_LINK_CAPABILITIES_SUFFIX)
            }
        }
        ids += preferences.getStringSet(KEY_PHONE_APPS_MACS, null).orEmpty()
        referenceKeys.forEach { key -> preferences.getString(key, null)?.let { ids += it } }
        return ids
    }

    /**
     * Recovery of the revocation ledger (C2.8, F3): removes EVERY per-device grant, record and routing reference, whether or not a pin still exists for its id, so a device that is
     * paired again later (under the same id) inherits nothing. One commit; the in-memory state is cleared whatever it returned. True only when a re-read finds nothing left.
     */
    @Synchronized
    internal fun removeAllDeviceState(): Boolean {
        val editor = preferences.edit()
        preferences.all.keys.filter { it.startsWith("device.") || (it.startsWith(KEY_LINK_CAPABILITIES_PREFIX) && it.endsWith(KEY_LINK_CAPABILITIES_SUFFIX)) }.forEach { editor.remove(it) }
        editor.remove(KEY_PHONE_APPS_MACS)
        referenceKeys.forEach { editor.remove(it) }
        val committed = editor.commit()
        mutableState.value = mutableState.value.copy(deviceFeatures = emptyMap(), phoneAppsMacs = emptySet(), legacyFeaturesDeviceId = null, directCallDeviceId = null)
        return committed && allDeviceIds().isEmpty()
    }

    /** True when the file still holds a grant, record or reference for [deviceId] (verification after [removeDevice]). */
    fun hasDeviceState(deviceId: String): Boolean =
        preferences.all.keys.any { ownsKey(it, deviceId) } ||
            preferences.getStringSet(KEY_PHONE_APPS_MACS, null).orEmpty().any { sameDevice(it, deviceId) } ||
            referenceKeys.any { referencesDevice(it, deviceId) }

    /** The keys that hold ONE device id as a routing reference (not a per-device record). */
    private val referenceKeys get() = listOf(KEY_LEGACY_FEATURES_DEVICE_ID, KEY_DIRECT_CALL_DEVICE_ID, KEY_PREFERRED_DEVICE_ID)

    private fun referencesDevice(key: String, deviceId: String): Boolean =
        preferences.getString(key, null)?.let { sameDevice(it, deviceId) } == true

    /** `device.<id>.<anything>` and `link.<id>.capabilities` belong to the device. */
    private fun ownsKey(key: String, deviceId: String): Boolean = when {
        key.startsWith("device.") -> sameDevice(key.removePrefix("device.").substringBefore('.'), deviceId)
        key.startsWith(KEY_LINK_CAPABILITIES_PREFIX) && key.endsWith(KEY_LINK_CAPABILITIES_SUFFIX) ->
            sameDevice(key.removePrefix(KEY_LINK_CAPABILITIES_PREFIX).removeSuffix(KEY_LINK_CAPABILITIES_SUFFIX), deviceId)
        else -> false
    }

    /** BLE CONTROL PLANE (D1): each peer's last-session capabilities, encoded (BleControlPlane.kt). */
    internal fun linkCapabilityRecords(): Map<String, String> = preferences.all.mapNotNull { (key, value) ->
        if (!key.startsWith(KEY_LINK_CAPABILITIES_PREFIX) || !key.endsWith(KEY_LINK_CAPABILITIES_SUFFIX) || value !is String) {
            return@mapNotNull null
        }
        val deviceId = key.removePrefix(KEY_LINK_CAPABILITIES_PREFIX).removeSuffix(KEY_LINK_CAPABILITIES_SUFFIX)
        if (deviceId.isBlank()) null else deviceId to value
    }.toMap()

    internal fun saveLinkCapabilityRecord(deviceId: String, encoded: String) {
        preferences.edit().putString(linkCapabilitiesKey(deviceId), encoded).apply()
    }

    internal fun removeLinkCapabilityRecord(deviceId: String) {
        preferences.edit().remove(linkCapabilitiesKey(deviceId)).apply()
    }

    private fun linkCapabilitiesKey(deviceId: String) = "$KEY_LINK_CAPABILITIES_PREFIX$deviceId$KEY_LINK_CAPABILITIES_SUFFIX"

    /**
     * Multi-Mac attention (2026-11-30): the former preferred Mac stops routing anything. Its value
     * survives only as the direct-call Mac (AS_SET), the one thing it still decided that attention
     * must not inherit (security review A1); the stored preference is then removed.
     */
    private fun migratePreferredDevice() {
        if (!preferences.contains(KEY_PREFERRED_DEVICE_ID) && !preferences.contains(KEY_PREFERRED_MIGRATED)) return
        val editor = preferences.edit()
        val preferred = preferences.getString(KEY_PREFERRED_DEVICE_ID, null)
        if (preferred != null && !preferences.contains(KEY_DIRECT_CALL_DEVICE_ID)) editor.putString(KEY_DIRECT_CALL_DEVICE_ID, preferred)
        editor.remove(KEY_PREFERRED_DEVICE_ID).remove(KEY_PREFERRED_MIGRATED).apply()
    }

    private fun load(defaultDeviceName: String): TelunSettingsState {
        migratePreferredDevice()
        val globals = TelunFeature.entries.associateWith {
            preferences.getBoolean("global.${it.key}", it !in OPT_IN_FEATURES)
        }
        val perDevice = mutableMapOf<String, MutableMap<TelunFeature, Boolean>>()
        preferences.all.forEach { (key, value) ->
            if (!key.startsWith("device.") || value !is Boolean) return@forEach
            TelunFeature.entries.firstOrNull { key.endsWith(".${it.key}") }?.let { feature ->
                val deviceId = key.removePrefix("device.").removeSuffix(".${feature.key}")
                if (deviceId.isNotBlank()) perDevice.getOrPut(deviceId, ::mutableMapOf)[feature] = value
            }
        }
        val notificationApplications = preferences.all.mapNotNull { (key, value) ->
            if (!key.startsWith(KEY_NOTIFICATION_APPLICATION_PREFIX) || value !is String) return@mapNotNull null
            val packageName = key.removePrefix(KEY_NOTIFICATION_APPLICATION_PREFIX)
            if (packageName.isBlank() || value.isBlank()) null else packageName to value
        }.toMap()
        return TelunSettingsState(
            deviceName = preferences.getString(KEY_DEVICE_NAME, null) ?: defaultDeviceName,
            globalFeatures = globals,
            deviceFeatures = perDevice,
            notificationApplications = notificationApplications,
            disabledNotificationPackages = preferences.getStringSet(KEY_DISABLED_NOTIFICATION_PACKAGES, emptySet()).orEmpty(),
            directCallsEnabled = preferences.getBoolean(KEY_DIRECT_CALLS_ENABLED, false),
            syncExistingLibraryEnabled = preferences.getBoolean(KEY_SYNC_EXISTING_LIBRARY, false),
            pocketModeEnabled = preferences.getBoolean(KEY_POCKET_MODE_ENABLED, false),
            refuseSensitiveClipboard = preferences.getBoolean(KEY_REFUSE_SENSITIVE_CLIPBOARD, true),
            allowTwoFactorCodes = preferences.getBoolean(KEY_ALLOW_TWO_FACTOR_CODES, false),
            twoFactorCodesChosen = preferences.getBoolean(KEY_TWO_FACTOR_CODES_CHOSEN, false),
            openDocumentsInGoogleApps = preferences.getBoolean(KEY_GOOGLE_DOCUMENT_APPS, false),
            filesApp = preferences.getString(KEY_FILES_APP, FilesApp.AUTO) ?: FilesApp.AUTO,
            cameraRingEnabled = preferences.getBoolean(KEY_CAMERA_RING_ENABLED, false),
            hiddenQuickActions = preferences.getStringSet(KEY_HIDDEN_QUICK_ACTIONS, DEFAULT_HIDDEN_QUICK_ACTIONS).orEmpty().toSet(),
            webcamEnabled = preferences.getBoolean(KEY_WEBCAM_ENABLED, false),
            // One-switch model (2026-12-25): "on" is "a Mac is allowed". The old global switch, if the user had it
            // off, still means nobody is served.
            phoneAppsMacs = if (preferences.contains(KEY_PHONE_APPS_ENABLED) && !preferences.getBoolean(KEY_PHONE_APPS_ENABLED, false)) emptySet()
                else preferences.getStringSet(KEY_PHONE_APPS_MACS, emptySet()).orEmpty().toSet(),
            folderLimitGb = preferences.getInt(KEY_FOLDER_LIMIT_GB, DEFAULT_FOLDER_LIMIT_GB)
                .takeIf { it in FOLDER_LIMIT_CHOICES_GB } ?: DEFAULT_FOLDER_LIMIT_GB,
            autoPocketDetectionEnabled = preferences.getBoolean(KEY_AUTO_POCKET_DETECTION_ENABLED, false),
            deviceRoutingMode = DeviceRoutingMode.fromKey(preferences.getString(KEY_ROUTING_MODE, null)),
            legacyFeaturesDeviceId = preferences.getString(KEY_LEGACY_FEATURES_DEVICE_ID, null),
            directCallDeviceId = preferences.getString(KEY_DIRECT_CALL_DEVICE_ID, null),
            bleTransportEnabled = preferences.getBoolean(KEY_BLE_TRANSPORT_ENABLED, false),
        )
    }

    companion object {
        private const val KEY_DEVICE_NAME = "device_name"
        private const val KEY_NOTIFICATION_APPLICATION_PREFIX = "notification.application."
        private const val KEY_LINK_CAPABILITIES_PREFIX = "link."
        private const val KEY_LINK_CAPABILITIES_SUFFIX = ".capabilities"
        private const val KEY_DISABLED_NOTIFICATION_PACKAGES = "notification.disabled_packages"
        private const val KEY_DIRECT_CALLS_ENABLED = "calls.direct_enabled"
        private const val KEY_SYNC_EXISTING_LIBRARY = "photo_sync.include_existing_library"
        private const val KEY_POCKET_MODE_ENABLED = "pocket_mode.enabled"
        private const val KEY_ATTENTION_AUTO_SWITCHING = "attention.auto_switching"
        private const val KEY_REFUSE_SENSITIVE_CLIPBOARD = "clipboard.refuse_sensitive"
        private const val KEY_ALLOW_TWO_FACTOR_CODES = "clipboard.allow_two_factor_codes"
        private const val KEY_TWO_FACTOR_CODES_CHOSEN = "clipboard.two_factor_codes_chosen"
        private const val KEY_GOOGLE_DOCUMENT_APPS = "files.google_document_apps"
        private const val KEY_FILES_APP = "files.files_app"
        private const val KEY_GOOGLE_APPS_OFFERED = "files.google_apps_offered"
        private const val KEY_CAMERA_RING_ENABLED = "camera_ring.enabled"
        private const val KEY_HIDDEN_QUICK_ACTIONS = "quick_actions.hidden"
        val DEFAULT_HIDDEN_QUICK_ACTIONS: Set<String> = setOf("BLUETOOTH_ONLY")
        private const val KEY_WEBCAM_ENABLED = "labs.webcam.enabled"
        private const val KEY_PHONE_APPS_ENABLED = "labs.phoneApps.enabled"
        private const val KEY_PHONE_APPS_MACS = "labs.phoneApps.macs"
        private const val KEY_FOLDER_LIMIT_GB = "files.folder.limit.gb"
        const val DEFAULT_FOLDER_LIMIT_GB = 5
        /** The choices in Settings ▸ General; 0 = no limit. */
        val FOLDER_LIMIT_CHOICES_GB = listOf(1, 5, 10, 25, 0)
        private const val KEY_AUTO_POCKET_DETECTION_ENABLED = "pocket_mode.auto_detection_enabled"
        private const val KEY_ROUTING_MODE = "routing.mode"
        private const val KEY_BLE_TRANSPORT_ENABLED = "transport.ble.enabled"
        // Pre-attention "preferred Mac": read once by migratePreferredDevice(), then removed.
        private const val KEY_PREFERRED_DEVICE_ID = "routing.preferred_device_id"
        private const val KEY_PREFERRED_MIGRATED = "routing.preferred_migrated"
        private const val KEY_LEGACY_FEATURES_DEVICE_ID = "routing.legacy_features_device_id"
        private const val KEY_DIRECT_CALL_DEVICE_ID = "calls.direct_call_device_id"
    }
}

/** [TelunSettings.migratePhoneAppsMacs]: who keeps Phone & Messages after the update. */
internal fun phoneAppsMacsAfterUpdate(enabled: Boolean, preferred: String?, trusted: Set<String>): Set<String> = when {
    !enabled -> emptySet()
    preferred != null && preferred in trusted -> setOf(preferred)
    trusted.size == 1 -> trusted
    else -> emptySet()
}
