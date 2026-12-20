package dev.bridgey.android

import android.os.SystemClock
import java.io.InputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withTimeoutOrNull

/** What the sender needs to know of a file before it offers it. [size] is negative when the provider did not say. */
internal class FileDescription(val name: String, val mimeType: String, val size: Long)

/**
 * Everything one file send does to the world around it: the row on the screen, the messages, the waiting for the peer's
 * answers. The sender runs the protocol; the coordinator implements this on its own state, a test on lists.
 */
internal interface FileSendEffects {
    /** Reads the file's name, type and size; throws when the file cannot be read. */
    fun describe(): FileDescription
    fun openStream(): InputStream?

    /** The transfer's row: [status] shown, [active] while it still runs. */
    fun row(name: String, status: String, active: Boolean, succeeded: Boolean = false)

    /** A send that ended before it began: the status line and the row say [status], and the row is no longer active. */
    fun refused(name: String, status: String)

    fun offer(payload: ByteArray): Message?
    fun completion(payload: ByteArray): Message?
    fun send(message: Message): Boolean

    /** Starts waiting for the peer's `files.accept` (or its refusal); the answer completes the result. */
    fun expectAccept(): CompletableDeferred<Boolean>
    fun stopExpectingAccept()
    fun expectConfirmation(): CompletableDeferred<Boolean>
    fun stopExpectingConfirmation()

    /** The user cancelled this transfer, or the session it belonged to ended. Nothing more is reported then. */
    fun cancelled(): Boolean

    /** The peer saved the file. */
    fun delivered(name: String)
}

/**
 * One outgoing file (files.v1): checks the file, waits for its turn, offers it, streams the chunks, completes it and waits
 * for the peer's word. It ends in a row's last status, and says whether the file arrived. A cancelled coroutine stops it
 * wherever it waits (the turn is given back).
 */
internal class OutgoingFileSender(
    private val effects: FileSendEffects,
    private val sessionId: String,
    private val transferId: String,
    private val peerName: String,
    private val assetKey: String?,
    private val turn: Mutex,
    private val turnOwner: Any,
    private val acceptTimeoutMillis: Long = 10_000,
    private val confirmationTimeoutMillis: Long = 15_000,
    private val clock: () -> Long = SystemClock::elapsedRealtime,
) {
    suspend fun run(): Boolean {
        val file = describeOrRefuse() ?: return false
        if (turn.isLocked) effects.row(file.name, FileTransferText.queuedFor(peerName), active = true)
        turn.lock(turnOwner)
        try {
            return sendWhileHoldingTurn(file)
        } finally {
            turn.unlock(turnOwner)
        }
    }

    private fun describeOrRefuse(): FileDescription? {
        val file = runCatching { effects.describe() }.getOrElse {
            effects.row("Selected file", "Could not read the selected file", active = false)
            return null
        }
        when {
            file.size < 0 -> effects.refused(file.name, "This file provider did not report a file size")
            file.size > OutgoingFile.MAX_SIZE -> effects.refused(file.name, "File is larger than 10 GB")
            else -> return file
        }
        return null
    }

    private suspend fun sendWhileHoldingTurn(file: FileDescription): Boolean {
        effects.row(file.name, "Preparing ${file.name} for $peerName…", active = true)
        val hash = runCatching { effects.openStream()?.use { OutgoingFile.sha256(it) } ?: error("File unavailable") }.getOrElse {
            if (it is CancellationException) throw it   // cancelled or disconnected, not unreadable
            effects.refused(file.name, "Could not read the selected file")
            return false
        }
        // The session may be gone by now; a refused encryption must end the send cleanly, not crash the process.
        val offer = effects.offer(OutgoingFile.offerPayload(transferId, file.name, file.mimeType, file.size, hash, assetKey))
        if (offer == null) {
            effects.row(file.name, "Connection lost — file was not sent", active = false)
            return false
        }
        if (!offered(file, offer)) return false
        val confirmation = effects.expectConfirmation()   // registered before the first chunk: the peer's word may come at once
        if (!streamed(file, hash)) return false
        return confirmed(file, confirmation)
    }

    /** Sends the offer and waits for the peer to take it. */
    private suspend fun offered(file: FileDescription, offer: Message): Boolean {
        val answer = effects.expectAccept()
        if (!effects.send(offer)) {
            effects.stopExpectingAccept()
            effects.refused(file.name, "Connection lost — file was not sent")
            return false
        }
        effects.row(file.name, FileTransferText.waiting(peerName), active = true)
        if (withTimeoutOrNull(acceptTimeoutMillis) { answer.await() } == true) return true
        effects.stopExpectingAccept()
        endedUnlessCancelled { effects.row(file.name, FileTransferText.notAccepted(peerName), active = false) }
        return false
    }

    /** Streams the chunks, then the completion. */
    private suspend fun streamed(file: FileDescription, hash: String): Boolean {
        val sent = runCatching {
            effects.openStream()?.use { input ->
                OutgoingFile.streamChunks(input, sessionId, transferId, TransferProgress(file.size, clock),
                    onProgress = { effects.row(file.name, FileTransferText.sending(file.name, peerName, it), active = true) },
                    transmit = effects::send)
                effects.row(file.name, FileTransferText.verifying(file.name, peerName), active = true)
            } ?: error("File unavailable")
            check(effects.send(checkNotNull(effects.completion(OutgoingFile.completionPayload(transferId, hash)))))
        }.isSuccess
        if (sent) return true
        effects.stopExpectingConfirmation()
        endedUnlessCancelled { effects.row(file.name, "File transfer to $peerName failed", active = false) }
        return false
    }

    /** Waits for the peer to say the file is saved. */
    private suspend fun confirmed(file: FileDescription, confirmation: CompletableDeferred<Boolean>): Boolean {
        if (withTimeoutOrNull(confirmationTimeoutMillis) { confirmation.await() } == true) {
            effects.row(file.name, FileTransferText.saved(file.name, peerName), active = false, succeeded = true)
            effects.delivered(file.name)
            return true
        }
        effects.stopExpectingConfirmation()
        endedUnlessCancelled { effects.row(file.name, FileTransferText.notConfirmed(peerName), active = false) }
        return false
    }

    /** A transfer the user cancelled, or whose session ended, has already said so; a failure then adds nothing. */
    private inline fun endedUnlessCancelled(report: () -> Unit) {
        if (!effects.cancelled()) report()
    }
}
