package dev.bridgey.android

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The same budget as the Mac's InvalidMessageBudgetTests. */
class InvalidMessageBudgetTest {
    @Test
    fun aFewDroppedMessagesNeverEndTheSession() {
        val budget = InvalidMessageBudget()
        for (i in 0 until InvalidMessageBudget.LIMIT) assertFalse(budget.spend(1_000_000L + i * 1000L))
    }

    @Test
    fun oneMoreThanTheLimitInsideTheWindowEndsIt() {
        val budget = InvalidMessageBudget()
        repeat(InvalidMessageBudget.LIMIT) { budget.spend(1_000_000L) }
        assertTrue(budget.spend(1_001_000L))
    }

    @Test
    fun oldDroppedMessagesFallOutOfTheWindowButTheEdgeStillCounts() {
        val budget = InvalidMessageBudget()
        repeat(InvalidMessageBudget.LIMIT) { budget.spend(1_000_000L) }
        assertTrue("exactly at the edge the old ones still count", InvalidMessageBudget().also { b ->
            repeat(InvalidMessageBudget.LIMIT) { b.spend(1_000_000L) }
        }.spend(1_000_000L + InvalidMessageBudget.WINDOW_MS))
        assertFalse("a slow trickle is not a flood", budget.spend(1_000_000L + InvalidMessageBudget.WINDOW_MS + 1))
    }
}
