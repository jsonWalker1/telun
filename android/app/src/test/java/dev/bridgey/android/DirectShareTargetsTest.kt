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

    @Test
    fun aConnectedMacIsRankedFirst() {
        val devices = listOf(TrustedDevice("a", "Work"), TrustedDevice("b", "Home"), TrustedDevice("c", "Old"))
        assertEquals(listOf("b", "a", "c"), DirectShareTargets.ordered(devices, setOf("b")).map { it.id })
        assertEquals(listOf("a", "b", "c"), DirectShareTargets.ordered(devices, emptySet()).map { it.id })
    }
}
