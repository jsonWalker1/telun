package dev.bridgey.android

import dev.bridgey.android.RecordLayerV2.Channel
import dev.bridgey.android.RecordLayerV2.Direction
import dev.bridgey.android.RecordLayerV2.Failure
import dev.bridgey.android.RecordLayerV2.Instance
import dev.bridgey.android.RecordLayerV2.Role
import java.io.File
import java.util.Properties
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Security v2 P1: Record Layer v2 (protocol/record-layer-v2.md). Shared vectors with
 * RecordLayerV2Tests.swift; every negative case must fail closed.
 */
class RecordLayerV2Test {
    private val vector = Properties().apply {
        File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/record-v2.properties")
            .reader(Charsets.UTF_8)
            .use { load(it) }
    }

    // region Vectors

    @Test
    fun expandLabelMatchesRfc8448Trace() {
        val secret = hex("rfc8448.secret")
        assertArrayEquals(hex("rfc8448.key"), RecordLayerV2.expandLabel(secret, "key", ByteArray(0), 16, prefix = "tls13 "))
        assertArrayEquals(hex("rfc8448.iv"), RecordLayerV2.expandLabel(secret, "iv", ByteArray(0), 12, prefix = "tls13 "))
    }

    @Test
    fun keyScheduleMatchesSharedVectors() {
        val schedule = RecordKeySchedule(hex("trafficSecret"))
        assertArrayEquals(hex("sid"), schedule.sessionId)
        assertArrayEquals(hex("instance.ctl"), Instance.CONTROL)
        assertArrayEquals(hex("instance.input1"), Instance.counter(Role.INITIATOR, 1))
        assertArrayEquals(hex("instance.input2"), Instance.counter(Role.INITIATOR, 2))
        assertArrayEquals(hex("instance.inputR1"), Instance.counter(Role.RESPONDER, 1))
        assertArrayEquals(hex("instance.ble"), Instance.bleLink(vector.getProperty("bleLinkId")))
        val cases = listOf("ctl" to Channel.CONTROL, "input1" to Channel.INPUT, "input2" to Channel.INPUT, "inputR1" to Channel.INPUT, "ble" to Channel.BLE)
        for ((name, channel) in cases) {
            for (direction in Direction.values()) {
                val keys = schedule.directionKeys(channel, hex("instance.$name"), direction)
                assertArrayEquals("$name ${direction.label}", hex("key.$name.${direction.label}"), keys.key)
                assertArrayEquals("$name ${direction.label}", hex("iv.$name.${direction.label}"), keys.iv)
            }
        }
    }

    @Test
    fun sealedRecordsMatchSharedVectors() {
        val schedule = RecordKeySchedule(hex("trafficSecret"))
        val (control, _) = schedule.open(Channel.CONTROL, Instance.CONTROL, Role.INITIATOR)
        assertArrayEquals(hex("record.ctl.i2r.0"), control.seal(hex("plaintext.ctl.i2r.0")))
        assertArrayEquals(hex("record.ctl.i2r.1"), control.seal(hex("plaintext.ctl.i2r.1")))
        val (input, _) = schedule.open(Channel.INPUT, hex("instance.input1"), Role.RESPONDER)
        assertArrayEquals(hex("record.input1.r2i.0"), input.seal(hex("plaintext.input1.r2i.0")))
        val (ble, _) = schedule.open(Channel.BLE, hex("instance.ble"), Role.INITIATOR)
        assertArrayEquals(hex("record.ble.i2r.0"), ble.seal(hex("plaintext.ble.i2r.0")))
    }

    @Test
    fun vectorRecordsOpenOnTheReceivingSide() {
        val (_, opener) = RecordKeySchedule(hex("trafficSecret")).open(Channel.CONTROL, Instance.CONTROL, Role.RESPONDER)
        assertArrayEquals(hex("plaintext.ctl.i2r.0"), opener.open(hex("record.ctl.i2r.0")))
        assertArrayEquals(hex("plaintext.ctl.i2r.1"), opener.open(hex("record.ctl.i2r.1")))
    }

    // endregion

    // region Round trip and ordering

    @Test
    fun roundTripInBothDirections() {
        val (initiator, responder) = pair()
        repeat(5) { i ->
            val message = "i2r $i".toByteArray()
            assertArrayEquals(message, responder.second.open(initiator.first.seal(message)))
            val reply = "r2i $i".toByteArray()
            assertArrayEquals(reply, initiator.second.open(responder.first.seal(reply)))
        }
        assertEquals(5L, initiator.first.nextSequence)
    }

