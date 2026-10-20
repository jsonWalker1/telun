package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** P5: Media Continuity over BLE on the phone - MD-10 candidates over a link, transport choice, limits. */
class MediaContinuityBleTest {
    private val macA = "25b15cab-0000-4000-8000-000000000001"
    private val macB = "ff185f1a-0000-4000-8000-000000000002"
    private val sessionA = Any()
    private val allowed: (String) -> Boolean = { true }

    @Test fun aTcpCandidateStaysACandidateOverItsBleLinkWhenTheSessionIsGone() {
        val ble = MediaContinuityBle()
        assertEquals(setOf(macA), ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed).tokens.keys)
        val held = ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed).tokens
        assertEquals(setOf(macA), held.keys)
        assertTrue("the token is the link, not the old session", held.getValue(macA) !== sessionA)
    }

    @Test fun bothTransportsGoneTheCandidateIsReleasedAndALinkAloneNeverMakesOne() {
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), emptyMap(), allowed)
        assertTrue(ble.candidates(emptyMap(), emptyMap(), allowed).tokens.isEmpty())
        assertTrue("released: a link appearing later does not bring it back", ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed).tokens.isEmpty())
        assertTrue("never a TCP candidate: its link alone is not enough", MediaContinuityBle().candidates(emptyMap(), mapOf(macB to "l2"), allowed).tokens.isEmpty())
    }

    @Test fun aLinkToAnotherMacOrALocallyDisabledMacIsNotUsed() {
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), emptyMap(), allowed)
        assertTrue("macB's link does not keep macA", ble.candidates(emptyMap(), mapOf(macB to "l2"), allowed).tokens.isEmpty())
        val other = MediaContinuityBle()
        other.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed)
        assertTrue("media turned off for macA here", other.candidates(emptyMap(), mapOf(macA to "l1")) { false }.tokens.isEmpty())
    }

    @Test fun eachTransportChangeReconcilesExactlyOnceWithTheRealTargetTracker() {
        val ble = MediaContinuityBle()
        val tracker = NotificationTargetTracker()
        fun step(tcp: Map<String, Any>, links: Map<String, String>) = tracker.update(macA, ble.candidates(tcp, links, allowed).tokens).reconcile
        assertEquals("TCP connect: fresh state", macA, step(mapOf(macA to sessionA), mapOf(macA to "l1")))
        assertNull(step(mapOf(macA to sessionA), mapOf(macA to "l1")))
        assertEquals("TCP lost, BLE holds: one fresh state over BLE", macA, step(emptyMap(), mapOf(macA to "l1")))
        assertNull("no repeated resync while nothing changes", step(emptyMap(), mapOf(macA to "l1")))
        val sessionA2 = Any()
        assertEquals("TCP back: the normal resync, once", macA, step(mapOf(macA to sessionA2), mapOf(macA to "l1")))
        assertNull(step(mapOf(macA to sessionA2), mapOf(macA to "l1")))
        assertEquals("a new link session while held is a new path", macA, run { step(emptyMap(), mapOf(macA to "l1")); step(emptyMap(), mapOf(macA to "l2")) })
    }

    @Test fun aMacDroppedWhileOnlyItsLinkHeldItGetsOneNoSessionStateOverTheLink() {
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed)
        assertTrue(ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed).releasedOverLink.isEmpty())
        val off = ble.candidates(emptyMap(), mapOf(macA to "l1")) { false } // media turned off for macA here
        assertEquals(setOf(macA), off.releasedOverLink)
        assertTrue(off.tokens.isEmpty())
        assertTrue("once", ble.candidates(emptyMap(), mapOf(macA to "l1")) { false }.releasedOverLink.isEmpty())
        // A Mac whose link is gone too gets nothing (no path); one with its session back gets features.update instead.
        val gone = MediaContinuityBle().apply { candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed); candidates(emptyMap(), mapOf(macA to "l1"), allowed) }
        assertTrue(gone.candidates(emptyMap(), emptyMap(), allowed).releasedOverLink.isEmpty())
    }

    @Test fun theTargetRuleStillNeverMovesToAnotherMac() {
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), emptyMap(), allowed)
        val eligible = ble.candidates(emptyMap(), emptyMap(), allowed).tokens.keys.toList() // macA fully gone, macB not a candidate
        assertNull("preferred macA unavailable: no fallback", mediaRemoteTarget(macA, macB, eligible))
    }

    @Test fun aStateThatDoesNotFitDropsOnlyItsArtworkAndAnythingElseTooLargeIsNotSent() {
        val small = JSONObject().put("version", 1).put("sequence", 4).toString().toByteArray()
        assertSame("fits: unchanged", small, bleMediaPlaintext("media.remote.state", small))
        val withArtwork = JSONObject().put("version", 1).put("artworkHash", "ab").put("artwork", "x".repeat(20_000)).toString().toByteArray()
        val stripped = bleMediaPlaintext("media.remote.state", withArtwork)
        assertNotNull(stripped)
        val json = JSONObject(String(stripped!!))
        assertFalse(json.has("artwork"))
        assertEquals("ab", json.getString("artworkHash"))
        assertNull("an action that does not fit is not sent", bleMediaPlaintext("media.remote.action", ByteArray(BleWire.MAX_MESSAGE_PLAINTEXT + 1)))
        val hugeWithoutArtwork = JSONObject().put("title", "t".repeat(9_000)).toString().toByteArray()
        assertNull(bleMediaPlaintext("media.remote.state", hugeWithoutArtwork))
    }

    @Test fun linkMessagesAreLimitedToAcceptedKindsAndSize() {
        val payload = """{"version":1}""".toByteArray()
        val message = BleWire.appMessage("media.remote.action", payload)!!
        assertArrayEquals(payload, BleWire.parseAppMessage(message, setOf("media.remote.action"))!!.second)
        assertNull(BleWire.parseAppMessage(BleWire.appMessage("clipboard.update", payload)!!, setOf("media.remote.action")))
        assertNull(BleWire.appMessage("media.remote.action", ByteArray(BleWire.MAX_MESSAGE_PLAINTEXT + 1)))
        assertNull(BleWire.parseAppMessage(JSONObject().put("t", "msg").put("kind", "media.remote.action").put("p", "a".repeat(BleWire.MAX_MESSAGE_PLAINTEXT + 1)), setOf("media.remote.action")))
    }

    @Test fun aDuplicateCommandOverEitherTransportIsExecutedOnce() {
        // The TCP and BLE receive paths share one MediaActionIdempotency (executeMediaRemoteAction).
        var clock = 0L
        val guard = MediaActionIdempotency(now = { clock })
        var executions = 0
        val overTcp = guard.handle(macA, "6f1c2b3a-0000-4000-8000-00000000000a") { executions++; true to null }
        clock += 5_000
        val overBle = guard.handle(macA, "6f1c2b3a-0000-4000-8000-00000000000a") { executions++; true to null }
        assertEquals(1, executions)
        assertEquals((overTcp as MediaActionIdempotency.Result.Executed).outcome, (overBle as MediaActionIdempotency.Result.Replayed).outcome)
    }
}
