package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SetupStepsTest {
    private val none = SetupStatus(notifications = false, bluetooth = false, paired = false, background = false, forwarding = false)

    @Test
    fun theWizardWalksEveryStepInOrderWhenNothingIsSet() {
        var step = SetupStep.WELCOME
        val seen = mutableListOf(step)
        while (step != SetupStep.DONE) { step = SetupSteps.next(step, none); seen += step }
        assertEquals(
            listOf(SetupStep.WELCOME, SetupStep.NOTIFICATIONS, SetupStep.BLUETOOTH, SetupStep.PAIR,
                   SetupStep.BACKGROUND, SetupStep.NOTIFICATION_FORWARDING, SetupStep.DONE),
            seen,
        )
    }

    @Test
    fun aStepAlreadyInPlaceIsSkipped() {
        val s = none.copy(notifications = true, paired = true)
        assertEquals(SetupStep.BLUETOOTH, SetupSteps.next(SetupStep.WELCOME, s))
        assertEquals(SetupStep.BACKGROUND, SetupSteps.next(SetupStep.BLUETOOTH, s))
    }

    @Test
    fun everythingInPlaceGoesStraightToDone() {
        val all = SetupStatus(true, true, true, true, true)
        assertEquals(SetupStep.DONE, SetupSteps.next(SetupStep.WELCOME, all))
        assertTrue(SetupSteps.open(all).isEmpty())
    }

    @Test
    fun positionCountsOnlyTheMiddleSteps() {
        assertNull(SetupSteps.position(SetupStep.WELCOME))
        assertNull(SetupSteps.position(SetupStep.DONE))
        assertEquals(1 to 5, SetupSteps.position(SetupStep.NOTIFICATIONS))
        assertEquals(5 to 5, SetupSteps.position(SetupStep.NOTIFICATION_FORWARDING))
    }

    @Test
    fun everyStepButWelcomeAndDoneCanBeSkippedAndNothingPushesAllow() {
        for (step in SetupStep.entries) {
            val c = SetupSteps.copy(step, none)
            if (step == SetupStep.WELCOME || step == SetupStep.DONE) assertNull(c.secondary) else assertTrue("$step skippable", c.secondary != null)
            assertFalse(c.title.isBlank() || c.body.isBlank() || c.primary.isBlank())
        }
    }

    @Test
    fun theBluetoothStepStatesTheRiskAndTheChoice() {
        val body = SetupSteps.copy(SetupStep.BLUETOOTH, none).body
        assertTrue(body.contains("one more way"))
        assertTrue(body.contains("your choice"))
    }

    @Test
    fun theDoneScreenNamesWhatIsStillOff() {
        val body = SetupSteps.copy(SetupStep.DONE, none.copy(notifications = true)).body
        assertTrue(body.contains("Bluetooth") && body.contains("pairing") && !body.contains("notifications,"))
    }
}
