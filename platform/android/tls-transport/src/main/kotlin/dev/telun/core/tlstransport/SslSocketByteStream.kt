package dev.telun.core.tlstransport

import dev.telun.core.tlsauth.ByteStream
import java.io.IOException
import javax.net.ssl.SSLSocket

/**
 * A `ByteStream` over an established SSLSocket. A blocking reader thread starts when the first `onBytes` is set, so the core can attach before any byte is
 * read; the callbacks are read at delivery time, so a `SecureChannel` may replace them from inside a delivery without losing a byte. A local `close()` is not
 * reported back. One thread per connection is a Phase B simplification; the integration phase decides the threading model.
 */
class SslSocketByteStream(private val socket: SSLSocket) : ByteStream {
    private val lock = Any()
    private val writeLock = Any()
    private var receiver: ((ByteArray) -> Unit)? = null
    private var closedHandler: (() -> Unit)? = null
    private var started = false
    private var reported = false
    private var closedLocally = false

    override var onBytes: ((ByteArray) -> Unit)?
        get() = synchronized(lock) { receiver }
        set(value) {
            val start = synchronized(lock) { receiver = value; (value != null && !started).also { if (it) started = true } }
            if (start) Thread({ readLoop() }, "tls-stream-reader").apply { isDaemon = true; start() }
        }

    override var onClosed: (() -> Unit)?
        get() = synchronized(lock) { closedHandler }
        set(value) { synchronized(lock) { closedHandler = value } }

    override fun write(bytes: ByteArray) {
        synchronized(writeLock) { try { socket.outputStream.write(bytes); socket.outputStream.flush() } catch (e: IOException) { closeQuietly() } }
    }

    /**
     * Never blocks the caller (audit 2026-12-26, QA R1): the socket is closed on its own short-lived thread. A close of an
     * SSLSocket may wait for a write that is stuck on a dead link (unverified for Conscrypt), and the callers are the heartbeat
     * watchdog, the registry's deadline and teardown, which must go on to schedule the reconnect.
     */
    override fun close() {
        synchronized(lock) { closedLocally = true }
        Thread({ closeQuietly() }, "tls-close").apply { isDaemon = true; start() }
    }

    private fun closeQuietly() { try { socket.close() } catch (_: IOException) {} }

    private fun readLoop() {
        val buffer = ByteArray(65_536)
        while (true) {
            val n = try { socket.inputStream.read(buffer) } catch (e: IOException) { -1 }
            if (n < 0) { reportClosed(); return }
            if (n > 0) onBytes?.invoke(buffer.copyOf(n))
        }
    }

    private fun reportClosed() {
        val handler = synchronized(lock) { if (reported || closedLocally) null else { reported = true; closedHandler } }
        handler?.invoke()
    }
}
