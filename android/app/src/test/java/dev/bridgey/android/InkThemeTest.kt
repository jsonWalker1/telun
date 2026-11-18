package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Reskin §3: the Ink pairs the UI relies on stay readable (WCAG 2.x contrast). */
class InkThemeTest {
    @Test
    fun textIsReadableOnEveryInkSurface() {
        for (surface in listOf(Ink.PAPER, Ink.PANEL, Ink.CHIP)) {
            assertTrue(Ink.contrast(Ink.INK, surface) >= 7.0)
            assertTrue(Ink.contrast(Ink.MUTED, surface) >= 4.5)
        }
    }

    @Test
    fun primaryLabelIsPaperOnFilament() {
        assertTrue(Ink.contrast(Ink.PAPER, Ink.FILAMENT) >= 7.0)
        assertTrue(Ink.contrast(Ink.PAPER, Ink.ERROR) >= 4.5)
    }

    @Test
    fun contrastFormulaMatchesKnownValues() {
        assertEquals(21.0, Ink.contrast(0xFFFFFFFF, 0xFF000000), 0.01)
        assertEquals(1.0, Ink.contrast(0xFF777777, 0xFF777777), 0.001)
    }
}
