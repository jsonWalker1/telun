package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SetupStepsTest {
    private val none = SetupStatus(notifications = false, bluetooth = false, paired = false, background = false, forwarding = false)

    private fun walk(status: SetupStatus): List<SetupStep> {
        var step = SetupStep.WELCOME
        val seen = mutableListOf(step)
        while (step != SetupStep.DONE) { step = SetupSteps.next(step, status); seen += step }
        return seen
    }

    @Test
    fun aPhoneOpenedBeforeAnyMacIsPairedStopsAtPairing() {
        assertEquals(
            listOf(SetupStep.WELCOME, SetupStep.NOTIFICATIONS, SetupStep.BLUETOOTH, SetupStep.BACKGROUND, SetupStep.PHOTOS, SetupStep.PAIR, SetupStep.DONE),
            walk(none),
        )
    }

    @Test
    fun callsThenPhoneAppsComeRightAfterPairingWhenAMacIsPairedAndAreSkippedOnceAllowed() {
        val paired = none.copy(paired = true, notifications = true, bluetooth = true, background = true, photos = true)
        assertEquals(SetupStep.CALLS, SetupSteps.next(SetupStep.WELCOME, paired))
        assertEquals(SetupStep.PHONE_APPS, SetupSteps.next(SetupStep.WELCOME, paired.copy(calls = true)))
        assertEquals(SetupStep.NOTIFICATION_FORWARDING, SetupSteps.next(SetupStep.WELCOME, paired.copy(calls = true, phoneApps = true)))
    }

    @Test
    fun afterPairingTheWalkIsLinearAndEndsBackAtTheMac() {
        val paired = none.copy(paired = true, pairedCount = 1, onlyMacName = "Tomas's MacBook")
        assertEquals(
            listOf(SetupStep.WELCOME, SetupStep.NOTIFICATIONS, SetupStep.BLUETOOTH, SetupStep.BACKGROUND, SetupStep.PHOTOS, SetupStep.CALLS,
                   SetupStep.PHONE_APPS, SetupStep.NOTIFICATION_FORWARDING, SetupStep.CLIPBOARD_CODES, SetupStep.DONE),
            walk(paired),
        )
        val done = SetupSteps.copy(SetupStep.DONE, paired)
        assertEquals("Back to your Mac", done.title)
        assertTrue(done.body.contains("Tomas's MacBook"))
    }

    @Test
    fun phoneAppsCopyNamesTheOnlyMacAndExplainsTheScope() {
        val c = SetupSteps.copy(SetupStep.PHONE_APPS, none.copy(paired = true, pairedCount = 1, onlyMacName = "Tomas's MacBook"))
        assertTrue(c.title.contains("Tomas's MacBook"))
        assertTrue(c.body.contains("contacts") && c.body.contains("texts") && c.body.contains("turn it off"))
        assertTrue(c.secondary != null)
    }

    @Test
    fun aStepAlreadyInPlaceIsSkipped() {
        val s = none.copy(notifications = true, paired = true)
        assertEquals(SetupStep.BLUETOOTH, SetupSteps.next(SetupStep.WELCOME, s))
        assertEquals(SetupStep.BACKGROUND, SetupSteps.next(SetupStep.BLUETOOTH, s))
        assertEquals(SetupStep.PHOTOS, SetupSteps.next(SetupStep.BACKGROUND, s))
        assertEquals(SetupStep.CALLS, SetupSteps.next(SetupStep.PHOTOS, s))
    }

    @Test
    fun everythingInPlaceGoesStraightToDone() {
        val all = SetupStatus(true, true, true, true, true, phoneApps = true, photos = true, calls = true, twoFactorCodesChosen = true)
        assertEquals(SetupStep.DONE, SetupSteps.next(SetupStep.WELCOME, all))
        assertTrue(SetupSteps.open(all).isEmpty())
    }

    @Test
    fun positionCountsOnlyTheMiddleSteps() {
        assertNull(SetupSteps.position(SetupStep.WELCOME))
        assertNull(SetupSteps.position(SetupStep.DONE))
        assertEquals(1 to 9, SetupSteps.position(SetupStep.NOTIFICATIONS))
        assertEquals(8 to 9, SetupSteps.position(SetupStep.NOTIFICATION_FORWARDING))
        assertEquals(9 to 9, SetupSteps.position(SetupStep.CLIPBOARD_CODES))
    }

    @Test
    fun everyStepButWelcomeAndDoneCanBeSkippedAndNothingPushesAllow() {
        for (step in SetupStep.entries) {
            val c = SetupSteps.copy(step, none.copy(paired = true, pairedCount = 1, onlyMacName = "Mac"))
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

    @Test
    fun aStepThatBecomesSatisfiedWhileShownMovesOnWithoutAnotherTap() {
        // Pairing: the QR scanner covers the wizard, the scan succeeds, the wizard is back and must not ask to scan again.
        assertTrue(SetupSteps.movesOnBySelf(SetupStep.PAIR, none.copy(paired = true)))
        assertFalse(SetupSteps.movesOnBySelf(SetupStep.PAIR, none))
        assertFalse("Welcome and Done wait for the user", SetupSteps.movesOnBySelf(SetupStep.WELCOME, SetupStatus(true, true, true, true, true, phoneApps = true)))
        assertFalse(SetupSteps.movesOnBySelf(SetupStep.DONE, SetupStatus(true, true, true, true, true, phoneApps = true)))
    }

    @Test
    fun theCameraRingStepComesLastAfterPairingOnlyWhereTheBuildHasIt() {
        val paired = none.copy(paired = true, pairedCount = 1, phoneApps = true, forwarding = true, notifications = true, bluetooth = true, background = true, photos = true, calls = true, twoFactorCodesChosen = true)
        assertEquals(SetupStep.DONE, SetupSteps.next(SetupStep.WELCOME, paired))
        val offered = paired.copy(cameraRingOffered = true)
        assertEquals(SetupStep.CAMERA_RING, SetupSteps.next(SetupStep.WELCOME, offered))
        assertEquals(SetupStep.DONE, SetupSteps.next(SetupStep.WELCOME, offered.copy(cameraRing = true)))
        assertEquals(8 to 10, SetupSteps.position(SetupStep.NOTIFICATION_FORWARDING, offered))
        assertEquals(8 to 9, SetupSteps.position(SetupStep.NOTIFICATION_FORWARDING, paired))
        assertTrue(SetupSteps.copy(SetupStep.CAMERA_RING, offered).body.contains("does not read your screen"))
    }

    @Test
    fun theTwoFactorCodesStepIsAChoiceAfterPairingAskedOnce() {
        val paired = none.copy(paired = true, pairedCount = 1, phoneApps = true, forwarding = true, notifications = true, bluetooth = true, background = true, photos = true, calls = true)
        assertEquals(SetupStep.CLIPBOARD_CODES, SetupSteps.next(SetupStep.WELCOME, paired))
        assertEquals(SetupStep.DONE, SetupSteps.next(SetupStep.WELCOME, paired.copy(twoFactorCodesChosen = true)))
        assertFalse("not before a Mac is paired", SetupSteps.next(SetupStep.WELCOME, none.copy(notifications = true, bluetooth = true, background = true, photos = true)) == SetupStep.CLIPBOARD_CODES)
        assertFalse("a choice is never \"still off\"", SetupStep.CLIPBOARD_CODES in SetupSteps.open(paired))
        assertTrue(SetupSteps.movesOnBySelf(SetupStep.CLIPBOARD_CODES, paired.copy(twoFactorCodesChosen = true)))
        val c = SetupSteps.copy(SetupStep.CLIPBOARD_CODES, paired)
        assertEquals("Send codes to my Mac", c.primary)
        assertEquals("Keep codes on this phone", c.secondary)
        assertTrue(c.body.contains("never sends anything by itself") && c.body.contains("Passwords"))
    }

    @Test
    fun theCodesStepWarnsAboutAnOlderMacOnly() {
        val paired = none.copy(paired = true, pairedCount = 1, onlyMacName = "MacBook")
        assertNull(SetupSteps.codesNote(paired))
        assertTrue(SetupSteps.codesNote(paired.copy(codesMacTooOld = true))!!.contains("Update"))
    }
}
