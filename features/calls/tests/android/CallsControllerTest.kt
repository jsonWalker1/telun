package dev.telun.android

import android.app.Notification
import android.telephony.TelephonyManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Tests for the call-state resolution/action logic extracted into CallsController.kt.
 * Moved verbatim from ForwardedNotificationRegistryTest (pre-extraction) plus new coverage
 * for previously untested pure functions (systemCallActionCandidates).
 */
class CallsControllerTest {
    @Test fun readsBoundedCallTypeWithoutPhonePermissions() {
        assertTrue(notificationCallType(1) == "incoming")
        assertTrue(notificationCallType(2) == "ongoing")
        assertTrue(notificationCallType(99) == "unknown")
    }

    @Test fun mapsPlatformPhoneStateWithoutReadingCallHistory() {
        assertTrue(telephonyCallType(TelephonyManager.CALL_STATE_RINGING) == "incoming")
        assertTrue(telephonyCallType(TelephonyManager.CALL_STATE_OFFHOOK) == "ongoing")
        assertTrue(telephonyCallType(TelephonyManager.CALL_STATE_IDLE) == "idle")
    }

    @Test fun exposesRequiredCallStyleActionsWhenPhoneAppDoesNotPublishRegularActions() {
        assertTrue(callStyleFallbackActions("incoming").map { it.title } == listOf("Decline", "Answer"))
        assertTrue(callStyleFallbackActions("ongoing").map { it.title } == listOf("Hang Up"))
        assertTrue(callStyleFallbackActions("screening").map { it.title } == listOf("Hang Up", "Answer"))
        assertTrue(callStyleFallbackActions("unknown").isEmpty())
    }

    @Test fun declineFallsBackToHangUpWhenTheNotificationHasNoDeclineIntent() {
        // HW 2026-12-27: an answered Samsung call without the Phone permission resolves to "incoming" and has only a
        // hang-up intent; the Mac showed the call with no button at all.
        assertTrue(fallbackCallActionExtra(Notification.EXTRA_DECLINE_INTENT) == Notification.EXTRA_HANG_UP_INTENT)
        assertTrue(fallbackCallActionExtra(Notification.EXTRA_ANSWER_INTENT) == null)
        assertTrue(fallbackCallActionExtra(Notification.EXTRA_HANG_UP_INTENT) == null)
    }

    @Test fun requiredCallIntentsOverrideAnIncorrectReportedCallType() {
        assertTrue(resolvedNotificationCallType("ongoing", hasAnswer = true, hasDecline = true, hasHangUp = false) == "incoming")
        assertTrue(resolvedNotificationCallType("incoming", hasAnswer = false, hasDecline = false, hasHangUp = true) == "ongoing")
        assertTrue(resolvedNotificationCallType("unknown", hasAnswer = true, hasDecline = false, hasHangUp = true) == "screening")
        assertTrue(resolvedNotificationCallType("incoming", hasAnswer = false, hasDecline = false, hasHangUp = false) == "incoming")
        assertTrue(resolvedNotificationCallType("ongoing", hasAnswer = true, hasDecline = true, hasHangUp = true) == "ongoing")
    }

    // CALLS MVP A: telephony vs VoIP sources and what each may use

    @Test fun classifiesTelephonyCallsByPhoneUidOrDialerAndEverythingElseAsVoip() {
        val dialers = setOf("com.samsung.android.dialer")
        assertTrue(isTelephonyCallSource("com.samsung.android.incallui", PHONE_UID, dialers))
        assertTrue(isTelephonyCallSource("com.samsung.android.dialer", 10123, dialers))
        assertTrue(isTelephonyCallSource("com.google.android.dialer", null, setOf("com.google.android.dialer")))
        assertFalse(isTelephonyCallSource("com.whatsapp", 10365, dialers))
        assertTrue(isTelephonyCallSource("com.samsung.android.incallui", null, dialers)) // API < 29: no uid
        assertFalse(isTelephonyCallSource("org.thoughtcrime.securesms", 10400, emptySet()))
    }

    @Test fun onlyTelephonyCallsUseTelecomControlsTelephonyStateAndAudioRoutes() {
        assertEquals(CallSourcePolicy(true, true, true), callSourcePolicy(isTelephonyCall = true, canControlSystemCalls = true, callType = "incoming"))
        assertEquals(CallSourcePolicy(true, true, false), callSourcePolicy(isTelephonyCall = true, canControlSystemCalls = true, callType = "ongoing"))
        assertEquals(CallSourcePolicy(true, false, true), callSourcePolicy(isTelephonyCall = true, canControlSystemCalls = false, callType = "incoming"))
        // VoIP: never TelecomManager, never the phone's routes - even with call integration on.
        assertEquals(CallSourcePolicy(false, false, false), callSourcePolicy(isTelephonyCall = false, canControlSystemCalls = true, callType = "incoming"))
    }

