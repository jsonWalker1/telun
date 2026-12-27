package dev.telun.android

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Regression (HW1, 2026-10-04): the Web Handoff accessibility service started the connection
 * foreground service while Telun was turned off; the service stopped itself without calling
 * startForeground() and Android crashed the app. Starting and running share one rule.
 */
class ConnectionServiceStartTest {
    @Test fun startsOnlyWhenTelunIsOnForThePrimaryUser() {
        assertTrue(shouldStartConnectionService(isPrimaryUser = true, isTelunEnabled = true))
        assertFalse(shouldStartConnectionService(isPrimaryUser = true, isTelunEnabled = false))
        assertFalse(shouldStartConnectionService(isPrimaryUser = false, isTelunEnabled = true))
        assertFalse(shouldStartConnectionService(isPrimaryUser = false, isTelunEnabled = false))
    }

    /** Audit 2026-12-26 C-15 / C-18: a reboot and an app update restart it, under the same rule as every other caller. */
    @Test fun aRebootOrAnUpdateRestartsItOnlyUnderTheSameRule() {
        for (action in listOf("android.intent.action.BOOT_COMPLETED", "android.intent.action.MY_PACKAGE_REPLACED")) {
            assertTrue(shouldRestartConnectionService(action, isPrimaryUser = true, isTelunEnabled = true))
            assertFalse(shouldRestartConnectionService(action, isPrimaryUser = true, isTelunEnabled = false))
            assertFalse(shouldRestartConnectionService(action, isPrimaryUser = false, isTelunEnabled = true))
        }
        assertFalse(shouldRestartConnectionService("android.intent.action.PACKAGE_REPLACED", isPrimaryUser = true, isTelunEnabled = true))
        assertFalse(shouldRestartConnectionService(null, isPrimaryUser = true, isTelunEnabled = true))
    }

    @Test fun theManifestDeliversBothRestartActionsToTheReceiver() {
        val manifest = java.io.File("src/main/AndroidManifest.xml").readText()
        val receiver = Regex("""<receiver android:name="\.BootCompletedReceiver".*?</receiver>""", RegexOption.DOT_MATCHES_ALL).find(manifest)!!.value
        for (action in connectionServiceRestartActions) assertTrue(action, receiver.contains("""<action android:name="$action" />"""))
    }
}
