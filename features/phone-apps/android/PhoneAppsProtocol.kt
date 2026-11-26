package dev.bridgey.android

import org.json.JSONArray
import org.json.JSONObject

// PHONE & MESSAGES ON THE MAC (Labs, 2026-11-23): the Mac shows this phone's Phone app (keypad,
// recents, contacts) and Messages app (SMS conversations). Everything stays on the encrypted session
// with the routed Mac. The Mac asks (`phone.request`), the phone answers in pages (`phone.page`) that
// each fit one protocol frame, says when something changed (`phone.changed`), and sends an SMS only
// when the Mac asks with `sms.send` (answered by `sms.sent`). Calls still go through `calls.request`.
// This file is the pure part: parsing, bounds, paging, grouping. Data access is PhoneAppsData.

internal object PhoneAppsProtocol {
    /** What the Mac can ask for. */
    enum class What(val wire: String) { CONTACTS("contacts"), CALLS("calls"), THREADS("threads"), MESSAGES("messages"), MEDIA("media"), SIMS("sims"), CONTACT("contact") }

    /** [part]: the MMS part of a `media` request. [contactId]: the one contact of a `contact` request
     *  (user 2026-11-25: its whole card, as the phone shows it). */
    data class Request(val what: What, val threadId: Long?, val before: Long?, val requestId: String, val part: Long? = null,
                       val contactId: Long? = null)

    /** A photo, voice note or video for the Mac: at most this much, over Wi-Fi only. */
    const val MAX_MEDIA_BYTES = 5_000_000

    /** [subId]: the SIM to send from (an active one; null: the phone's default). */
    data class SendRequest(val address: String, val body: String, val clientId: String, val subId: Int? = null)

    /** An optional SIM in a request: a non-negative subscription id, or null. */
    fun subId(payload: JSONObject): Int? = if (payload.has("subId")) payload.optInt("subId", -1).takeIf { it >= 0 } else null

    /** One protocol frame is 64 KiB of base64 ciphertext; a page stays well under it. */
    const val PAGE_BUDGET_BYTES = 24_000
    const val MESSAGES_PER_PAGE = 60
    const val MAX_CALLS = 200
    const val MAX_THREADS = 300
    const val MAX_BODY_CHARS = 2_000

    /** Over the BLE link one message is at most 8 KiB and the link's queue is small: an answer is one
     *  page of the newest items (the Mac asks for older ones), a long text is cut short there. */
    const val LINK_PAGE_BUDGET_BYTES = 4_000
    const val LINK_BODY_CHARS = 1_000

    /** User 2026-11-25: everything but attachments travels over the link, in small pages. */
    fun fitsLink(what: What): Boolean = what != What.MEDIA

    /** Contacts and the call log come in several link pages (about 100 KB at most); the rest in one. */
    const val LINK_MAX_LIST_PAGES = 25

    fun linkMaxPages(what: What): Int = if (what == What.CONTACTS || what == What.CALLS) LINK_MAX_LIST_PAGES else 1

    fun parseRequest(payload: JSONObject): Request? {
        val what = What.entries.firstOrNull { it.wire == payload.optString("what") } ?: return null
        val threadId = if (payload.has("threadId")) payload.optLong("threadId", -1).takeIf { it > 0 } else null
        if (what == What.MESSAGES && threadId == null) return null
        val before = if (payload.has("before")) payload.optLong("before", -1).takeIf { it > 0 } else null
        val requestId = payload.optString("requestId").take(64).ifEmpty { return null }
        val part = if (payload.has("part")) payload.optLong("part", -1).takeIf { it > 0 } else null
        if (what == What.MEDIA && part == null) return null
        val contactId = if (payload.has("contactId")) payload.optLong("contactId", -1).takeIf { it > 0 } else null
        if (what == What.CONTACT && contactId == null) return null
        return Request(what, threadId, before, requestId, part, contactId)
    }

    fun parseSend(payload: JSONObject): SendRequest? {
        val address = normalizedAddress(payload.optString("address")) ?: return null
        val body = payload.optString("body")
        if (body.isBlank() || body.length > MAX_BODY_CHARS) return null
        val clientId = payload.optString("clientId").take(64).ifEmpty { return null }
        return SendRequest(address, body, clientId, subId(payload))
    }