    @Test
    fun replayIsRejectedAndClosesTheOpener() {
        val (initiator, responder) = pair()
        val record = initiator.first.seal("find.start".toByteArray())
        responder.second.open(record)
        expect(Failure.REJECTED) { responder.second.open(record) }
        // Fail closed: even the next authentic record is refused now.
        val next = initiator.first.seal("next".toByteArray())
        expect(Failure.CLOSED) { responder.second.open(next) }
        assertTrue(responder.second.isClosed)
    }

    @Test
    fun duplicateOldAndSkippedSequencesAreRejected() {
        // Old sequence: a record from before the latest one.
        var (initiator, responder) = pair()
        val first = initiator.first.seal("0".toByteArray())
        val second = initiator.first.seal("1".toByteArray())
        responder.second.open(first)
        responder.second.open(second)
        expect(Failure.REJECTED) { responder.second.open(first) }

        // Reorder / gap: a "higher sequence" is never accepted ahead of its turn (F6).
        pair().let { initiator = it.first; responder = it.second }
        initiator.first.seal("dropped".toByteArray())
        val later = initiator.first.seal("later".toByteArray())
        expect(Failure.REJECTED) { responder.second.open(later) }
    }

    // endregion

    // region Tampering

    @Test
    fun modifiedCiphertextTagAndHeaderAreRejected() {
        val record = pair().first.first.seal("clipboard.update".toByteArray())
        for (index in listOf(0, 1, 2, 3, 6, RecordLayerV2.HEADER_BYTES, record.size - 1)) {
            val (_, responder) = pair()
            val forged = record.copyOf()
            forged[index] = (forged[index].toInt() xor 1).toByte()
            expect(Failure.REJECTED, "byte $index") { responder.second.open(forged) }
        }
    }

    @Test
    fun forgedHeaderWithConsistentLengthIsRejected() {
        val record = pair().first.first.seal("input event".toByteArray())
        for ((offset, value) in listOf(1 to Channel.INPUT.wire, 2 to Direction.R2I.wire, 0 to 1.toByte())) {
            val (_, responder) = pair()
            val forged = record.copyOf()
            forged[offset] = value
            expect(Failure.REJECTED) { responder.second.open(forged) }
        }
    }

    @Test
    fun modifiedAssociatedDataIsRejected() {
        // Same keys, another sid in the AAD: a record cannot move to another session.
        val secret = ByteArray(32) { 7 }
        val (sealer, _) = RecordKeySchedule(secret).open(Channel.CONTROL, Instance.CONTROL, Role.INITIATOR)
        val record = sealer.seal("payload".toByteArray())
        val (_, otherSession) = RecordKeySchedule(ByteArray(32) { 8 }).open(Channel.CONTROL, Instance.CONTROL, Role.RESPONDER)
        expect(Failure.REJECTED) { otherSession.open(record) }
        // Truncated and extended records (length no longer matches).
        for (forged in listOf(record.copyOf(record.size - 1), record + byteArrayOf(0), record.copyOf(RecordLayerV2.HEADER_BYTES + RecordLayerV2.TAG_BYTES - 1))) {
            val (_, receiver) = RecordKeySchedule(secret).open(Channel.CONTROL, Instance.CONTROL, Role.RESPONDER)
            expect(Failure.REJECTED) { receiver.open(forged) }
        }
    }

    // endregion

    // region Direction and key separation

    @Test
    fun reflectedRecordIsRejected() {
        // F4: the initiator must not accept its own record as coming from the responder.
        val (initiator, _) = pair()
        val record = initiator.first.seal("clipboard.update".toByteArray())
        expect(Failure.REJECTED) { initiator.second.open(record) }
    }

    @Test
    fun reflectedRecordWithRewrittenDirectionIsRejected() {
        val (initiator, _) = pair()
        val record = initiator.first.seal("clipboard.update".toByteArray())
        record[2] = Direction.R2I.wire
        expect(Failure.REJECTED) { initiator.second.open(record) }
    }

