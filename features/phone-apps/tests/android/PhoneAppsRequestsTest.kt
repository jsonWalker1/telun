package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneAppsRequestsTest {
    private var clock = 1_000_000L
    private fun book() = PhoneAppsRequests(null) { clock }

    @Test
    fun aRequestIsNotifiedOnceUntilItExpires() {
        val book = book()
        assertTrue(book.offer("mac-a"))
        assertFalse("a Mac that asks again does not ring the phone again", book.offer("mac-a"))
        assertTrue(book.isPending("mac-a"))
        clock += PhoneAppsRequests.TTL_MS + 1
        assertFalse("an old request is gone", book.isPending("mac-a"))
        assertTrue("then it may ask again", book.offer("mac-a"))
    }

    @Test
    fun eachMacHasItsOwnRequestAndClearEndsOnlyThat() {
        val book = book()
        assertTrue(book.offer("mac-a"))
        assertTrue(book.offer("mac-b"))
        book.clear("mac-a")
        assertFalse(book.isPending("mac-a"))
        assertTrue(book.isPending("mac-b"))
        assertEquals(setOf("mac-b"), book.pending.value.keys)
    }

    @Test
    fun theBookIsBounded() {
        val book = book()
        repeat(PhoneAppsRequests.MAX_ENTRIES + 10) { clock += 1; book.offer("mac-$it") }
        assertTrue(book.pending.value.size <= PhoneAppsRequests.MAX_ENTRIES)
    }

    @Test
    fun theNotificationNamesTheMacAndTheScope() {
        val title = PhoneAppsRequestNotification.title("Tomas's MacBook", "ab12cdef")
        assertTrue(title.contains("Tomas's MacBook") && title.contains("ab12"))
        val body = PhoneAppsRequestNotification.body()
        assertTrue(body.contains("contacts") && body.contains("calls") && body.contains("texts"))
    }

    @Test
    fun aDeclinedMacStaysQuietForAWhileAndAForgottenOneStartsFresh() {
        val book = book()
        assertTrue(book.offer("mac-a"))
        book.decline("mac-a")
        assertFalse(book.isPending("mac-a"))
        assertFalse("no heads-up again right after Not now", book.offer("mac-a"))
        clock += PhoneAppsRequests.COOLDOWN_MS + 1
        assertTrue(book.offer("mac-a"))
        book.decline("mac-a")
        book.clear("mac-a") // forgotten
        assertTrue(book.offer("mac-a"))
    }
}