    /** A number to text: digits with an optional leading +, spaces and dashes dropped; 3–20 digits. */
    fun normalizedAddress(raw: String): String? {
        val trimmed = raw.trim().filterNot { it == ' ' || it == '-' || it == '(' || it == ')' || it == '.' }
        val plus = trimmed.startsWith("+")
        val digits = if (plus) trimmed.drop(1) else trimmed
        if (digits.length !in 3..20 || !digits.all(Char::isDigit)) return null
        return if (plus) "+$digits" else digits
    }

    /** Splits items into pages of at most [budget] bytes of JSON each (an oversized item is cut short by the caller). */
    fun pages(items: List<JSONObject>, budget: Int = PAGE_BUDGET_BYTES): List<List<JSONObject>> {
        val pages = mutableListOf<MutableList<JSONObject>>()
        var current = mutableListOf<JSONObject>()
        var size = 0
        for (item in items) {
            val itemSize = item.toString().toByteArray(Charsets.UTF_8).size + 1
            if (current.isNotEmpty() && size + itemSize > budget) {
                pages += current
                current = mutableListOf()
                size = 0
            }
            current += item
            size += itemSize
        }
        if (current.isNotEmpty() || pages.isEmpty()) pages += current
        return pages
    }

    /** The newest items that fit one link page, and whether any were left out. */
    fun linkPage(items: List<JSONObject>, budget: Int = LINK_PAGE_BUDGET_BYTES): Pair<List<JSONObject>, Boolean> {
        val (pages, cut) = linkPages(items, 1, budget)
        return pages.first() to cut
    }

    /** At most [maxPages] link pages of the first items; true when some were left out. */
    fun linkPages(items: List<JSONObject>, maxPages: Int, budget: Int = LINK_PAGE_BUDGET_BYTES): Pair<List<List<JSONObject>>, Boolean> {
        val all = pages(items.map(::shortenedForLink), budget)
        val kept = all.take(maxOf(1, maxPages))
        return kept to (kept.sumOf { it.size } < items.size)
    }

    /** A text is cut to [LINK_BODY_CHARS]; a contact card goes without its photo (it needs Wi-Fi). */
    private fun shortenedForLink(item: JSONObject): JSONObject {
        val body = item.optString("body")
        val longBody = body.length > LINK_BODY_CHARS
        if (!longBody && !item.has("photo")) return item
        return JSONObject(item.toString()).apply {
            if (longBody) put("body", body.take(LINK_BODY_CHARS) + "…")
            remove("photo")
        }
    }

    /** [hidden]: messages of the conversation only the phone's own Messages app shows (first page only). */
    fun pagePayload(request: Request, index: Int, count: Int, items: List<JSONObject>, more: Boolean = false, hidden: Int = 0): JSONObject =
        JSONObject().put("version", 1).put("what", request.what.wire).put("requestId", request.requestId)
            .put("page", index).put("pages", count).put("more", more)
            .apply { if (hidden > 0) put("hidden", hidden) }
            .apply { request.threadId?.let { put("threadId", it) } }
            .apply { request.contactId?.let { put("contactId", it) } }
            .put("items", JSONArray(items))

    /** One piece of a media part (base64), in order; the Mac puts [count] pieces together. */
    fun mediaPayload(request: Request, type: String, index: Int, count: Int, data: ByteArray): JSONObject =
        JSONObject().put("version", 1).put("requestId", request.requestId).put("part", request.part)
            .put("type", type).put("index", index).put("count", count)
            .put("data", android.util.Base64.encodeToString(data, android.util.Base64.NO_WRAP))

    /** F3: with the thread (and, for a request that did not parse, what the Mac sent), so the Mac
     *  ends that conversation's spinner too. */
    fun errorPayload(request: Request?, error: String, raw: JSONObject? = null): JSONObject =
        JSONObject().put("version", 1).put("error", error).apply {
            if (request != null) {
                put("what", request.what.wire).put("requestId", request.requestId)
                request.threadId?.let { put("threadId", it) }
            } else if (raw != null) {
                raw.optString("what").takeIf { it.length in 1..16 }?.let { put("what", it) }
                raw.optString("requestId").takeIf { it.length in 1..64 }?.let { put("requestId", it) }
                if (raw.has("threadId")) raw.optLong("threadId", -1).takeIf { it >= 0 }?.let { put("threadId", it) }
            }
        }

    data class SmsRow(val id: Long, val threadId: Long, val address: String, val body: String, val date: Long, val sent: Boolean, val read: Boolean,
                      val attachments: List<Attachment> = emptyList(), val subId: Int = -1)

    /** An MMS part the Mac can ask for (`what: "media"`, `part`). */
    data class Attachment(val part: Long, val type: String, val name: String)

