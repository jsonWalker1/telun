package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** A peer's folder path never names anything outside Download/Telun (ux 2026-11-22). */
class FolderPathsTest {
    @Test fun plainNestedFoldersPass() {
        assertEquals(listOf("Holiday", "Day 1"), FolderPaths.safe("Holiday/Day 1"))
        assertEquals(listOf("Holiday"), FolderPaths.safe("Holiday"))
    }

    @Test fun traversalAndOddNamesAreRefused() {
        for (raw in listOf("../etc", "Holiday/../..", "/abs", "Holiday//x", "Holiday/.hidden", "a\\b", "C:x", "a/\u0000b",
                           " lead", "trail ", "a/.")) {
            assertNull(raw, FolderPaths.safe(raw))
        }
        assertNull(FolderPaths.safe((1..9).joinToString("/") { "d$it" }))
        assertNull(FolderPaths.safe("x".repeat(101)))
    }

    @Test fun aClashGetsANumber() {
        val existing = setOf("Holiday", "Holiday (2)")
        assertEquals("Holiday (3)", FolderPaths.unique("Holiday") { it in existing })
        assertEquals("Trip", FolderPaths.unique("Trip") { it in existing })
    }
}
