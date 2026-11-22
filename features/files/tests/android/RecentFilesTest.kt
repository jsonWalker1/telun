package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Test

/** Recently Received: newest first, survives a restart, removal only from the list (bounds: RecentBatchesTest). */
class RecentFilesTest {
    private fun file(n: Int) = RecentFile("content://media/external/downloads/$n", "f$n.jpg", "image/jpeg", "MacBook", n.toLong())

    @Test fun newestFirstWithoutDuplicates() {
        var list = emptyList<RecentFile>()
        for (n in 0 until 10) list = RecentFiles.adding(file(n), list)
        assertEquals((9 downTo 0).map { "f$it.jpg" }, list.map { it.name })
        list = RecentFiles.adding(file(5), list)
        assertEquals("f5.jpg", list.first().name)
        assertEquals(10, list.size)
    }

    @Test fun removeOneOrAll() {
        val list = listOf(file(1), file(2))
        assertEquals(listOf(file(2)), RecentFiles.removing(setOf(file(1).uri), list))
        assertEquals(emptyList<RecentFile>(), RecentFiles.removing(null, list))
    }

    @Test fun roundTripsAndDropsAnythingButContentUris() {
        val list = listOf(file(1), file(2))
        assertEquals(list, RecentFiles.decode(RecentFiles.encode(list)))
        val hostile = RecentFiles.encode(listOf(file(3).copy(uri = "file:///data/data/dev.bridgey.android/shared_prefs/x.xml")))
        assertEquals(emptyList<RecentFile>(), RecentFiles.decode(hostile))
        assertEquals(emptyList<RecentFile>(), RecentFiles.decode("not json"))
    }

    @Test fun tileLabelIsTheExtension() {
        assertEquals("PDF", extension("report.pdf"))
        assertEquals("FILE", extension("README"))
    }
}
