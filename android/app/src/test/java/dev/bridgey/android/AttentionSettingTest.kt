package dev.bridgey.android

import dev.bridgey.android.AttentionReports.Reason
import dev.bridgey.android.AttentionReports.Result
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** `attention.setting` (AttentionReports.kt; spec R-SET1, OD-29: TX-9, TX-12, TX-13). */
class AttentionSettingTest {
    private val mac = "mac-a"
    private val e1 = "00000000000000a1"
    private val e2 = "00000000000000a2"
    private val challenges = { "0000000000000001" }

    private fun json(vararg pairs: Pair<String, Any>) = JSONObject().apply { pairs.forEach { (k, v) -> put(k, v) } }
    private fun auto(value: Boolean = false) = json("v" to 1, "k" to "attention.setting", "e" to e1, "n" to 5, "auto" to value)
    private fun use() = json("v" to 1, "k" to "attention.setting", "e" to e1, "n" to 5, "use" to true)

    private fun knownMac(): AttentionReports = AttentionReports().also {
        it.accept(mac, AttentionReport(e1, 1, MacState.UNLOCKED, null, null), 0, challenges)
    }

    @Test fun aValidRequestParses() {
        assertEquals(AttentionSettingRequest(e1, 5, false, false), parseAttentionSetting(auto(false)))
        assertEquals(AttentionSettingRequest(e1, 5, true, false), parseAttentionSetting(auto(true)))
        assertEquals(AttentionSettingRequest(e1, 5, null, true), parseAttentionSetting(use()))
    }

    @Test fun aRequestWithAWrongShapeIsRejected() {
        assertNull("both", parseAttentionSetting(auto().put("use", true)))
        assertNull("neither", parseAttentionSetting(json("v" to 1, "k" to "attention.setting", "e" to e1, "n" to 5)))
        assertNull("use false", parseAttentionSetting(json("v" to 1, "k" to "attention.setting", "e" to e1, "n" to 5, "use" to false)))
        assertNull("auto not a boolean", parseAttentionSetting(auto().put("auto", "off")))
        assertNull("unknown field", parseAttentionSetting(auto().put("x", 1)))
        assertNull("wrong kind", parseAttentionSetting(auto().put("k", "attention.report")))
        assertNull("wrong version", parseAttentionSetting(auto().put("v", 2)))
        assertNull("bad epoch", parseAttentionSetting(auto().put("e", "xyz")))
        assertNull("n zero", parseAttentionSetting(auto().put("n", 0)))
        assertNull("n a string", parseAttentionSetting(auto().put("n", "5")))
    }

    @Test fun aRequestNeedsAnEpochTheReportsAlreadyEstablished() {
        assertEquals("a Mac that never reported", Reason.SETTING_EPOCH, AttentionReports().acceptRequest(mac, e1, 5))
        val reports = knownMac()
        assertEquals("an epoch never seen is not adopted", Reason.SETTING_EPOCH, reports.acceptRequest(mac, e2, 5))
        assertTrue(reports.hasReported(mac))
        assertNull(reports.acceptRequest(mac, e1, 2))
    }

    @Test fun aReplayedOrOlderRequestIsDropped() {
        val reports = knownMac()
        assertNull(reports.acceptRequest(mac, e1, 5))
        assertEquals(Reason.DUPLICATE, reports.acceptRequest(mac, e1, 5))
        assertEquals(Reason.STALE_N, reports.acceptRequest(mac, e1, 4))
    }

    @Test fun theSequenceIsSharedWithTheReports() {
        val reports = knownMac()
        assertNull(reports.acceptRequest(mac, e1, 5))
        assertEquals("a later report with a lower n is stale", Result.Dropped(Reason.STALE_N),
            reports.accept(mac, AttentionReport(e1, 3, MacState.UNLOCKED, null, null), 10, challenges))
    }

    @Test fun aRequestWaitsForTheUserAndExpires() {
        val requests = AttentionSettingRequests()
        assertTrue(requests.submit(mac, 1_000))
        assertEquals(setOf(mac), requests.pending(2_000))
        assertTrue(requests.resolve(mac, 3_000))
        assertFalse("spent", requests.resolve(mac, 3_001))
        assertTrue(requests.submit(mac, 10_000))
        assertTrue(requests.pending(10_000 + AttentionSettingRequests.TTL_MS + 1).isEmpty())
        assertFalse("too late", requests.resolve(mac, 10_000 + AttentionSettingRequests.TTL_MS + 1))
    }

    @Test fun aMacCannotLoopThePrompt() {
        val requests = AttentionSettingRequests()
        repeat(3) { assertTrue(requests.submit(mac, it * 1_000L)) }
        assertFalse(requests.submit(mac, 4_000))
        assertTrue("another Mac is not limited", requests.submit("mac-b", 4_000))
        assertTrue("the window moves on", requests.submit(mac, AttentionSettingRequests.WINDOW_MS + 1_000))
    }

    @Test fun forgetAndCancelClearTheWaitingRequest() {
        val requests = AttentionSettingRequests()
        requests.submit(mac, 0)
        requests.cancel(mac)
        assertTrue(requests.pending(1).isEmpty())
        requests.submit(mac, 2)
        requests.forget(mac)
        assertTrue(requests.pending(3).isEmpty())
    }

    @Test fun requestsThatApplyAtOnceAreLimitedPerMac() {
        val requests = AttentionSettingRequests()
        repeat(3) { assertTrue(requests.allowApply(mac, it * 1_000L)) }
        assertFalse(requests.allowApply(mac, 4_000))
        assertTrue(requests.allowApply("mac-b", 4_000))
        assertTrue(requests.allowApply(mac, AttentionSettingRequests.WINDOW_MS + 1_000))
    }
}
