package dev.bridgey.android

import java.io.ByteArrayOutputStream
import java.util.UUID

// PHONE & MESSAGES, MMS (Labs, 2026-11-24): a photo, GIF, voice note or video from the Mac goes out as
// an MMS the phone's own MMS service sends (SmsManager.sendMultimediaMessage). Android has no public
// MMS composer, so this is a small one: an m-send-req (OMA MMS 1.2 encapsulation over WAP WSP
// encoding) with a SMIL presentation, the attachment and the text. Pure, so it is tested off-device.

internal object MmsPdu {
    data class Part(val contentType: String, val name: String, val data: ByteArray)

    /** The m-send-req for [to] with [text] (may be empty) and [attachments], ready for the MMS service. */
    fun sendRequest(to: String, text: String, attachments: List<Part>, transactionId: String = "T" + UUID.randomUUID().toString().replace("-", "").take(16)): ByteArray {
        val parts = buildList {
            add(Part("application/smil", "smil.xml", smil(attachments, text.isNotEmpty()).toByteArray(Charsets.UTF_8)))
            addAll(attachments)
            if (text.isNotEmpty()) add(Part("text/plain", "text.txt", text.toByteArray(Charsets.UTF_8)))
        }
        val out = ByteArrayOutputStream()
        out.write(0x8C); out.write(0x80)                    // X-Mms-Message-Type: m-send-req
        out.write(0x98); textString(out, transactionId)     // X-Mms-Transaction-ID
        out.write(0x8D); out.write(0x92)                    // X-Mms-MMS-Version: 1.2
        out.write(0x89); out.write(0x01); out.write(0x81)   // From: insert-address-token (the MMSC fills it in)
        out.write(0x97); textString(out, "$to/TYPE=PLMN")   // To
        out.write(0x8A); out.write(0x80)                    // X-Mms-Message-Class: personal
        // Content-Type: multipart/related; start=<smil>; type=application/smil
        val type = ByteArrayOutputStream().apply {
            write(0xB3)
            write(0x8A); textString(this, "<smil>")
            write(0x89); textString(this, "application/smil")
        }.toByteArray()
        out.write(0x84); valueLength(out, type.size); out.write(type)
        uintvar(out, parts.size)
        for (part in parts) {
            val headers = ByteArrayOutputStream()
            val contentType = ByteArrayOutputStream().apply {
                textString(this, part.contentType)
                if (part.contentType.startsWith("text/") || part.contentType == "application/smil") { write(0x81); write(0xEA) } // charset=utf-8
                write(0x85); textString(this, part.name) // name
            }.toByteArray()
            valueLength(headers, contentType.size); headers.write(contentType)
            headers.write(0xC0); headers.write(0x22); headers.write("<${contentId(part)}>".toByteArray(Charsets.US_ASCII)); headers.write(0x00) // Content-ID
            headers.write(0x8E); textString(headers, part.name) // Content-Location
            val headerBytes = headers.toByteArray()
            uintvar(out, headerBytes.size)
            uintvar(out, part.data.size)
            out.write(headerBytes)
            out.write(part.data)
        }
        return out.toByteArray()
    }

    private fun contentId(part: Part) = if (part.contentType == "application/smil") "smil" else part.name

    /** One slide: the attachment above the text. */
    fun smil(attachments: List<Part>, hasText: Boolean): String {
        val media = attachments.joinToString("") { part ->
            val tag = when {
                part.contentType.startsWith("image/") -> "img"
                part.contentType.startsWith("video/") -> "video"
                part.contentType.startsWith("audio/") -> "audio"
                else -> "ref"
            }
            val region = if (tag == "audio") "" else " region=\"Image\""
            "<$tag src=\"${part.name}\"$region/>"
        }
        val text = if (hasText) "<text src=\"text.txt\" region=\"Text\"/>" else ""
        return "<smil><head><layout><root-layout/>" +
            "<region id=\"Image\" top=\"0\" left=\"0\" height=\"80%\" width=\"100%\" fit=\"meet\"/>" +
            "<region id=\"Text\" top=\"80%\" left=\"0\" height=\"20%\" width=\"100%\" fit=\"scroll\"/>" +
            "</layout></head><body><par dur=\"5000ms\">$media$text</par></body></smil>"
    }

    /** WSP Text-string: a leading octet ≥ 0x80 is quoted, then NUL. */
    private fun textString(out: ByteArrayOutputStream, value: String) {
        val bytes = value.toByteArray(Charsets.UTF_8)
        if (bytes.isNotEmpty() && (bytes[0].toInt() and 0x80) != 0) out.write(0x7F)
        out.write(bytes)
        out.write(0x00)
    }

    /** WSP Value-length: one octet up to 30, else 31 and a uintvar. */
    private fun valueLength(out: ByteArrayOutputStream, length: Int) {
        if (length <= 30) out.write(length) else { out.write(0x1F); uintvar(out, length) }
    }

    /** WSP uintvar: 7 bits per octet, most significant first, the continuation bit on all but the last. */
    fun uintvar(out: ByteArrayOutputStream, value: Int) {
        require(value >= 0)
        val groups = ArrayList<Int>()
        var v = value
        do { groups += v and 0x7F; v = v ushr 7 } while (v != 0)
        for (i in groups.indices.reversed()) out.write(if (i == 0) groups[i] else groups[i] or 0x80)
    }
}

/**
 * One MMS from the Mac on its way in: `mms.send` says what comes (number, text, one attachment's type,
 * name and size), `mms.chunk` messages carry the attachment in order. Bounded: one attachment, at most
 * [MAX_BYTES], allowed media types only, chunks in sequence.
 */
internal class MmsOutgoing private constructor(
    val clientId: String, val address: String, val body: String,
    val contentType: String, val name: String, val size: Int, val subId: Int?,
) {
    private val data = ByteArrayOutputStream(size)
    private var next = 0
    val createdAt = System.currentTimeMillis()

    /** True when this chunk was the next one and fits; the caller drops the MMS otherwise. */
    fun add(index: Int, bytes: ByteArray): Boolean {
        if (index != next || data.size() + bytes.size > size) return false
        data.write(bytes)
        next += 1
        return true
    }

    val complete: Boolean get() = data.size() == size

    fun part() = MmsPdu.Part(contentType, name, data.toByteArray())

    companion object {
        const val MAX_BYTES = 2_000_000
        /** Raw bytes per `mms.chunk` / `phone.media`: base64 in JSON, then encrypted, stays under one 64 KiB frame. */
        const val CHUNK_BYTES = 24_000
        val TYPES = setOf("image/jpeg", "image/png", "image/gif", "audio/mp4", "audio/aac", "audio/amr", "audio/3gpp", "audio/mpeg", "video/mp4", "video/3gpp")

        fun parse(payload: org.json.JSONObject): MmsOutgoing? {
            val address = PhoneAppsProtocol.normalizedAddress(payload.optString("address")) ?: return null
            val body = payload.optString("body")
            if (body.length > PhoneAppsProtocol.MAX_BODY_CHARS) return null
            val clientId = payload.optString("clientId").take(64).ifEmpty { return null }
            val type = payload.optString("type").lowercase()
            if (type !in TYPES) return null
            val size = payload.optInt("size", -1)
            if (size !in 1..MAX_BYTES) return null
            val name = payload.optString("name").filter { it.isLetterOrDigit() || it == '.' || it == '_' || it == '-' }.take(40)
                .ifEmpty { "attachment" }
            return MmsOutgoing(clientId, address, body, type, name, size, PhoneAppsProtocol.subId(payload))
        }
    }
}
