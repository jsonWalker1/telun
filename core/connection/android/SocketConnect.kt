package dev.bridgey.android

import java.net.InetSocketAddress
import java.net.Socket

internal const val CONNECT_TIMEOUT_MILLIS = 5_000

/**
 * Opens a TCP connection with a bounded timeout. `Socket(host, port)` uses the platform's (possibly very long) default,
 * and a phone reconnecting right after a Wi-Fi roam could sit on every doomed attempt for far longer than the backoff
 * between them. On any failure the socket is closed before the exception goes on, so a caller's own handling is unchanged.
 */
internal fun connectWithTimeout(host: String, port: Int, timeoutMillis: Int = CONNECT_TIMEOUT_MILLIS): Socket {
    val socket = Socket()
    try {
        socket.connect(InetSocketAddress(host, port), timeoutMillis)
    } catch (failure: Throwable) {
        socket.close()
        throw failure
    }
    return socket
}
