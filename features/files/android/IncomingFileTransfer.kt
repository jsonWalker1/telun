package dev.bridgey.android

import java.security.MessageDigest

/** What a peer offered (files.offer), as the receiver needs it. The coordinator has already checked the ranges. */
internal class IncomingFileOffer(
    val transferId: String,
    name: String,
    val mimeType: String,
    val size: Long,
    /** Base64 SHA-256 of the whole file. */
    val sha256: String,
    /** The checked folder path under Download/Telun ("Holiday (2)/Day 1"), for a folder send. */
    val folder: String? = null,
    val folderBatch: String? = null,
) {
    val displayName = safeName(name)

    companion object {
        /** The leaf of what the peer sent, without control characters or ':'. */
        fun safeName(name: String): String {
            val leaf = name.substringAfterLast('/').substringAfterLast('\\')
                .replace(Regex("[\\u0000-\\u001f:]"), "_")
                .take(255)
            return leaf.ifBlank { "file" }
        }
    }
}

/** Where the received bytes go; the pending file becomes visible only on [commit]. */
internal interface ReceiveSink {
    fun write(bytes: ByteArray)
    /** Makes the file visible under its final name; where it is now (a content Uri). */
    fun commit(): String
    /** Drops what was written. Safe to call after [commit] failed. */
    fun discard()
}

/** A chunk or the completion did not match the offer. The transfer is over; the session is not (docs/protocol.md,
 *  "A message that fails its checks"). */
internal class IncomingFileException(reason: String) : Exception(reason)

/**
 * One file being received (files.v1): chunks in strict sequence into the [sink], hashed on the way, made visible only
 * when the size and the SHA-256 match the offer.
 */
internal class IncomingFileTransfer(
    private val offer: IncomingFileOffer,
    private val sink: ReceiveSink,
    clock: () -> Long = android.os.SystemClock::elapsedRealtime,
) {
    val transferId = offer.transferId
    val displayName = offer.displayName
    val mimeType = offer.mimeType
    val expectedSize = offer.size
    val folder = offer.folder
    val folderBatch = offer.folderBatch
    val progress = TransferProgress(offer.size, clock)

    private val digest = MessageDigest.getInstance("SHA-256")
    var receivedSize = 0L
        private set
    private var nextSequence = 0L
    private var closed = false

    /** The next chunk: exactly the next sequence number, within the chunk limit and the offered size. */
    @Synchronized fun append(bytes: ByteArray, sequence: Long) {
        if (sequence != nextSequence) throw IncomingFileException("out of sequence")
        if (bytes.size > MAX_CHUNK_BYTES) throw IncomingFileException("chunk too large")
        if (receivedSize + bytes.size > offer.size) throw IncomingFileException("exceeds the offer")
        sink.write(bytes)
        digest.update(bytes)
        receivedSize += bytes.size
        nextSequence++
    }

    /** Checks the file against the offer and the sender's [completionHash]; the saved file's location on success.
     *  On a mismatch the partial file is discarded. */
    @Synchronized fun finish(completionHash: String): String {
        val actual = java.util.Base64.getEncoder().encodeToString(digest.digest())
        if (receivedSize != offer.size || completionHash != offer.sha256 || actual != offer.sha256) {
            discard()
            throw IncomingFileException("verification failed")
        }
        closed = true
        return try { sink.commit() } catch (e: Exception) { sink.discard(); throw e }
    }

    /** Drops the transfer: the partial file goes. Safe to call more than once. */
    @Synchronized fun cancel() = discard()

    private fun discard() {
        if (closed) return
        closed = true
        sink.discard()
    }

    companion object {
        const val MAX_CHUNK_BYTES = 24 * 1024
    }
}
