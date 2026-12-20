package dev.bridgey.android

import java.io.ByteArrayInputStream
import java.io.InputStream
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import kotlinx.coroutines.sync.Mutex
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OutgoingFileSenderTest {
    private class Rows(val name: String, val status: String, val active: Boolean, val succeeded: Boolean)

    /** A peer on lists: it answers an offer and a completion the way the test says. */
    private class Peer(
        var description: () -> FileDescription = { FileDescription("a.txt", "text/plain", 10) },
        var content: ByteArray = ByteArray(10) { it.toByte() },
        var acceptsOffer: Boolean = true,
        var confirmsFile: Boolean = true,
        var sessionTakesMessages: Boolean = true,
        var failsAfterChunks: Boolean = false,
        var cancelled: Boolean = false,
        var canEncrypt: Boolean = true,
    ) : FileSendEffects {
        val rows = mutableListOf<Rows>()
        val refusals = mutableListOf<String>()
        val sent = mutableListOf<Message>()
        var accept: CompletableDeferred<Boolean>? = null
        var confirmation: CompletableDeferred<Boolean>? = null
        var stoppedWaitingForAccept = false
        var stoppedWaitingForConfirmation = false
        var deliveredName: String? = null

        override fun describe() = description()
        override fun openStream(): InputStream? = ByteArrayInputStream(content)
        override fun row(name: String, status: String, active: Boolean, succeeded: Boolean) { rows += Rows(name, status, active, succeeded) }
        override fun refused(name: String, status: String) { refusals += status; row(name, status, false, false) }
        override fun offer(payload: ByteArray) = if (canEncrypt) plainFeatureMessage("files.offer", payload, "s", transferId = "t") else null
        override fun completion(payload: ByteArray) = plainFeatureMessage("files.complete", payload, "s")

        override fun send(message: Message): Boolean {
            if (!sessionTakesMessages || (failsAfterChunks && message.kind == "files.complete")) return false
            sent += message
            when (message.kind) {
                "files.offer" -> accept?.complete(acceptsOffer)
                "files.complete" -> confirmation?.complete(confirmsFile)
            }
            return true
        }

        override fun expectAccept() = CompletableDeferred<Boolean>().also { accept = it }
        override fun stopExpectingAccept() { stoppedWaitingForAccept = true }
        override fun expectConfirmation() = CompletableDeferred<Boolean>().also { confirmation = it }
        override fun stopExpectingConfirmation() { stoppedWaitingForConfirmation = true }
        override fun cancelled() = cancelled
        override fun delivered(name: String) { deliveredName = name }

        val last get() = rows.last()
    }

    private val turn = Mutex()

    private fun run(peer: Peer, assetKey: String? = null, accept: Long = 50, confirm: Long = 50) = runBlocking {
        OutgoingFileSender(peer, "s", "t", "Mac", assetKey, turn, turnOwner = peer, acceptTimeoutMillis = accept,
            confirmationTimeoutMillis = confirm, clock = { 0L }).run()
    }

    @Test
    fun aFileTheMacTakesAndConfirmsIsSent() {
        val peer = Peer()
        assertTrue(run(peer))
        assertEquals(listOf("files.offer", "files.chunk", "files.complete"), peer.sent.map { it.kind })
        assertTrue(peer.last.succeeded)
        assertFalse(peer.last.active)
        assertEquals("a.txt", peer.deliveredName)
    }

    @Test
    fun aBigFileGoesInSequencedChunks() {
        val peer = Peer(description = { FileDescription("big", "x/y", 60_000) }, content = ByteArray(60_000))
        assertTrue(run(peer))
        val chunks = peer.sent.filter { it.kind == "files.chunk" }
        assertEquals(listOf(0L, 1L, 2L), chunks.map { it.sequence })
    }

    @Test
    fun theOfferNamesTheAssetOfAPhotoSyncSend() {
        val peer = Peer()
        run(peer, assetKey = "asset-1")
        val offer = String(java.util.Base64.getDecoder().decode(peer.sent.first().payload))
        assertTrue(offer, offer.contains("\"assetKey\":\"asset-1\""))
    }

    @Test
    fun aFileThatCannotBeReadEndsWithoutAStatusLineOrAnOffer() {
        val peer = Peer(description = { error("gone") })
        assertFalse(run(peer))
        assertEquals("Could not read the selected file", peer.last.status)
        assertEquals("Selected file", peer.last.name)
        assertTrue(peer.refusals.isEmpty())
        assertTrue(peer.sent.isEmpty())
    }

    @Test
    fun aProviderThatDoesNotSayHowBigTheFileIsIsRefused() {
        val peer = Peer(description = { FileDescription("a", "x/y", -1) })
        assertFalse(run(peer))
        assertEquals(listOf("This file provider did not report a file size"), peer.refusals)
    }

    @Test
    fun aFileOverTenGigabytesIsRefused() {
        val peer = Peer(description = { FileDescription("a", "x/y", OutgoingFile.MAX_SIZE + 1) })
        assertFalse(run(peer))
        assertEquals(listOf("File is larger than 10 GB"), peer.refusals)
        assertTrue(peer.sent.isEmpty())
    }

    @Test
    fun anOfferTheSessionCannotEncryptEndsAsLostConnection() {
        val peer = Peer(canEncrypt = false)
        assertFalse(run(peer))
        assertEquals("Connection lost — file was not sent", peer.last.status)
        assertTrue(peer.refusals.isEmpty())
    }

    @Test
    fun anOfferTheSessionRefusesIsALostConnection() {
        val peer = Peer(sessionTakesMessages = false)
        assertFalse(run(peer))
        assertEquals(listOf("Connection lost — file was not sent"), peer.refusals)
        assertTrue(peer.stoppedWaitingForAccept)
    }

    @Test
    fun aMacThatDoesNotAnswerTheOfferInTimeLeavesItUnaccepted() {
        val peer = Peer(acceptsOffer = false)
        peer.sessionTakesMessages = true
        assertFalse(runBlocking {
            // The answer never comes: the peer takes the offer but says nothing.
            val silent = object : FileSendEffects by peer {
                override fun send(message: Message) = peer.sent.add(message)
            }
            OutgoingFileSender(silent, "s", "t", "Mac", null, turn, turnOwner = silent, acceptTimeoutMillis = 30, clock = { 0L }).run()
        })
        assertEquals(FileTransferText.notAccepted("Mac"), peer.last.status)
        assertTrue(peer.stoppedWaitingForAccept)
    }

    @Test
    fun aMacThatRefusesTheOfferEndsItAsUnaccepted() {
        val peer = Peer(acceptsOffer = false)
        assertFalse(run(peer))
        assertEquals(FileTransferText.notAccepted("Mac"), peer.last.status)
        assertEquals(listOf("files.offer"), peer.sent.map { it.kind })
    }

    @Test
    fun aCancelledTransferReportsNothingMoreWhenTheMacRefuses() {
        val peer = Peer(acceptsOffer = false, cancelled = true)
        assertFalse(run(peer))
        assertTrue(peer.rows.none { it.status == FileTransferText.notAccepted("Mac") })
    }

    @Test
    fun aCompletionTheSessionRefusesIsAFailedTransfer() {
        val peer = Peer(failsAfterChunks = true)
        assertFalse(run(peer))
        assertEquals("File transfer to Mac failed", peer.last.status)
        assertTrue(peer.stoppedWaitingForConfirmation)
    }

    @Test
    fun aMacThatNeverConfirmsLeavesTheFileUnconfirmed() {
        val peer = Peer(confirmsFile = false)
        assertFalse(run(peer))
        assertEquals(FileTransferText.notConfirmed("Mac"), peer.last.status)
        assertNull(peer.deliveredName)
    }

    @Test
    fun theTurnIsGivenBackWhateverHappens() {
        run(Peer())
        assertFalse(turn.isLocked)
        run(Peer(acceptsOffer = false))
        assertFalse(turn.isLocked)
        run(Peer(confirmsFile = false))
        assertFalse(turn.isLocked)
    }

    @Test
    fun aSendWaitingForItsTurnSaysSo() = runBlocking {
        turn.lock("other")
        val peer = Peer()
        val waiting = launch {
            OutgoingFileSender(peer, "s", "t", "Mac", null, turn, turnOwner = peer, clock = { 0L }).run()
        }
        yield()
        assertEquals(FileTransferText.queuedFor("Mac"), peer.last.status)
        turn.unlock("other")
        waiting.join()
        assertTrue(peer.last.succeeded)
        assertFalse(turn.isLocked)
    }
}