    @Test
    fun keysAreSeparatedByDirectionChannelInstanceAndSecret() {
        val schedule = RecordKeySchedule(ByteArray(32) { 1 })
        val seen = HashSet<String>()
        val instances = listOf(Instance.CONTROL, Instance.counter(Role.INITIATOR, 1), Instance.counter(Role.RESPONDER, 1), Instance.counter(Role.INITIATOR, 2))
        for (channel in Channel.values()) for (instance in instances) for (direction in Direction.values()) {
            val keys = schedule.directionKeys(channel, instance, direction)
            assertTrue("key reused for $channel $direction", seen.add(keys.key.toHex()))
            assertTrue("iv reused for $channel $direction", seen.add(keys.iv.toHex()))
        }
        val other = RecordKeySchedule(ByteArray(32) { 2 })
        assertFalse(seen.contains(other.directionKeys(Channel.CONTROL, Instance.CONTROL, Direction.I2R).key.toHex()))
        assertFalse(other.sessionId.contentEquals(schedule.sessionId))
    }

    @Test
    fun recordSealedForAnotherChannelIsRejected() {
        val (video, _) = RecordKeySchedule(ByteArray(32) { 3 }).open(Channel.VIDEO, Instance.counter(Role.INITIATOR, 1), Role.INITIATOR)
        val (_, input) = RecordKeySchedule(ByteArray(32) { 3 }).open(Channel.INPUT, Instance.counter(Role.INITIATOR, 1), Role.RESPONDER)
        expect(Failure.REJECTED) { input.open(video.seal("frame".toByteArray())) }
    }

    // endregion

    // region Channel instance (nonce reuse on reopen)

    @Test
    fun reopenedChannelGetsAFreshNonceSpace() {
        // The serious review finding: stop and reopen the input channel in the same session. The
        // first record of the new instance must not share (key, nonce) with the old one, and an old
        // instance's record must not open on the new one.
        val secret = ByteArray(32) { 4 }
        val mac = RecordKeySchedule(secret)
        val phone = RecordKeySchedule(secret)
        val (first, _) = mac.open(Channel.INPUT, Instance.counter(Role.INITIATOR, 1), Role.INITIATOR)
        val (_, firstReceiver) = phone.open(Channel.INPUT, Instance.counter(Role.INITIATOR, 1), Role.RESPONDER)
        val tap = "tap 100,200".toByteArray()
        val oldRecord = first.seal(tap)
        assertArrayEquals(tap, firstReceiver.open(oldRecord))

        val (second, _) = mac.open(Channel.INPUT, Instance.counter(Role.INITIATOR, 2), Role.INITIATOR)
        val (_, secondReceiver) = phone.open(Channel.INPUT, Instance.counter(Role.INITIATOR, 2), Role.RESPONDER)
        val newRecord = second.seal(tap)
        assertFalse("same plaintext at sequence 0 must not repeat the ciphertext", newRecord.contentEquals(oldRecord))
        expect(Failure.REJECTED, "an old instance's record replayed on the new instance") { secondReceiver.open(oldRecord) }
        val a = mac.directionKeys(Channel.INPUT, Instance.counter(Role.INITIATOR, 1), Direction.I2R)
        val b = mac.directionKeys(Channel.INPUT, Instance.counter(Role.INITIATOR, 2), Direction.I2R)
        assertFalse(a.key.contentEquals(b.key))
        assertFalse(a.iv.contentEquals(b.iv))
    }

    @Test
    fun channelInstanceCollisionIsRefused() {
        val schedule = RecordKeySchedule(ByteArray(32) { 5 })
        val instance = Instance.counter(Role.INITIATOR, 1)
        schedule.open(Channel.INPUT, instance, Role.INITIATOR)
        // Reopening with the same instance - in either role - would restart the sequence at 0 under
        // the same key: refused.
        for (role in Role.values()) expect(Failure.INSTANCE_REUSED) { schedule.open(Channel.INPUT, instance, role) }
        // The same instance bytes on another channel are a different key space.
        schedule.open(Channel.VIDEO, instance, Role.INITIATOR)
        // The opener byte keeps both peers' counters apart.
        schedule.open(Channel.INPUT, Instance.counter(Role.RESPONDER, 1), Role.INITIATOR)
    }

