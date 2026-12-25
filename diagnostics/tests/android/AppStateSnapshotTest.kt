package dev.telun.android

import android.app.ApplicationExitInfo
import org.junit.Assert.assertEquals
import org.junit.Test

/** The previous process exit becomes a fixed token, never free text (diagnostics only). */
class AppStateSnapshotTest {
    @Test fun knownExitReasonsBecomeTokens() {
        assertEquals("low_memory", AppStateSnapshot.exitToken(ApplicationExitInfo.REASON_LOW_MEMORY))
        assertEquals("user_requested", AppStateSnapshot.exitToken(ApplicationExitInfo.REASON_USER_REQUESTED))
        assertEquals("crash", AppStateSnapshot.exitToken(ApplicationExitInfo.REASON_CRASH))
        assertEquals("signaled", AppStateSnapshot.exitToken(ApplicationExitInfo.REASON_SIGNALED))
    }

    @Test fun anUnknownReasonIsUnknown() {
        assertEquals("unknown", AppStateSnapshot.exitToken(9999))
    }

    @Test fun wifiBandAndSignalAreWords() {
        assertEquals("2.4", wifiBand(2437))
        assertEquals("5", wifiBand(5180))
        assertEquals("6", wifiBand(5955))
        assertEquals("unknown", wifiBand(null))
        assertEquals("strong", rssiBucket(-50))
        assertEquals("medium", rssiBucket(-70))
        assertEquals("weak", rssiBucket(-74 - 2))
        assertEquals("unknown", rssiBucket(null))
    }
}
