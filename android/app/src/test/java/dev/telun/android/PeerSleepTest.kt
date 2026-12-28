package dev.telun.android

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** PROD-63: a Mac that said it goes to sleep is not dialled until it speaks again; per Mac, bounded. */
class PeerSleepTest {
    private val a = "10000000-0000-4000-8000-00000000000a"
    private val b = "20000000-0000-4000-8000-00000000000b"

    @Test fun aSleepingMacIsAsleepUntilItSpeaks() {
        val sleep = PeerSleep()
        sleep.asleep(a, now = 1_000)
        assertTrue(sleep.isAsleep(a, now = 2_000))
        assertTrue(sleep.woke(a))
        assertFalse(sleep.isAsleep(a, now = 3_000))
        assertFalse("a second wake is not a wake", sleep.woke(a))
    }

    @Test fun eachMacSleepsOnItsOwn() {
        val sleep = PeerSleep()
        sleep.asleep(a, now = 0)
        assertTrue(sleep.isAsleep(a, now = 1))
        assertFalse("the other Mac is still dialled", sleep.isAsleep(b, now = 1))
        sleep.asleep(b, now = 2)
        assertTrue(sleep.isAsleep(a, now = 3) && sleep.isAsleep(b, now = 3)) // every Mac asleep: the phone is quiet
    }

    @Test fun aMacThatNeverSpeaksAgainCountsAsAwakeAfterTheLimit() {
        val sleep = PeerSleep(maxAsleepMillis = 100)
        sleep.asleep(a, now = 0)
        assertTrue(sleep.isAsleep(a, now = 100))
        assertFalse(sleep.isAsleep(a, now = 101))
        assertFalse(sleep.isAsleep(a, now = 102))
        assertTrue(PeerSleep.MAX_ASLEEP_MILLIS >= 12 * 60 * 60 * 1000L) // a night
    }

    @Test fun forgetDropsIt() {
        val sleep = PeerSleep()
        sleep.asleep(a, now = 0)
        sleep.forget(a)
        assertFalse(sleep.isAsleep(a, now = 1))
    }

    @Test fun theLinkFormIsReadOnlyAsSleep() {
        assertTrue(ConnectionModeState.isSleep("""{"status":"sleep"}""".toByteArray()))
        assertFalse(ConnectionModeState.isSleep("""{"status":"off"}""".toByteArray()))
        assertFalse(ConnectionModeState.isSleep(ConnectionModeState(ConnectionMode.AUTOMATIC, 1).payload()))
        assertFalse(ConnectionModeState.isSleep("not json".toByteArray()))
        assertFalse(ConnectionModeState.isSleep(ByteArray(300) { ' '.code.toByte() }))
        assertTrue("a mode payload is still a mode", ConnectionModeState.parse("""{"status":"sleep"}""".toByteArray()) == null)
    }
}
