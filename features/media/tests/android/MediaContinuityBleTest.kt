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

    @Test fun aSessionLostWithoutAnyLinkIsReleasedAtOnceAsBeforeP5() {
        // MD-10 unchanged for a Mac that was never reachable over BLE: no grace, a later link is not enough.
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), emptyMap(), allowed, nowMs = 0)
        assertTrue(ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 1).tokens.isEmpty())
        assertTrue("released: a link appearing later does not bring it back", ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed, nowMs = 2).tokens.isEmpty())
        assertTrue("never a TCP candidate: its link alone is not enough", MediaContinuityBle().candidates(emptyMap(), mapOf(macB to "l2"), allowed).tokens.isEmpty())
    }

    @Test fun aLinkDropWhileHeldIsAGraceAndTheSameMacResumesOnItsNextLink() {
        // Test 5: a temporary transport loss is not the end of the Mac's role as the target.
        val ble = MediaContinuityBle(graceMs = 60_000)
        val tracker = NotificationTargetTracker()
        fun step(tcp: Map<String, Any>, links: Map<String, String>, now: Long) =
            ble.candidates(tcp, links, allowed, nowMs = now).also { tracker.update(macA, it.tokens) }
        step(mapOf(macA to sessionA), mapOf(macA to "l1"), 0)
        step(emptyMap(), mapOf(macA to "l1"), 1_000)
        val waiting = step(emptyMap(), emptyMap(), 2_000)
        assertEquals("still the candidate (no transport)", setOf(macA), waiting.tokens.keys)
        assertEquals(setOf(macA), waiting.waiting)
        assertNull("nothing to resync while waiting", tracker.update(macA, ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 3_000).tokens).reconcile)
        val back = ble.candidates(emptyMap(), mapOf(macA to "l2"), allowed, nowMs = 20_000)
        assertTrue(back.waiting.isEmpty())
        assertEquals("the new link resyncs it once", macA, tracker.update(macA, back.tokens).reconcile)
    }

    @Test fun theGraceEndsAndThenTheMacIsReleased() {
        val ble = MediaContinuityBle(graceMs = 60_000)
        ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed, nowMs = 0)
        ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed, nowMs = 500)
        val waiting = ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 1_000)
        assertEquals("re-evaluate exactly when the grace ends", 61_000L, waiting.graceEndsAtMs)
        assertEquals(setOf(macA), ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 60_999).tokens.keys)
        val ended = ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 61_000)
        assertTrue(ended.tokens.isEmpty())
        assertNull(ended.graceEndsAtMs)
        assertTrue("released: a later link does not revive it", ble.candidates(emptyMap(), mapOf(macA to "l3"), allowed, nowMs = 62_000).tokens.isEmpty())
    }

    @Test fun mediaTurnedOffOrForgottenEndsTheGraceAtOnce() {
        val off = MediaContinuityBle()
        off.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed, nowMs = 0)
        off.candidates(emptyMap(), mapOf(macA to "l1"), allowed, nowMs = 1)
        assertEquals(setOf(macA), off.candidates(emptyMap(), emptyMap(), allowed, nowMs = 2).waiting)
        assertTrue(off.candidates(emptyMap(), emptyMap(), { false }, nowMs = 2).tokens.isEmpty())
        val forgotten = MediaContinuityBle()
        forgotten.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed, nowMs = 0)
        forgotten.candidates(emptyMap(), mapOf(macA to "l1"), allowed, nowMs = 1)
        assertEquals(setOf(macA), forgotten.candidates(emptyMap(), emptyMap(), allowed, nowMs = 2).waiting)
        forgotten.forget(macA)
        assertTrue(forgotten.candidates(emptyMap(), mapOf(macA to "l2"), allowed, nowMs = 2).tokens.isEmpty())
    }

    @Test fun aMacThatLosesSessionAndLinkTogetherIsReleasedAtOnceLikeTheMacDoes() {
        // Only a Mac carried by its link alone waits (the Mac's held player needs the same).
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed, nowMs = 0)
        val r = ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 1)
        assertTrue(r.tokens.isEmpty())
        assertTrue(r.waiting.isEmpty())
    }

    @Test fun aMacWithASessionButNoMediaOfferedIsNeverACandidateOverItsLink() {
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed, nowMs = 0)
        val r = ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed, nowMs = 1, sessionUp = setOf(macA))
        assertTrue("its session says it no longer takes media", r.tokens.isEmpty())
    }

    @Test fun aSecondDropWithinTheGraceDoesNotExtendTheFirstOne() {
        val ble = MediaContinuityBle(graceMs = 60_000)
        ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed, nowMs = 0)
        ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed, nowMs = 1)
        ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 1_000)
        ble.candidates(emptyMap(), mapOf(macA to "l2"), allowed, nowMs = 10_000)
        assertEquals("a link that came back ended the wait", null, ble.candidates(emptyMap(), mapOf(macA to "l2"), allowed, nowMs = 10_001).graceEndsAtMs)
        assertEquals("a new drop starts a new grace", 90_000L, ble.candidates(emptyMap(), emptyMap(), allowed, nowMs = 30_000).graceEndsAtMs)
    }

    @Test fun bluetoothOffWithAHealthySessionChangesNothing() {
        // Test 2: losing the link while the session is up keeps the session as the candidate token.
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed, nowMs = 0)
        val r = ble.candidates(mapOf(macA to sessionA), emptyMap(), allowed, nowMs = 1)
        assertSame(sessionA, r.tokens.getValue(macA))
        assertTrue(r.waiting.isEmpty())
        assertTrue(r.releasedOverLink.isEmpty())
    }

    // region Media states over BLE: latest wins

    private class Clock(var t: Long = 0)
    private fun coalescer(clock: Clock, scheduled: MutableList<Pair<Long, () -> Unit>>) =
        BleMediaStateCoalescer(minIntervalMs = 250, now = { clock.t }, schedule = { d, b -> scheduled += d to b })

    @Test fun aBurstOfStatesSendsTheFirstAtOnceAndOnlyTheNewestAfterwards() {
        val clock = Clock()
        val scheduled = mutableListOf<Pair<Long, () -> Unit>>()
        val c = coalescer(clock, scheduled)
        val sent = mutableListOf<Int>()
        assertTrue(c.offer(macA) { sent += 1; true })
        repeat(80) { i -> clock.t += 4; assertTrue(c.offer(macA) { sent += i + 2; true }) }
        assertEquals(listOf(1), sent)
        assertEquals("one flush scheduled for the whole burst", 1, scheduled.size)
        assertEquals(250L - 4, scheduled[0].first)
        clock.t = 250; scheduled[0].second()
        assertEquals("the newest state, once", listOf(1, 81), sent)
    }

    @Test fun separateMacsAndSpacedStatesAreNotDelayed() {
        val clock = Clock()
        val scheduled = mutableListOf<Pair<Long, () -> Unit>>()
        val c = coalescer(clock, scheduled)
        var sends = 0
        c.offer(macA) { sends++; true }
        c.offer(macB) { sends++; true }
        clock.t = 300
        c.offer(macA) { sends++; true }
        assertEquals(3, sends)
        assertTrue(scheduled.isEmpty())
    }

    @Test fun aForgottenMacsPendingStateIsDropped() {
        val clock = Clock()
        val scheduled = mutableListOf<Pair<Long, () -> Unit>>()
        val c = coalescer(clock, scheduled)
        var sends = 0
        c.offer(macA) { sends++; true }
        c.offer(macA) { sends++; true }
        c.forget(macA)
        scheduled.single().second()
        assertEquals(1, sends)
    }

    // endregion

    @Test fun aLinkToAnotherMacOrALocallyDisabledMacIsNotUsed() {
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), emptyMap(), allowed)
        assertTrue("macB's link does not keep macA", ble.candidates(emptyMap(), mapOf(macB to "l2"), allowed).tokens.isEmpty())
        val other = MediaContinuityBle()
        other.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed)
        assertTrue("media turned off for macA here", other.candidates(emptyMap(), mapOf(macA to "l1"), locallyAllowed = { false }).tokens.isEmpty())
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
        val off = ble.candidates(emptyMap(), mapOf(macA to "l1"), locallyAllowed = { false }) // media turned off for macA here
        assertEquals(setOf(macA), off.releasedOverLink)
        assertTrue(off.tokens.isEmpty())
        assertTrue("once", ble.candidates(emptyMap(), mapOf(macA to "l1"), locallyAllowed = { false }).releasedOverLink.isEmpty())
        // A Mac whose link is gone too gets nothing (no path); one with its session back gets features.update instead.
        val gone = MediaContinuityBle().apply { candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed); candidates(emptyMap(), mapOf(macA to "l1"), allowed) }
        assertTrue(gone.candidates(emptyMap(), emptyMap(), allowed).releasedOverLink.isEmpty())
    }

    @Test fun aMacWithNoRouteLeftIsNoMediaCandidate() {
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), emptyMap(), allowed)
        val eligible = ble.candidates(emptyMap(), emptyMap(), allowed).tokens.keys // macA fully gone, macB not a candidate
        // Now Playing is on the attention Mac only while it is eligible here (PairingCoordinator.refreshMediaTarget).
        assertFalse(macA in eligible)
        assertFalse(macB in eligible)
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

    @Test fun afterARestartALinkThatTakesMediaIsACandidateWithoutASession() {
        // PROD-37: no TCP memory (the app restarted, no Wi-Fi), the Mac's link and its feature state are enough.
        val takes: (String) -> Boolean? = { it == macB }
        assertEquals(setOf(macB), MediaContinuityBle().candidates(emptyMap(), mapOf(macB to "l2"), allowed, linkTakesMedia = takes).tokens.keys)
        assertTrue("media off here", MediaContinuityBle().candidates(emptyMap(), mapOf(macB to "l2"), { false }, linkTakesMedia = takes).tokens.isEmpty())
        assertTrue("the Mac does not take media", MediaContinuityBle().candidates(emptyMap(), mapOf(macA to "l1"), allowed, linkTakesMedia = takes).tokens.isEmpty())
        assertTrue("its session is up without media: never over the link",
            MediaContinuityBle().candidates(emptyMap(), mapOf(macB to "l2"), allowed, sessionUp = setOf(macB), linkTakesMedia = takes).tokens.isEmpty())
    }

    @Test fun aMacOverItsLinkThatStopsTakingMediaIsReleased() {
        // Security review 2026-11-29 F3: its features.link opt-out is honoured, not ignored.
        val ble = MediaContinuityBle()
        var media: Boolean? = true
        assertEquals(setOf(macB), ble.candidates(emptyMap(), mapOf(macB to "l2"), allowed, linkTakesMedia = { media }).tokens.keys)
        media = false
        val after = ble.candidates(emptyMap(), mapOf(macB to "l2"), allowed, linkTakesMedia = { media })
        assertTrue(after.tokens.isEmpty())
        assertEquals(setOf(macB), after.releasedOverLink)
    }

    @Test fun anUnknownCapabilityKeepsATcpRememberedMacAsBefore() {
        // P5 unchanged: without any recorded capability a former TCP candidate stays over its link.
        val ble = MediaContinuityBle()
        ble.candidates(mapOf(macA to sessionA), mapOf(macA to "l1"), allowed)
        assertEquals(setOf(macA), ble.candidates(emptyMap(), mapOf(macA to "l1"), allowed, linkTakesMedia = { null }).tokens.keys)
    }
}