    @Test fun samsungFullScreenCallIntentOverridesItsIncorrectOngoingType() {
        assertTrue(
            resolvedNotificationCallType(
                reportedType = "ongoing",
                hasAnswer = false,
                hasDecline = false,
                hasHangUp = true,
                hasFullScreenIntent = true,
            ) == "incoming",
        )
        assertTrue(
            resolvedNotificationCallType(
                reportedType = "ongoing",
                hasAnswer = false,
                hasDecline = false,
                hasHangUp = true,
                hasFullScreenIntent = false,
            ) == "ongoing",
        )
    }

    @Test fun answeredSamsungCallWithoutPhonePermissionIsOngoingByItsChronometer() {
        // HW 2026-12-27: the answered call kept the full-screen intent and ended on the Mac as missed after 20 min.
        assertEquals(
            "ongoing",
            resolvedNotificationCallType("ongoing", hasAnswer = false, hasDecline = false, hasHangUp = true,
                hasFullScreenIntent = true, showsChronometer = true),
        )
        // Ringing (no chronometer) stays incoming; the phone state still wins over the chronometer.
        assertEquals(
            "incoming",
            resolvedNotificationCallType("ongoing", hasAnswer = false, hasDecline = false, hasHangUp = true,
                hasFullScreenIntent = true, showsChronometer = false),
        )
        assertEquals(
            "incoming",
            resolvedNotificationCallType("ongoing", hasAnswer = false, hasDecline = false, hasHangUp = true,
                hasFullScreenIntent = true, telephonyCallType = "incoming", showsChronometer = true),
        )
    }

    @Test fun telephonyStateOverridesAmbiguousSamsungNotificationSignals() {
        assertTrue(
            resolvedNotificationCallType(
                reportedType = "ongoing",
                hasAnswer = false,
                hasDecline = false,
                hasHangUp = true,
                hasFullScreenIntent = true,
                telephonyCallType = "incoming",
            ) == "incoming",
        )
        assertTrue(
            resolvedNotificationCallType(
                reportedType = "ongoing",
                hasAnswer = false,
                hasDecline = false,
                hasHangUp = true,
                hasFullScreenIntent = true,
                telephonyCallType = "ongoing",
            ) == "ongoing",
        )
    }

    @Test fun systemCallControlsMatchTheResolvedCallState() {
        assertTrue(systemCallActionTitles("incoming") == listOf("Decline", "Answer"))
        assertTrue(systemCallActionTitles("ongoing") == listOf("Hang Up"))
        assertTrue(systemCallActionTitles("screening") == listOf("Hang Up", "Answer"))
        assertTrue(systemCallActionTitles("unknown").isEmpty())
    }

    @Test fun ongoingCallPostsUseASettleDelayToSuppressTerminalSamsungUpdates() {
        assertTrue(shouldDelayCallPost("ongoing"))
        assertTrue(!shouldDelayCallPost("incoming"))
        assertTrue(!shouldDelayCallPost(null))
    }

    @Test fun systemCallActionCandidatesPairEachTitleWithItsTelecomAction() {
        val incoming = systemCallActionCandidates("incoming")
        assertTrue(incoming.map { it.title } == listOf("Decline", "Answer"))
        assertTrue(incoming.first { it.title == "Decline" }.systemCallAction == SystemCallAction.END)
        assertTrue(incoming.first { it.title == "Answer" }.systemCallAction == SystemCallAction.ANSWER)

        val ongoing = systemCallActionCandidates("ongoing")
        assertTrue(ongoing.single().title == "Hang Up")
        assertTrue(ongoing.single().systemCallAction == SystemCallAction.END)

        assertTrue(systemCallActionCandidates("unknown").isEmpty())
    }

    @Test fun systemCallActionCandidatesCarryNoPendingIntentOrRemoteInput() {
        // System call actions are executed via TelecomManager, never by replaying a
        // phone-app PendingIntent, so candidates must not carry one.
        systemCallActionCandidates("screening").forEach { candidate ->
            assertTrue(candidate.pendingIntent == null)
            assertTrue(candidate.remoteInputs.isEmpty())
        }
    }

}
