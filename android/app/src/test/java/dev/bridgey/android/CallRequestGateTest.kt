package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Test

/** Direct calls never follow attention (security review 2026-11-30, A1; CallRequestGate.kt). */
class CallRequestGateTest {
    private val home = "mac-home"
    private val work = "mac-work"

    @Test fun onlyTheDirectCallMacCallsAsSet() {
        assertEquals(CallGate.AS_SET, callRequestGate(home, legacyPeerId = work, directCallDeviceId = home, servesPhoneApps = false))
        assertEquals(CallGate.ASK, callRequestGate(work, legacyPeerId = work, directCallDeviceId = home, servesPhoneApps = false))
    }

    @Test fun anotherMacIsAskedOnlyFromItsPhoneWindowOtherwiseRefused() {
        assertEquals(CallGate.ASK, callRequestGate(work, legacyPeerId = home, directCallDeviceId = home, servesPhoneApps = true))
        assertEquals(CallGate.REFUSE, callRequestGate(work, legacyPeerId = home, directCallDeviceId = home, servesPhoneApps = false))
    }

    @Test fun withNoDirectCallMacNobodyCallsAsSet() {
        assertEquals(CallGate.ASK, callRequestGate(home, legacyPeerId = home, directCallDeviceId = null, servesPhoneApps = false))
    }

    @Test fun holdingAttentionGivesNothingHere() {
        // The gate has no attention input at all: a Mac that took attention with a user action is
        // judged like any other Mac.
        val tracker = AttentionTracker()
        tracker.claim(work, listOf(AttentionCandidate(work, tcp = true, ble = false, order = 1)), 0)
        assertEquals(work, tracker.target)
        assertEquals(CallGate.REFUSE, callRequestGate(work, legacyPeerId = home, directCallDeviceId = home, servesPhoneApps = false))
    }
}