    /** The part types that are attachments (not the text and not the SMIL layout). */
    fun isAttachment(type: String) = type != "text/plain" && type != "application/smil"

    /** An MMS's own text (its text parts); the attachments travel as [Attachment]s. */
    fun mmsText(parts: List<Pair<String, String?>>): String =
        parts.filter { it.first == "text/plain" }.mapNotNull { it.second?.trim()?.takeIf(String::isNotEmpty) }.joinToString("\n")

    data class ThreadSummary(val threadId: Long, val address: String, val snippet: String, val date: Long, val unread: Int, val count: Int,
                             val newestId: Long = 0)

    /** MMS ids live above every SMS id, so the Mac never takes one for the other (HW 2026-11-24). */
    const val MMS_ID_OFFSET = 1L shl 40

    fun isMms(id: Long): Boolean = id >= MMS_ID_OFFSET

    /** What an MMS says: its text parts, then one label per attachment (the Mac shows no media). */
    fun mmsBody(parts: List<Pair<String, String?>>): String {
        val texts = parts.filter { it.first == "text/plain" }.mapNotNull { it.second?.trim()?.takeIf(String::isNotEmpty) }
        val labels = parts.map { it.first }.filter { it != "text/plain" && it != "application/smil" }.map { type ->
            when {
                type.startsWith("image/") -> "📷 Photo"
                type.startsWith("video/") -> "🎬 Video"
                type.startsWith("audio/") -> "🎤 Audio"
                type == "text/x-vcard" || type == "text/vcard" -> "👤 Contact"
                else -> "📎 Attachment"
            }
        }
        return (texts + labels).joinToString("\n").ifEmpty { "MMS" }
    }

    /** SMS and MMS of one conversation, newest first, at most [limit]; true when more are left. */
    fun newest(sms: List<SmsRow>, mms: List<SmsRow>, limit: Int): Pair<List<SmsRow>, Boolean> {
        val all = (sms + mms).sortedByDescending { it.date }
        return all.take(limit) to (all.size > limit)
    }

    /** Rows newest first → one summary per thread, newest thread first. */
    fun threads(rows: List<SmsRow>, limit: Int = MAX_THREADS): List<ThreadSummary> {
        val byThread = linkedMapOf<Long, MutableList<SmsRow>>()
        rows.sortedByDescending { it.date }.forEach { byThread.getOrPut(it.threadId) { mutableListOf() } += it }
        return byThread.values.take(limit).map { messages ->
            val newest = messages.first()
            val address = messages.firstOrNull { !it.sent && it.address.isNotBlank() }?.address ?: newest.address
            ThreadSummary(newest.threadId, address, newest.body.take(160), newest.date,
                          messages.count { !it.sent && !it.read }, messages.size, newest.id)
        }
    }

    fun smsJson(row: SmsRow) = JSONObject().put("id", row.id).put("threadId", row.threadId)
        .put("address", row.address.take(64)).put("body", row.body.take(MAX_BODY_CHARS * 2))
        .put("date", row.date).put("sent", row.sent).put("read", row.read)
        .apply { if (row.subId >= 0) put("subId", row.subId) }
        .apply {
            if (row.attachments.isNotEmpty()) put("attachments", JSONArray(row.attachments.map {
                JSONObject().put("part", it.part).put("type", it.type.take(64)).put("name", it.name.take(64))
            }))
        }
}

/**
 * Review 2026-11-24 (P2): the message id is outside the AEAD, the clientId inside it. A text is sent
 * once per Mac and clientId; a repeat within [ttlMillis] is refused as a duplicate. Bounded.
 */
internal class PhoneAppsSentIds(private val ttlMillis: Long = 10 * 60_000L, private val max: Int = 512,
                                private val now: () -> Long = System::currentTimeMillis) {
    private val sent = LinkedHashMap<String, Long>()

    @Synchronized fun contains(deviceId: String, clientId: String): Boolean {
        prune()
        return "$deviceId|$clientId" in sent
    }

    /** True the first time; false for a repeat. */
    @Synchronized fun claim(deviceId: String, clientId: String): Boolean {
        prune()
        val key = "$deviceId|$clientId"
        if (key in sent) return false
        sent[key] = now()
        while (sent.size > max) sent.remove(sent.keys.first())
        return true
    }

    private fun prune() {
        val cutoff = now() - ttlMillis
        sent.entries.removeAll { it.value < cutoff }
    }
}