    @Test
    fun invalidInputsAreRefused() {
        expect(Failure.INVALID_INPUT) { RecordKeySchedule(ByteArray(16)) }
        val schedule = RecordKeySchedule(ByteArray(32) { 6 })
        expect(Failure.INVALID_INPUT) { schedule.open(Channel.INPUT, ByteArray(0), Role.INITIATOR) }
        expect(Failure.INVALID_INPUT) { schedule.open(Channel.INPUT, ByteArray(33) { 1 }, Role.INITIATOR) }
        // Limits outside the profile are refused instead of crashing (Swift) or wrapping (Kotlin).
        expect(Failure.INVALID_INPUT) { schedule.open(Channel.VIDEO, Instance.CONTROL, Role.INITIATOR, maxPlaintext = -1) }
        expect(Failure.INVALID_INPUT) { schedule.open(Channel.VIDEO, Instance.CONTROL, Role.INITIATOR, maxPlaintext = Int.MAX_VALUE) }
        expect(Failure.INVALID_INPUT) { schedule.open(Channel.VIDEO, Instance.CONTROL, Role.INITIATOR, recordLimit = 0) }
        expect(Failure.INVALID_INPUT) { schedule.open(Channel.VIDEO, Instance.CONTROL, Role.INITIATOR, recordLimit = Long.MAX_VALUE) }
    }

    // endregion

    // region Limits

    @Test
    fun sequenceLimitClosesBothSides() {
        val (initiator, responder) = pair(recordLimit = 3)
        repeat(3) { i -> responder.second.open(initiator.first.seal(byteArrayOf(i.toByte()))) }
        expect(Failure.LIMIT_REACHED) { initiator.first.seal(byteArrayOf(3)) }
        assertEquals("a refused record uses no sequence", 3L, initiator.first.nextSequence)
        // A peer that ignores its limit cannot make the receiver go past it.
        val (unlimited, limited) = pair(senderLimit = 10, receiverLimit = 2)
        repeat(2) { i -> limited.second.open(unlimited.first.seal(byteArrayOf(i.toByte()))) }
        expect(Failure.LIMIT_REACHED) { limited.second.open(unlimited.first.seal(byteArrayOf(2))) }
        assertTrue(limited.second.isClosed)
    }

    @Test
    fun defaultLimitIsTwoToThe24() {
        assertEquals(16_777_216L, RecordLayerV2.DEFAULT_RECORD_LIMIT)
    }

    @Test
    fun oversizedPlaintextIsRefusedWithoutUsingASequence() {
        val (initiator, responder) = pair(maxPlaintext = 8)
        expect(Failure.TOO_LARGE) { initiator.first.seal(ByteArray(9)) }
        assertArrayEquals(ByteArray(8), responder.second.open(initiator.first.seal(ByteArray(8))))
    }

    @Test
    fun emptyPlaintextRoundTrips() {
        val (initiator, responder) = pair()
        assertArrayEquals(ByteArray(0), responder.second.open(initiator.first.seal(ByteArray(0))))
    }

    // endregion

    private fun pair(maxPlaintext: Int = RecordLayerV2.DEFAULT_MAX_PLAINTEXT, recordLimit: Long = RecordLayerV2.DEFAULT_RECORD_LIMIT) =
        pair(recordLimit, recordLimit, maxPlaintext)

    private fun pair(senderLimit: Long, receiverLimit: Long, maxPlaintext: Int = RecordLayerV2.DEFAULT_MAX_PLAINTEXT):
        Pair<Pair<RecordSealer, RecordOpener>, Pair<RecordSealer, RecordOpener>> {
        val secret = ByteArray(32) { 9 }
        val initiator = RecordKeySchedule(secret).open(Channel.CONTROL, Instance.CONTROL, Role.INITIATOR, maxPlaintext, senderLimit)
        val responder = RecordKeySchedule(secret).open(Channel.CONTROL, Instance.CONTROL, Role.RESPONDER, maxPlaintext, receiverLimit)
        return initiator to responder
    }

    private fun expect(failure: Failure, message: String = "", block: () -> Unit) {
        try {
            block()
            fail("expected $failure $message")
        } catch (e: RecordLayerV2.RecordException) {
            assertEquals(message, failure, e.failure)
        }
    }

    private fun hex(key: String): ByteArray {
        val value = vector.getProperty(key) ?: error("Missing test vector property: $key")
        return ByteArray(value.length / 2) { i -> value.substring(2 * i, 2 * i + 2).toInt(16).toByte() }
    }

    private fun ByteArray.toHex() = joinToString("") { "%02x".format(it) }
}
