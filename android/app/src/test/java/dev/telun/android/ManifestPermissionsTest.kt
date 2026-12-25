package dev.telun.android

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class ManifestPermissionsTest {
    @Test
    fun manifestDeclaresOnlyRequiredPermissions() {
        val manifest = File("src/main/AndroidManifest.xml").readText()
        val declared = Regex("""<uses-permission android:name="([^"]+)"""")
            .findAll(manifest)
            .map { it.groupValues[1] }
            .toSet()

        assertEquals(
            setOf(
                "android.permission.INTERNET",
                // QR Pairing v1: the in-app pairing-code scanner only (docs/QR_PAIRING_V1.md §10.2).
                "android.permission.CAMERA",
                "android.permission.ACCESS_NETWORK_STATE",
                "android.permission.WAKE_LOCK",
                // Asked once after pairing: keeps Samsung's Freecess from freezing the connection.
                "android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS",
                "android.permission.CHANGE_WIFI_MULTICAST_STATE",
                "android.permission.POST_NOTIFICATIONS",
                // Android 16 Live Updates for file transfers (normal permission, 2026-11-21).
                "android.permission.POST_PROMOTED_NOTIFICATIONS",
                "android.permission.FOREGROUND_SERVICE",
                "android.permission.FOREGROUND_SERVICE_CONNECTED_DEVICE",
                // Webcam POC (2026-11-22): the camera-type service, started from a tap only. In the security backlog.
                "android.permission.FOREGROUND_SERVICE_CAMERA",
                "android.permission.CALL_PHONE",
                // Labs, Phone & Messages on the Mac (2026-11-23): runtime-asked only when turned on.
                "android.permission.READ_CONTACTS",
                "android.permission.READ_CALL_LOG",
                "android.permission.READ_SMS",
                "android.permission.SEND_SMS",
                "android.permission.READ_PHONE_STATE",
                "android.permission.ANSWER_PHONE_CALLS",
                "android.permission.READ_MEDIA_IMAGES",
                "android.permission.READ_MEDIA_VIDEO",
                "android.permission.READ_EXTERNAL_STORAGE",
                "android.permission.RECEIVE_BOOT_COMPLETED",
                // BLE control plane: the authenticated BLE link to a paired Mac ("Nearby devices" on 12+, D2).
                "android.permission.BLUETOOTH_ADVERTISE",
                "android.permission.BLUETOOTH_CONNECT",
            ),
            declared,
        )
    }

    /** REL-29 (owner 2026-12-20): KVM and screen share are Labs only; their components live in src/debug/AndroidManifest.xml. */
    @Test
    fun mainManifestHasNoKvmOrScreenShareComponents() {
        val manifest = File("src/main/AndroidManifest.xml").readText()
        listOf(
            "TelunAccessibilityService", "TelunInputMethodService", "ScreenCaptureService",
            "WRITE_SECURE_SETTINGS", "FOREGROUND_SERVICE_MEDIA_PROJECTION", "SYSTEM_ALERT_WINDOW", "ACCESS_NOTIFICATION_POLICY",
            "mediaProjection", "BIND_INPUT_METHOD",
        ).forEach { assertFalse("$it must not be in the main manifest", manifest.contains(it)) }
    }
}
