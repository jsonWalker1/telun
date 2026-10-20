package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Phase A1 limits of the BLE POC: pure state, no Bluetooth. */
class BlePocLimitsTest {
    @Test fun anUnauthenticatedConnectionTimesOutAndIsRemoved() {
        val admission = PocAdmission(maxConnections = 2, authTimeoutMs = 10_000)
        val a = admission.onConnected("mac-a")!!
        assertTrue(admission.onAuthTimeout("mac-a", a.token))
        assertEquals(0, admission.size())
    }

    @Test fun successfulAuthenticationCancelsTheTimeout() {
        val admission = PocAdmission()
        val a = admission.onConnected("mac-a")!!
        assertTrue(admission.onAuthenticated("mac-a", a.token))
        assertFalse("the timer fires later and must not close an authenticated connection", admission.onAuthTimeout("mac-a", a.token))
        assertTrue(admission.isAuthenticated("mac-a", a.token))
    }

    @Test fun aLateAuthenticationCannotReviveAnExpiredConnection() {
        val admission = PocAdmission()
        val a = admission.onConnected("mac-a")!!
        assertTrue(admission.onAuthTimeout("mac-a", a.token))
        assertFalse(admission.onAuthenticated("mac-a", a.token))
        assertEquals(0, admission.size())
    }

    @Test fun staleCallbacksNeverTouchANewerConnectionWithTheSameKey() {
        val admission = PocAdmission()
        val old = admission.onConnected("mac-a")!!
        val fresh = admission.onConnected("mac-a")!! // the same Mac reconnected
        assertFalse(admission.onAuthTimeout("mac-a", old.token))
        assertFalse(admission.onAuthenticated("mac-a", old.token))
        assertFalse(admission.onDisconnected("mac-a", old.token))
        assertTrue(admission.onAuthenticated("mac-a", fresh.token))
        assertEquals(1, admission.size())
    }

    @Test fun theConnectionLimitRefusesTheNewcomerAndKeepsEstablishedOnes() {
        val admission = PocAdmission(maxConnections = 2)
        val a = admission.onConnected("mac-a")!!
        assertNotNull(admission.onConnected("mac-b"))
        assertNull(admission.onConnected("intruder"))
        assertTrue(admission.onAuthenticated("mac-a", a.token))
        assertEquals(2, admission.size())
        // A slot frees up only when a connection leaves.
        assertTrue(admission.onDisconnected("mac-a", a.token))
        assertNotNull(admission.onConnected("mac-c"))
    }

    @Test fun disconnectCleanupDoesNotAffectAnotherConnection() {
        val admission = PocAdmission()
        val a = admission.onConnected("mac-a")!!
        val b = admission.onConnected("mac-b")!!
        assertTrue(admission.onAuthenticated("mac-b", b.token))
        assertTrue(admission.onDisconnected("mac-a", a.token))
        assertTrue(admission.isAuthenticated("mac-b", b.token))
    }

    @Test fun theNotificationQueueIsBoundedAndRefusesWholeFramesObservably() {
        val queue = PocNotifyQueue(maxChunks = 10)
        assertTrue(queue.offerFrame(ByteArray(512 * 8), 512)) // 8 chunks
        assertFalse("3 more chunks do not fit", queue.offerFrame(ByteArray(512 * 2 + 1), 512))
        assertEquals(8, queue.size()) // nothing partial was queued
        assertEquals(1, queue.refusedFrames)
        assertTrue(queue.offerFrame(ByteArray(100), 512))
        assertEquals(9, queue.size())
    }

    @Test fun chunksAreAtMost512BytesAndKeepTheirOrderWhenPutBack() {
        val queue = PocNotifyQueue()
        val frame = ByteArray(1_300) { (it % 251).toByte() }
        assertTrue(queue.offerFrame(frame, 514)) // MTU 517 - 3: still capped at 512
        val first = queue.poll()!!
        assertEquals(512, first.size)
        queue.putBack(first)
        val all = generateSequence { queue.poll() }.toList()
        assertEquals(listOf(512, 512, 276), all.map { it.size })
        assertTrue(all.reduce { acc, b -> acc + b }.contentEquals(frame))
    }

    @Test fun bluetoothOffTearsDownOnceAndOnRestartsOnce() {
        val radio = PocRadio()
        assertEquals(PocRadio.Action.RESTART, radio.onAdapterState(PocRadio.STATE_ON)) // started with Bluetooth off
        radio.started()
        assertEquals(PocRadio.Action.NONE, radio.onAdapterState(PocRadio.STATE_ON))
        assertEquals(PocRadio.Action.TEARDOWN, radio.onAdapterState(PocRadio.STATE_TURNING_OFF))
        assertEquals(PocRadio.Action.NONE, radio.onAdapterState(PocRadio.STATE_OFF)) // once
        assertEquals(PocRadio.Action.NONE, radio.onAdapterState(PocRadio.STATE_TURNING_ON))
        assertEquals(PocRadio.Action.RESTART, radio.onAdapterState(PocRadio.STATE_ON))
        radio.started()
        assertTrue(radio.bleStarted)
        assertEquals(PocRadio.Action.NONE, radio.onAdapterState(PocRadio.STATE_ON)) // no double start
    }

    @Test fun anUnknownAdapterStateDoesNothing() {
        val radio = PocRadio()
        radio.started()
        assertEquals(PocRadio.Action.NONE, radio.onAdapterState(-1))
        assertTrue(radio.bleStarted)
    }

    @Test fun authTimeoutReleasesTheSlotAndTheLaterRealDisconnectIsASeparateEvent() {
        val admission = PocAdmission(maxConnections = 2)
        val expired = admission.onConnected("mac-a")!!
        assertTrue(admission.isActive("mac-a", expired.token))
        assertTrue(admission.onAuthTimeout("mac-a", expired.token)) // slot released
        assertFalse("frames of the expired connection are no longer processed", admission.isActive("mac-a", expired.token))
        assertEquals(0, admission.size())
        // The stack reports the disconnect only later: it must not release anything again.
        assertFalse(admission.onDisconnected("mac-a", expired.token))
        assertEquals(0, admission.size())
    }

    @Test fun anExpiredConnectionCannotRestartAHandshakeOrAuthenticateLate() {
        val admission = PocAdmission()
        val a = admission.onConnected("mac-a")!!
        assertTrue(admission.onAuthTimeout("mac-a", a.token))
        assertFalse(admission.isActive("mac-a", a.token))
        assertFalse(admission.onAuthenticated("mac-a", a.token))
        // The same central connecting again is a new connection with a new token.
        val again = admission.onConnected("mac-a")!!
        assertTrue(admission.isActive("mac-a", again.token))
        assertFalse(admission.isActive("mac-a", a.token))
    }

    @Test fun anExpiredSlotLeavesRoomForANewClientWithoutTouchingTheOtherOne() {
        val admission = PocAdmission(maxConnections = 2)
        val legit = admission.onConnected("mac-a")!!
        assertTrue(admission.onAuthenticated("mac-a", legit.token))
        val stuck = admission.onConnected("unauthenticated")!!
        assertNull("limit reached", admission.onConnected("mac-b"))
        assertTrue(admission.onAuthTimeout("unauthenticated", stuck.token))
        assertNotNull("the expired slot is free again", admission.onConnected("mac-b"))
        assertTrue(admission.isAuthenticated("mac-a", legit.token))
    }
}

