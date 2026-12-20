package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TransferProgressTest {
    private var now = 0L
    private fun progress(total: Long) = TransferProgress(total) { now }

    @Test fun `too soon after the last line there is none`() {
        val p = progress(1_000)
        now = 100
        assertNull(p.status(10))
    }

    @Test fun `force and completion always produce a line`() {
        val p = progress(1_000)
        assertTrue(p.status(0, force = true)!!.startsWith("0% "))
        assertTrue(p.status(1_000)!!.startsWith("100% "))
    }

    @Test fun `the line shows percent, sizes, speed and time left`() {
        val p = progress(10_000)
        now = 1_000
        assertEquals("50% · 4.9 KB / 9.8 KB · 4.9 KB/s · 1 sec left", p.status(5_000))
    }

    @Test fun `an empty file is complete`() {
        assertTrue(progress(0).status(0, force = true)!!.startsWith("100% "))
    }
}
