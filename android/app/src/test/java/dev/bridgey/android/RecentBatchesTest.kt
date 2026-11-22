package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Test

/** Received (ux 2026-11-22): files from one Mac that arrive together are one batch. */
class RecentBatchesTest {
    private fun file(name: String, from: String, at: Long) = RecentFile("content://x/$name", name, "image/jpeg", from, at)

    @Test
    fun filesWithinTheWindowFromOneMacAreOneBatch() {
        var list = emptyList<RecentFile>()
        for ((name, from, at) in listOf(Triple("a", "Pro", 0L), Triple("b", "Pro", 4_000L), Triple("x", "Air", 5_000L),
                                        Triple("c", "Pro", 9_000L), Triple("d", "Pro", 30_000L))) {
            list = RecentFiles.adding(file(name, from, at), list)
        }
        assertEquals(listOf(listOf("d"), listOf("x"), listOf("c", "b", "a")), RecentFiles.batches(list).map { b -> b.files.map { it.name } })
    }

    @Test
    fun aSlowBatchStaysOneWhileTheMacIsStillSending() {
        var list = emptyList<RecentFile>()
        for (i in 0 until 6) list = RecentFiles.adding(file("p$i", "Pro", i * 25_000L), list, continuing = i > 0)
        assertEquals(1, RecentFiles.batches(list).size)
    }

    @Test
    fun theOldestWholeBatchGoesOverTheLimit() {
        var list = emptyList<RecentFile>()
        for (i in 0 until 150) list = RecentFiles.adding(file("old$i", "Pro", 0L), list)
        for (i in 0 until 100) list = RecentFiles.adding(file("new$i", "Pro", 60_000L), list)
        assertEquals(100, list.size)
        assertEquals(true, list.all { it.name.startsWith("new") })
    }

    @Test
    fun theBatchSurvivesStorage() {
        val list = RecentFiles.adding(file("a", "Pro", 0L), emptyList())
        assertEquals(list, RecentFiles.decode(RecentFiles.encode(list)))
    }
}
