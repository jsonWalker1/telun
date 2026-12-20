package dev.bridgey.android

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

internal const val MAX_PROTOCOL_FRAME_BYTES = 65_536

internal class ProtocolFrameTooLargeException : IllegalArgumentException("Protocol frame is too large")

/**
 * The next line of the session protocol, or null at the end of the stream. A line ends at "\n"; "\r" is ignored. A last
 * line without a newline still counts. Throws [ProtocolFrameTooLargeException] as soon as a line passes [maxBytes]
 * (before anything is dispatched) and a `CharacterCodingException` for bytes that are not UTF-8.
 */
internal fun InputStream.readProtocolLine(maxBytes: Int = MAX_PROTOCOL_FRAME_BYTES): String? {
    val line = ByteArrayOutputStream(minOf(maxBytes, 1024))
    while (true) {
        when (val next = read()) {
            -1 -> return if (line.size() > 0) line.decodeUtf8() else null
            '\n'.code -> return line.decodeUtf8()
            '\r'.code -> continue
            else -> {
                if (line.size() >= maxBytes) throw ProtocolFrameTooLargeException()
                line.write(next)
            }
        }
    }
}

private fun ByteArrayOutputStream.decodeUtf8(): String =
    Charsets.UTF_8.newDecoder()
        .onMalformedInput(CodingErrorAction.REPORT)
        .onUnmappableCharacter(CodingErrorAction.REPORT)
        .decode(ByteBuffer.wrap(toByteArray()))
        .toString()
