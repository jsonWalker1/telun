package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** BLE transport (Phase B1): admission, one link per device, bounded queue, adapter lifecycle. */
class BleLinkLimitsTest {
    @Test fun admissionRefusesTheNewcomerAtTheLimitAndNeverEvicts() {
        val admission = BleAdmission(maxConnections = 2)
        val a = admission.onConnected("a")!!
        val b = admission.onConnected("b")!!
        assertNull(admission.onConnected("c"))
        assertTrue(admission.isActive("a", a.token))
        assertTrue(admission.isActive("b", b.token))
        assertTrue(admission.onDisconnected("a", a.token))
        assertNotNull(admission.onConnected("c"))
    }

    @Test fun lateTimersAndCallbacksOfAnOlderConnectionNeverTouchANewerOne() {
        val admission = BleAdmission()
        val old = admission.onConnected("mac")!!
        val new = admission.onConnected("mac")!! // the same central reconnects
        assertFalse(admission.onAuthTimeout("mac", old.token))
        assertFalse(admission.onAuthenticated("mac", old.token))
        assertFalse(admission.onDisconnected("mac", old.token))
        assertTrue(admission.isActive("mac", new.token))
        assertTrue(admission.onAuthenticated("mac", new.token))
        assertFalse("an authenticated connection is not timed out", admission.onAuthTimeout("mac", new.token))
    }

    @Test fun anExpiredConnectionCannotAuthenticateLater() {
        val admission = BleAdmission()
        val c = admission.onConnected("x")!!
        assertTrue(admission.onAuthTimeout("x", c.token))
        assertFalse(admission.onAuthenticated("x", c.token))
        assertFalse(admission.isActive("x", c.token))
    }

    @Test fun defaultsAllowSeveralMacsAndCutAnUnauthenticatedClientAfterTenSeconds() {
        val admission = BleAdmission()
        assertEquals(4, admission.maxConnections) // test 6: two Macs on one phone, room for a household
        assertEquals(10_000L, admission.authTimeoutMs)
    }

    @Test fun severalTrustedMacsKeepIndependentLinksAndANewerLinkReplacesTheOlderOne() {
        val table = BleLinkTable<Any>()
        val macA = Any(); val macB = Any(); val macA2 = Any()
        assertNull(table.put("A", macA))
        assertNull(table.put("B", macB))
        assertEquals(setOf("A", "B"), table.deviceIds())
        assertSame(macA, table.put("A", macA2)) // Mac A reconnected after sleep: the old link is returned for closing
        assertFalse("a stale close never removes the newer link", table.remove("A", macA))
        assertSame(macA2, table.get("A"))
        assertSame(macB, table.get("B"))
        assertTrue(table.remove("A", macA2))
        assertEquals(setOf("B"), table.deviceIds())
        assertEquals(listOf(macB), table.takeAll())
        assertTrue(table.deviceIds().isEmpty())
    }

    @Test fun theQueueTakesAFrameWholeOrNotAtAll() {
        val queue = BleNotifyQueue(maxChunks = 4)
        assertTrue(queue.offerFrame(ByteArray(1_024), 512)) // 2 chunks
        assertFalse(queue.offerFrame(ByteArray(1_025), 512)) // 3 chunks do not fit: refused whole
        assertEquals(2, queue.size())
        assertEquals(1, queue.refusedFrames)
        assertTrue(queue.offerFrame(ByteArray(600), 512))
        assertEquals(4, queue.size())
        val first = queue.poll()!!
        queue.putBack(first)
        assertSame(first, queue.poll())
        assertEquals(128, BleNotifyQueue().maxChunks) // ~64 KB, four maximum-size frames
    }

    @Test fun theAdapterTearsDownOnceAndRestartsOnce() {
        val radio = BleRadio()
        assertEquals(BleRadio.Action.RESTART, radio.onAdapterState(BleRadio.STATE_ON)) // not started yet
        radio.started()
        assertEquals(BleRadio.Action.NONE, radio.onAdapterState(BleRadio.STATE_ON))
        assertEquals(BleRadio.Action.TEARDOWN, radio.onAdapterState(BleRadio.STATE_TURNING_OFF))
        assertEquals(BleRadio.Action.NONE, radio.onAdapterState(BleRadio.STATE_OFF))
        assertEquals(BleRadio.Action.NONE, radio.onAdapterState(BleRadio.STATE_TURNING_ON))
        assertEquals(BleRadio.Action.RESTART, radio.onAdapterState(BleRadio.STATE_ON))
    }

    @Test fun linkLossesAndRefusalsAreIncidentsButAttemptProgressIsNot() {
        listOf("link_lost", "peer_rejected", "auth_failed", "auth_timeout", "transport_error").forEach {
            assertTrue(it, BridgeyDiagnostics.isIncident("ble", it))
        }
        listOf("connection_opened", "auth_started", "authenticated", "link_test").forEach {
            assertFalse(it, BridgeyDiagnostics.isIncident("ble", it))
        }
    }

    @Test fun notifyStatsSeparateStackRefusalsMissingCallbacksAndFailures() {
        val stats = BleNotifyStats()
        stats.queued(3)
        stats.started(2, nowMs = 1_000)
        stats.busy()
        stats.started(1, nowMs = 1_010)
        stats.sent(success = true, nowMs = 1_020)
        stats.sent(success = false, nowMs = 1_030)
        stats.watchdogReleased()
        val snapshot = stats.snapshot(nowMs = 2_000, lastReceivedMs = 500, refusedFrames = 1)
        assertEquals(3, snapshot["maxQueue"])
        assertEquals(1, snapshot["queue"])
        assertEquals(2, snapshot["started"])
        assertEquals(1, snapshot["busy"])
        assertEquals(2, snapshot["sentCallbacks"])
        assertEquals(1, snapshot["failedCallbacks"])
        assertEquals(1, snapshot["watchdogReleases"])
        assertEquals(990L, snapshot["sinceStartedMs"])
        assertEquals(970L, snapshot["sinceSentCallbackMs"])
        assertEquals(1_500L, snapshot["sinceReceivedMs"])
        assertEquals(null, BleNotifyStats().snapshot(0, 0, 0)["sinceStartedMs"])
    }

    @Test fun theTransportIsOffByDefaultAndTheFlagPersists() {
        val preferences = InMemoryPreferences()
        val settings = BridgeySettings(preferences, "Phone")
        assertFalse(settings.state.value.bleTransportEnabled)
        settings.setBleTransportEnabled(true)
        assertTrue(settings.state.value.bleTransportEnabled)
        assertTrue(BridgeySettings(preferences, "Phone").state.value.bleTransportEnabled)
        settings.setBleTransportEnabled(false)
        assertFalse(BridgeySettings(preferences, "Phone").state.value.bleTransportEnabled)
    }
}
