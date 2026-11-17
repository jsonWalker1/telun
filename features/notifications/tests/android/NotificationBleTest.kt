package dev.bridgey.android

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** BLE CONTROL PLANE: the BLE form of notifications.post and the preferred-Mac-only link target. */
class NotificationBleTest {
    private fun post(text: String = "Ahoj", title: String = "Karolína", icon: String? = "A".repeat(20_000), callType: String? = null) =
        JSONObject()
            .put("packageName", "com.whatsapp").put("applicationName", "WhatsApp")
            .put("notificationId", "a".repeat(64)).put("title", title).put("text", text)
            .put("timestamp", 1L).put("hasSound", true)
            .apply { icon?.let { put("applicationIcon", it) } }
            .apply { callType?.let { put("callType", it) } }
            .put("availableAudioRoutes", JSONArray(listOf("SPEAKER")))
            .put("actions", JSONArray().put(JSONObject().put("actionToken", "b".repeat(64)).put("title", "Reply").put("allowsReply", true)))
            .toString().toByteArray()

    private fun parse(bytes: ByteArray) = JSONObject(String(bytes, Charsets.UTF_8))

    @Test fun theBleFormHasNoIconNoActionsNoRoutesAndKeepsTheContent() {
        val ble = parse(bleNotificationPlaintext(post())!!)
        assertFalse(ble.has("applicationIcon"))
        assertFalse(ble.has("availableAudioRoutes"))
        assertEquals(0, ble.getJSONArray("actions").length())
        assertEquals("Karolína", ble.getString("title"))
        assertEquals("Ahoj", ble.getString("text"))
        assertEquals("a".repeat(64), ble.getString("notificationId"))
    }

    @Test fun itIsPaddedToAFixedBucketSoItsLengthHidesTheContentLength() {
        val short = bleNotificationPlaintext(post(text = "ok"))!!
        val longer = bleNotificationPlaintext(post(text = "a message that is clearly longer than the other one"))!!
        assertEquals(1024, short.size)
        assertEquals(short.size, longer.size)
        assertEquals(2048, bleNotificationPlaintext(post(text = "x".repeat(1_500)))!!.size)
    }

    @Test fun anOversizedPostIsShortenedDeterministicallyToTheRealLimitNeverFragmented() {
        val huge = post(text = "ž".repeat(8_192), title = "t".repeat(1_024))
        val first = bleNotificationPlaintext(huge)!!
        assertEquals(BleWire.MAX_MESSAGE_PLAINTEXT, first.size)
        assertTrue(first.contentEquals(bleNotificationPlaintext(huge)!!))
        val ble = parse(first)
        assertTrue(ble.getString("text").isNotEmpty())
        assertEquals("t".repeat(1_024), ble.getString("title"))
        assertTrue("ž".repeat(8_192).startsWith(ble.getString("text")))
    }

    @Test fun theTitleIsShortenedOnlyAfterTheTextIsGone() {
        val ble = parse(bleNotificationPlaintext(post(text = "x".repeat(500), title = "t".repeat(2_000)), budget = 1_200)!!)
        assertEquals("", ble.getString("text"))
        assertTrue(ble.getString("title").isNotEmpty())
    }

    @Test fun aSplitEmojiNeverLeavesAHalfSurrogate() {
        for (budget in 1_990..2_010) {
            val text = parse(bleNotificationPlaintext(post(text = "😀".repeat(3_000)), budget = budget)!!).getString("text")
            assertTrue(text.isNotEmpty())
            assertFalse(text.last().isHighSurrogate())
        }
    }

    @Test fun aCallKeepsItsActionsAndRoutesButNotItsIcon() {
        val ble = parse(bleNotificationPlaintext(post(callType = "incoming"))!!)
        assertEquals("incoming", ble.getString("callType"))
        assertEquals(1, ble.getJSONArray("actions").length())
        assertEquals("SPEAKER", ble.getJSONArray("availableAudioRoutes").getString(0))
        assertFalse(ble.has("applicationIcon"))
    }

    @Test fun invalidPayloadsNeverGoOverBle() {
        assertNull(bleNotificationPlaintext("not json".toByteArray()))
        assertNull("does not fit even without title and text", bleNotificationPlaintext(post(text = "", title = "x".repeat(500)), budget = 150))
    }

    private val preferred = "25b15cab-0000-4000-8000-000000000001"
    private val other = "ff185f1a-0000-4000-8000-000000000002"

    @Test fun onlyThePreferredMacWithoutASessionWithALinkAndOfferedIsALinkTarget() {
        val links = mapOf(preferred to "l1", other to "l2")
        assertEquals(preferred to "l1", notificationLinkCandidate(preferred, links, emptySet(), offered = { true }))
        assertNull("no preferred Mac: nobody over BLE", notificationLinkCandidate(null, links, emptySet(), offered = { true }))
        assertNull("a session exists: the session decides", notificationLinkCandidate(preferred, links, setOf(preferred), offered = { true }))
        assertNull("no link", notificationLinkCandidate(preferred, mapOf(other to "l2"), emptySet(), offered = { true }))
        assertNull("grant revoked / not offered", notificationLinkCandidate(preferred, links, emptySet(), offered = { false }))
        assertNull("another trusted Mac never", notificationLinkCandidate(preferred, mapOf(other to "l2"), emptySet(), offered = { true }))
    }

    @Test fun oneStableTokenPerLinkAndANewOneForANewLink() {
        val tokens = NotificationLinkTokens()
        val first = tokens.token(preferred, "l1")
        assertTrue(first === tokens.token(preferred, "l1"))
        val second = tokens.token(preferred, "l2")
        assertTrue(first !== second)
        tokens.forget(preferred)
        assertTrue(second !== tokens.token(preferred, "l2"))
    }

    @Test fun aLinkTargetIsReconciledOnceAndATcpReturnIsReconciledAgain() {
        val tracker = NotificationTargetTracker()
        val tokens = NotificationLinkTokens()
        val session = Any()
        assertEquals(preferred, tracker.update(preferred, mapOf(preferred to session)).reconcile)
        // TCP gone, link up: one reconciliation over the link, not one per refresh.
        assertEquals(preferred, tracker.update(preferred, mapOf(preferred to tokens.token(preferred, "l1"))).reconcile)
        assertNull(tracker.update(preferred, mapOf(preferred to tokens.token(preferred, "l1"))).reconcile)
        // TCP back: the existing authoritative reconciliation (resync + sync) runs again.
        assertEquals(preferred, tracker.update(preferred, mapOf(preferred to Any())).reconcile)
        assertNotNull(tracker.target)
    }

    @Test fun aMacEligibleOverTcpStaysRememberedWithoutItsSessionUntilASessionShowsOtherwise() {
        val remembered = RememberedNotificationMacs()
        assertFalse(preferred in remembered)
        remembered.update(overTcp = setOf(preferred), sessions = setOf(preferred))
        remembered.update(overTcp = emptySet(), sessions = emptySet()) // Wi-Fi off: no session, no capabilities
        assertTrue("still evidence that it takes notifications", preferred in remembered)
        remembered.update(overTcp = emptySet(), sessions = setOf(preferred)) // its session says: not eligible
        assertFalse(preferred in remembered)
        remembered.update(overTcp = setOf(preferred), sessions = setOf(preferred))
        remembered.forget(preferred)
        assertFalse("Forget", preferred in remembered)
        assertFalse("never seen over TCP", other in remembered)
    }
}
