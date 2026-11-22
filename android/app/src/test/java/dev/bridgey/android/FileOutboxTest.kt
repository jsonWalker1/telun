package dev.bridgey.android

import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The offline-share queue (code review 2026-11-22: F3, F4, F5, F9). */
class FileOutboxTest {
    private val root: File = Files.createTempDirectory("outbox").toFile()
    private fun outbox(maxBytes: Long = 1_000, maxTotal: Long = 5_000) =
        FileOutbox(root, maxBytes = maxBytes, maxTotalBytes = maxTotal, minFreeBytes = 0)
    private fun bytes(n: Int) = { ByteArrayInputStream(ByteArray(n)) as InputStream }

    @Test
    fun aQueuedFileWaitsForItsOwnMacOnly() {
        val box = outbox()
        assertEquals(FileOutbox.Result.QUEUED, box.enqueue("mac-a", "photo.jpg", 10, bytes(10)))
        assertEquals("photo.jpg", box.take("mac-a").single().name)
        assertTrue(box.take("mac-b").isEmpty())
        assertEquals(mapOf("mac-a" to 1), box.counts())
    }

    @Test
    fun aPassNeverSeesAFileStillBeingCopied() {
        val box = outbox()
        var seenDuringCopy: List<File>? = null
        val slow = object : InputStream() {
            var left = 10
            override fun read(): Int {
                if (left == 5) seenDuringCopy = box.take("mac-a")
                return if (left-- > 0) 0 else -1
            }
        }
        assertEquals(FileOutbox.Result.QUEUED, box.enqueue("mac-a", "a.bin", -1) { slow })
        assertEquals(emptyList<File>(), seenDuringCopy)
        assertEquals(1, box.take("mac-a").size)
    }

    @Test
    fun tooLargeStopsTheCopyEvenWhenTheSizeWasUnknown() {
        val box = outbox(maxBytes = 100)
        assertEquals(FileOutbox.Result.TOO_LARGE, box.enqueue("mac-a", "big", 500, bytes(500)))
        assertEquals(FileOutbox.Result.TOO_LARGE, box.enqueue("mac-a", "big", -1, bytes(200_000)))
        assertTrue(box.counts().isEmpty())
        assertEquals(0L, root.walkTopDown().filter { it.isFile }.sumOf { it.length() })
    }

    @Test
    fun theTotalIsCapped() {
        val box = outbox(maxBytes = 1_000, maxTotal = 1_500)
        assertEquals(FileOutbox.Result.QUEUED, box.enqueue("mac-a", "1", 1_000, bytes(1_000)))
        assertEquals(FileOutbox.Result.FULL, box.enqueue("mac-a", "2", 1_000, bytes(1_000)))
        assertEquals(FileOutbox.Result.FULL, box.enqueue("mac-b", "3", -1, bytes(1_000)))
    }

    @Test
    fun clearAndDoneEmptyTheQueue() {
        val box = outbox()
        box.enqueue("mac-a", "1", 1, bytes(1))
        box.enqueue("mac-a", "2", 1, bytes(1))
        box.done(box.take("mac-a").first())
        assertEquals(mapOf("mac-a" to 1), box.counts())
        box.clear("mac-a")
        assertTrue(box.counts().isEmpty())
    }

    @Test
    fun oldFilesArePruned() {
        val box = outbox()
        box.enqueue("mac-a", "1", 1, bytes(1))
        box.prune(System.currentTimeMillis() + FileOutbox.MAX_AGE_MS + 1)
        assertTrue(box.counts().isEmpty())
    }

    @Test
    fun anUnreadableShareLeavesNothing() {
        val box = outbox()
        assertEquals(FileOutbox.Result.UNREADABLE, box.enqueue("mac-a", "x", -1) { null })
        assertTrue(box.counts().isEmpty())
    }
}
