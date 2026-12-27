package dev.telun.android

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * TLN-0037 (hardware report 2026-12-27: "Telun can't be turned off, it comes back right away"). Turned off, Telun stays off
 * until the user turns it on: opening the app, a tile or a share shows the off screen; Turn off is always reachable.
 */
class TelunOffTest {
    private val activity = AppSources.file("MainActivity.kt").readText()

    @Test fun openingTheAppNeverTurnsTelunOn() {
        val onCreate = activity.substringAfter("override fun onCreate(savedInstanceState: Bundle?)").substringBefore("setContent {\n            TelunTheme {\n                TelunApp(")
        assertTrue(onCreate.contains("if (!telun.isTelunEnabled) {"))
        assertEquals(1, Regex("""telun\.enableTelun\(\)""").findAll(onCreate).count()) // only behind the off screen's Turn on
        assertTrue(activity.contains("if (!(application as TelunApplication).isTelunEnabled) return recreate()"))
    }

    @Test fun turnOffIsAlwaysReachableAndAsksFirstInTheApp() {
        val service = AppSources.file("TelunConnectionService.kt").readText()
        assertTrue(service.contains("notification.addAction(android.R.drawable.ic_menu_close_clear_cancel, \"Turn off\", turnOff)"))
        assertFalse(service.contains("if (connectedDeviceId == null) notification.addAction("))
        assertTrue(activity.contains("item { UseTelunSwitch(onTurnOff) }"))
        assertTrue(activity.contains("title = { Text(\"Turn off \${ProductName.DISPLAY}?\") }"))
    }

    @Test fun theMainSwitchTileIsDeclaredAndTheMacIsToldOnTurnOff() {
        val manifest = File("src/main/AndroidManifest.xml").readText()
        assertTrue(manifest.contains("android:name=\".TelunPowerTileService\""))
        val coordinator = AppSources.file("PairingCoordinator.kt").readText()
        assertTrue(coordinator.contains("fun pause() {\n        announceOff()"))
        assertTrue(coordinator.contains("Message(kind = \"link.pause\", sessionId = it.id, status = \"off\")"))
    }
}
