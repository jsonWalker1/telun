package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** BLE transport (Phase B1): admission, one link per device, bounded queue, adapter lifecycle. */
class BleLinkLimitsTest {
    /** Audit 2026-12-26 C-14: a failed advertising start is retried, never given up, at most once a minute. */
    @Test fun aFailedAdvertisingStartIsRetriedWithABackoffThatStopsAtAMinute() {
        assertEquals(listOf(2_000L, 4_000L, 8_000L, 16_000L, 32_000L, 60_000L, 60_000L), (0..6).map(::bleAdvertiseRetryDelayMs))
        assertEquals(2_000L, bleAdvertiseRetryDelayMs(-1))
        assertEquals(60_000L, bleAdvertiseRetryDelayMs(Int.MAX_VALUE))
        val source = AppSources.file("BlePeripheral.kt").readText()
        assertTrue(source.contains("later(delayMs) { startAdvertising(server) }"))
        assertFalse(source.contains("""?: return record("advertising", "failed""""))
    }

    /** Audit C-25: a busy stack is retried with a backoff up to 200 ms, one retry at a time, not every 5 ms. */
    @Test fun aBusyNotificationIsRetriedWithABackoffOneAtATime() {
        assertEquals(listOf(5L, 10L, 20L, 40L, 80L, 160L, 200L, 200L), (0..7).map(::bleBusyRetryDelayMs))
        val source = AppSources.file("BlePeripheral.kt").readText()
        assertTrue(source.contains("if (connection.busyRetryScheduled) null"))
        assertFalse(source.contains("later(5) { pump(connection) }"))
    }

    @Test fun admissionRefusesTheNewcomerWhenNoUnauthenticatedConnectionIsOldEnough() {
        val admission = BleAdmission(maxConnections = 2)
        val a = admission.onConnected("a", 1_000)!!
        val b = admission.onConnected("b", 2_000)!!
        assertNull(admission.onConnected("c", 3_000))
        assertTrue(admission.isActive("a", a.token))
        assertTrue(admission.isActive("b", b.token))
        assertTrue(admission.onDisconnected("a", a.token))
        assertNotNull(admission.onConnected("c", 4_000))
    }

    @Test fun lateTimersAndCallbacksOfAnOlderConnectionNeverTouchANewerOne() {
        val admission = BleAdmission()
        val old = admission.onConnected("mac", 1_000)!!
        val new = admission.onConnected("mac", 2_000)!! // the same central reconnects
        assertFalse(admission.onAuthTimeout("mac", old.token))
        assertFalse(admission.onAuthenticated("mac", old.token))
        assertFalse(admission.onDisconnected("mac", old.token))
        assertTrue(admission.isActive("mac", new.token))
        assertTrue(admission.onAuthenticated("mac", new.token))
        assertFalse("an authenticated connection is not timed out", admission.onAuthTimeout("mac", new.token))
    }

    @Test fun anExpiredConnectionCannotAuthenticateLater() {
        val admission = BleAdmission()
        val c = admission.onConnected("x", 1_000)!!
        assertTrue(admission.onAuthTimeout("x", c.token))
        assertFalse(admission.onAuthenticated("x", c.token))
        assertFalse(admission.isActive("x", c.token))
    }

    @Test fun defaultsAllowSeveralMacsAndCutAnUnauthenticatedClientAfterTenSeconds() {
        val admission = BleAdmission()
        assertEquals(4, admission.maxConnections) // test 6: two Macs on one phone, room for a household
        assertEquals(10_000L, admission.authTimeoutMs)
        assertEquals(3_000L, admission.minEvictAgeMs)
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
            assertTrue(it, TelunDiagnostics.isIncident("ble", it))
        }
        listOf("connection_opened", "auth_started", "authenticated", "link_test").forEach {
            assertFalse(it, TelunDiagnostics.isIncident("ble", it))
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

    @Test fun evictsOldestUnauthenticatedAfterMinAge() {
        val admission = BleAdmission(maxConnections = 2, minEvictAgeMs = 1_000)
        val a = admission.onConnected("a", 1_000)!!
        val b = admission.onConnected("b", 2_000)!!

        // c should evict a, because a is oldest and unauthenticated
        val c = admission.onConnected("c", 3_500)!!

        assertNotNull(c)
        assertEquals("c", c.key)
        assertNotNull(c.evicted)
        assertEquals("a", c.evicted?.key)
        assertEquals(a.token, c.evicted?.token)

        assertTrue(admission.isActive("b", b.token))
        assertTrue(admission.isActive("c", c.token))
        assertFalse(admission.isActive("a", a.token))
    }

    @Test fun doesNotEvictAuthenticatedConnection() {
        val admission = BleAdmission(maxConnections = 2, minEvictAgeMs = 1_000)
        val a = admission.onConnected("a", 1_000)!!
        assertTrue(admission.onAuthenticated("a", a.token))
        val b = admission.onConnected("b", 2_000)!!

        // c should evict b, NOT a, because a is authenticated.
        val c = admission.onConnected("c", 4_000)!!

        assertNotNull(c)
        assertEquals("c", c.key)
        assertNotNull(c.evicted)
        assertEquals("b", c.evicted?.key)
        assertEquals(b.token, c.evicted?.token)

        assertTrue(admission.isActive("a", a.token))
        assertTrue(admission.isActive("c", c.token))
        assertFalse(admission.isActive("b", b.token))
    }

    @Test fun doesNotEvictUnauthenticatedIfTooYoung() {
        val admission = BleAdmission(maxConnections = 2, minEvictAgeMs = 5_000)
        val a = admission.onConnected("a", 1_000)!!
        val b = admission.onConnected("b", 2_000)!!

        // c arrives at 4000. a is only 3000 old, which is < 5000.
        val c = admission.onConnected("c", 4_000)
        assertNull(c)

        assertTrue(admission.isActive("a", a.token))
        assertTrue(admission.isActive("b", b.token))
    }

    @Test fun afterEvictionTheOldTokenCannotAuthenticate() {
        val admission = BleAdmission(maxConnections = 2, minEvictAgeMs = 1_000)
        val a = admission.onConnected("a", 1_000)!!
        admission.onConnected("b", 2_000)
        assertEquals("a", admission.onConnected("c", 3_500)!!.evicted?.key)

        assertFalse(admission.onAuthenticated("a", a.token))
        assertFalse(admission.isActive("a", a.token))
    }

    @Test fun reconnectOfTheSameKeyEvictsNobody() {
        val admission = BleAdmission(maxConnections = 2, minEvictAgeMs = 1_000)
        val a = admission.onConnected("a", 1_000)!!
        val b = admission.onConnected("b", 2_000)!!

        val bNew = admission.onConnected("b", 5_000)!!

        assertNull(bNew.evicted)
        assertTrue(admission.isActive("a", a.token))
        assertFalse(admission.isActive("b", b.token))
    }

    @Test fun allAuthenticatedRefusesTheNewcomer() {
        val admission = BleAdmission(maxConnections = 2, minEvictAgeMs = 1_000)
        val a = admission.onConnected("a", 1_000)!!
        val b = admission.onConnected("b", 2_000)!!
        assertTrue(admission.onAuthenticated("a", a.token))
        assertTrue(admission.onAuthenticated("b", b.token))
        assertNull(admission.onConnected("c", 60_000L))
        assertTrue(admission.isActive("a", a.token))
        assertTrue(admission.isActive("b", b.token))
    }

    @Test fun aMacThatAuthenticatesQuicklyIsNeverEvictedByAFlood() {
        val admission = BleAdmission(maxConnections = 4, minEvictAgeMs = 3_000)
        val x1 = admission.onConnected("x1", 0)!!
        val x2 = admission.onConnected("x2", 0)!!
        val x3 = admission.onConnected("x3", 0)!!
        val mac = admission.onConnected("mac", 1_000)!!
        assertTrue(admission.onAuthenticated("mac", mac.token))
        for (t in 4_000..40_000 step 1_000) {
            val evicted = admission.onConnected("x$t", t.toLong())?.evicted
            assertNotEquals("mac", evicted?.key)
        }
        assertTrue(admission.isActive("mac", mac.token))
    }

    /** Known residual of SV2-F8 (docs/SECURITY_STATUS.md): address-keyed admission cannot stop an active attacker; the fix needs P3. */
    @Test fun residualAnAttackerCyclingFasterThanTheMinAgeStillBlocksTheMac() {
        val admission = BleAdmission(maxConnections = 4, minEvictAgeMs = 3_000)
        val attackerConnections = mutableListOf<Pair<String, Long>>() // key to token

        for (t in 0..30_000 step 2_500) {
            for (i in 0..3) {
                val old = attackerConnections.find { it.first.startsWith("k$i-") }
                if (old != null) {
                    admission.onDisconnected(old.first, old.second)
                }
                val newKey = "k$i-$t"
                val conn = admission.onConnected(newKey, t.toLong())!!
                attackerConnections.removeIf { it.first.startsWith("k$i-") }
                attackerConnections.add(newKey to conn.token)
            }
            assertNull(admission.onConnected("mac", (t + 100).toLong()))
        }
    }

    @Test fun theTransportIsOffByDefaultUntilTheUserTurnsItOnAndTheFlagPersists() {
        val preferences = InMemoryPreferences()
        val settings = TelunSettings(preferences, "Phone")
        assertFalse("setup wizard 2026-12-25: the user turns Bluetooth on", settings.state.value.bleTransportEnabled)
        settings.setBleTransportEnabled(true)
        assertTrue(settings.state.value.bleTransportEnabled)
        assertTrue(TelunSettings(preferences, "Phone").state.value.bleTransportEnabled)
        settings.setBleTransportEnabled(false)
        assertFalse(TelunSettings(preferences, "Phone").state.value.bleTransportEnabled)
    }

    // HW 2026-11-15 (Samsung): no connection-state callback after cancelConnection - the entry must expire.
    @Test fun anIgnoredCentralIsAdmittedAgainAfterTheTtl() {
        val ignored = BleIgnoredCentrals(ttlMs = 30_000)
        ignored.add("mac", 1_000)
        assertTrue(ignored.contains("mac", 1_000))
        assertTrue(ignored.contains("mac", 30_999))
        assertFalse(ignored.contains("mac", 31_000))
        assertFalse("an expired entry stays gone", ignored.contains("mac", 31_001))
        ignored.add("mac", 40_000)
        ignored.remove("mac")
        assertFalse("the stack's report still ends it at once", ignored.contains("mac", 40_001))
        assertFalse(ignored.contains("other", 0))
    }

    // D2: "Nearby devices" permission

    @Test fun aMissingNearbyDevicesPermissionIsDetectedNotIgnored() {
        assertTrue(blePermissionsMissing(31) { false })
        assertTrue("one of the two is enough to block BLE", blePermissionsMissing(33) { it != "android.permission.BLUETOOTH_CONNECT" })
        assertFalse(blePermissionsMissing(31) { true })
        assertFalse("not a runtime permission before Android 12", blePermissionsMissing(30) { false })
    }

    @Test fun grantingThePermissionAtRuntimeStartsBleOnceWithoutARestart() {
        val watch = BlePermissionWatch(missing = true) // the app started without it: BLE did not start
        assertFalse("still missing (dialog dismissed)", watch.update(nowMissing = true))
        assertTrue("granted: start BLE now", watch.update(nowMissing = false))
        assertFalse("a repeated resume does not start it again", watch.update(nowMissing = false))
        assertFalse(watch.update(nowMissing = false))
    }

    @Test fun anAlreadyGrantedPermissionChangesNothing() {
        val watch = BlePermissionWatch(missing = false) // BLE started normally at launch
        assertFalse(watch.update(nowMissing = false))
        assertFalse(watch.update(nowMissing = false))
    }

    @Test fun aRevokedThenGrantedPermissionStartsBleAgain() {
        val watch = BlePermissionWatch(missing = false)
        assertFalse(watch.update(nowMissing = true))
        assertTrue(watch.update(nowMissing = false))
    }
}
