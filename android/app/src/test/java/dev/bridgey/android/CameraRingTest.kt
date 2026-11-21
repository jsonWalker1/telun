package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Camera ring: where it sits and what it says (reskin §5.4). */
class CameraRingTest {
    @Test fun aPunchHoleGivesARingAroundItWithAFingerSizedHitArea() {
        // S23-like: a 32 px hole centred at x = 540 near the top of a 1080 px wide screen.
        val ring = RingGeometry.from(524, 30, 556, 62, 1080, ringPaddingPx = 8, hitPx = 132)!!
        assertEquals(540, ring.centerX)
        assertEquals(46, ring.centerY)
        assertEquals(24, ring.ringRadiusPx)
        assertEquals(132, ring.windowSizePx)
        assertEquals(474, ring.windowLeft)
    }

    @Test fun samsungsStripCutoutGivesARingAroundTheHoleNotTheStrip() {
        // S23 Ultra (dumpsys): boundingRect 684,0 - 756,125, a 72 px wide strip down to the status bar's bottom.
        val ring = RingGeometry.from(684, 0, 756, 125, 1440, ringPaddingPx = 19, hitPx = 180)!!
        assertEquals(720, ring.centerX)
        assertEquals(62, ring.centerY)
        assertEquals(55, ring.ringRadiusPx)
    }

    @Test fun aWideNotchOrNoCutoutGivesNoRing() {
        assertNull(RingGeometry.from(300, 0, 780, 80, 1080, 8, 132))
        assertNull(RingGeometry.from(null, 1080, 8, 132))
    }

    @Test fun signalsComeFromChangesNeverFromTheFirstSnapshot() {
        val start = RingInputs(connectedIds = setOf("mac"))
        assertEquals(emptyList<RingSignal>(), RingEvents.diff(null, start))
        assertEquals(listOf(RingSignal.CONNECT), RingEvents.diff(RingInputs(), start))
        assertEquals(listOf(RingSignal.CLIPBOARD), RingEvents.diff(start, start.copy(clipboardArrivals = 1)))
        val running = start.copy(transferPercent = 40, activeTransferIds = setOf("t"))
        assertEquals(listOf(RingSignal.DONE), RingEvents.diff(running, start))
        assertEquals(emptyList<RingSignal>(), RingEvents.diff(start, running))
    }

    @Test fun aNewFileLeavesADotUntilSeen() {
        val inputs = RingInputs(newestFile = "content://a")
        assertTrue(RingEvents.pending(inputs, seenFile = null))
        assertFalse(RingEvents.pending(inputs, seenFile = "content://a"))
        assertFalse(RingEvents.pending(RingInputs(), seenFile = null))
    }

    @Test fun namesShowWithSingleSpaces() {
        assertEquals("Tomáš MacBook Air M4 můj", shownName(" Tomáš  MacBook Air M4 můj "))
    }
}
