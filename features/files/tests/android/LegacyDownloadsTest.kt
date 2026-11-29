package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Test

/** PROD-30 (A): a name from the peer never becomes ".", ".." or a hidden file on Android 8–9. */
class LegacyDownloadsTest {
    @Test fun firstAttemptKeepsTheName() {
        assertEquals("photo.jpg", LegacyDownloads.candidateName("photo.jpg", 0))
    }

    @Test fun laterAttemptsNumberBeforeTheExtension() {
        assertEquals("photo (1).jpg", LegacyDownloads.candidateName("photo.jpg", 1))
        assertEquals("archive.tar (2).gz", LegacyDownloads.candidateName("archive.tar.gz", 2))
        assertEquals("README (3)", LegacyDownloads.candidateName("README", 3))
    }

    @Test fun dotNamesAreNeverParentOrHidden() {
        assertEquals("_..", LegacyDownloads.candidateName("..", 0))
        assertEquals("_.", LegacyDownloads.candidateName(".", 0))
        assertEquals("_.env", LegacyDownloads.candidateName(".env", 0))
        assertEquals("_ (1).env", LegacyDownloads.candidateName(".env", 1))
    }
}
