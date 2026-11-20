package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DirectShareTargetsTest {
    @Test
    fun shortcutIdRoundTripsToTheDevice() {
        assertEquals("mac-1", DirectShareTargets.deviceId(DirectShareTargets.shortcutId("mac-1")))
    }

    @Test
    fun foreignOrMissingShortcutIdsSendNowhere() {
        assertNull(DirectShareTargets.deviceId(null))
        assertNull(DirectShareTargets.deviceId("compose"))
    }
}
