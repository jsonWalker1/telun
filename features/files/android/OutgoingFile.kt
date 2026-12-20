package dev.bridgey.android

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import java.io.InputStream
import java.security.MessageDigest

/**
 * The bytes and messages of sending one file (files.v1): its hash for the offer, the offer and completion bodies, the
 * chunks. It knows nothing of sessions or transfer rows; the caller hands in what puts a message on the connection.
 */
internal object OutgoingFile {
    const val CHUNK_SIZE = 24 * 1024
    const val MAX_SIZE = 10L * 1024 * 1024 * 1024

    /** Base64 SHA-256 of everything [input] holds. Stops (with the coroutine's cancellation) between reads. */
    suspend fun sha256(input: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(CHUNK_SIZE)
        while (true) {
            currentCoroutineContext().ensureActive()
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
        return java.util.Base64.getEncoder().encodeToString(digest.digest())
    }

    /** `assetKey` marks a Photo Sync send. */
    fun offerPayload(transferId: String, name: String, mimeType: String, size: Long, sha256: String, assetKey: String? = null): ByteArray =
        JSONObject()
            .put("transferId", transferId)
            .put("name", name)
            .put("mimeType", mimeType)
            .put("size", size)
            .put("sha256", sha256)
            .apply { if (assetKey != null) put("assetKey", assetKey) }
            .toString().toByteArray()

    fun completionPayload(transferId: String, sha256: String): ByteArray =
        JSONObject().put("transferId", transferId).put("sha256", sha256).toString().toByteArray()

    /**
     * Sends [input] as `files.chunk` messages in sequence; each goes through [transmit], which says whether the
     * connection took it. Returns the number of bytes sent. Throws when a chunk is refused; stops with the coroutine.
     */
    suspend fun streamChunks(
        input: InputStream,
        sessionId: String,
        transferId: String,
        progress: TransferProgress,
        onProgress: (String) -> Unit,
        transmit: (Message) -> Boolean,
    ): Long {
        val buffer = ByteArray(CHUNK_SIZE)
        var total = 0L
        var sequence = 0L
        while (true) {
            currentCoroutineContext().ensureActive()
            val count = input.read(buffer)
            if (count < 0) break
            val chunk = plainFeatureMessage("files.chunk", buffer.copyOf(count), sessionId, transferId = transferId, sequence = sequence++)
            check(transmit(chunk)) { "chunk refused" }
            total += count
            progress.status(total)?.let(onProgress)
        }
        return total
    }
}
