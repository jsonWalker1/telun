package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** TLS-30: a Mac that forgot this phone. Mirrors the Mac's ForgottenThereTests. */
class ForgottenThereTest {
    private val mac = "10000000-0000-4000-8000-00000000000a"
    private val other = "20000000-0000-4000-8000-00000000000b"

    @Test
    fun refusalsGiveOnlyAHintAndOnlyAfterTheThresholdTheDialsGoOn() {
        val state = ForgottenThere()
        repeat(ForgottenThere.REFUSALS_FOR_HINT - 1) { assertFalse(state.dialRefused(mac)) }
        assertTrue(state.suspected.isEmpty())
        assertTrue("the hint appears at the threshold", state.dialRefused(mac))
        assertFalse("and only once", state.dialRefused(mac))
        assertEquals(setOf(mac), state.suspected)
        assertTrue(state.confirmed.isEmpty())
        assertTrue("anyone can refuse a connection: a refusal never stops the dials", state.mayDial(mac))
    }

    @Test
    fun theNoticeConfirmsReplacesTheHintAndStopsTheDials() {
        val state = ForgottenThere()
        repeat(ForgottenThere.REFUSALS_FOR_HINT) { state.dialRefused(mac) }
        assertTrue(state.notice(mac))
        assertFalse("a repeated notice changes nothing", state.notice(mac))
        assertEquals(setOf(mac), state.confirmed)
        assertTrue(state.suspected.isEmpty())
        assertFalse(state.mayDial(mac))
        assertTrue("only that Mac", state.mayDial(other))
        assertFalse("no hint on top of the notice", state.dialRefused(mac))
        assertTrue(state.suspected.isEmpty())
    }

    @Test
    fun authenticatingAgainOrForgettingHereClearsEverythingIncludingTheCount() {
        val state = ForgottenThere()
        state.notice(mac)
        repeat(ForgottenThere.REFUSALS_FOR_HINT - 1) { state.dialRefused(other) }
        state.clear(mac); state.clear(other)
        assertTrue(state.confirmed.isEmpty()); assertTrue(state.suspected.isEmpty())
        assertTrue(state.mayDial(mac))
        assertFalse("the count started again", state.dialRefused(other))
    }
}
