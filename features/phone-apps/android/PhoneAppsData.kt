package dev.bridgey.android

import android.Manifest
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.CallLog
import android.provider.ContactsContract
import android.provider.Telephony
import android.telephony.SmsManager
import org.json.JSONArray
import org.json.JSONObject

/**
 * PHONE & MESSAGES ON THE MAC: reads the phone's contacts, call log and SMS, sends an SMS, and
 * watches for changes. Only what the Mac shows leaves the phone, and only when the Mac asks. Telun is
 * not the default SMS app: it cannot mark messages read or delete them; Android itself files a sent
 * message under Sent. MMS show as their text and a label per attachment; RCS (chat) messages are in
 * Samsung's own store, which no other app can read, and are not shown.
 */
internal class PhoneAppsData(private val context: Context) {
    companion object {
        val PERMISSIONS = arrayOf(
            Manifest.permission.READ_CONTACTS, Manifest.permission.READ_CALL_LOG,
            Manifest.permission.READ_SMS, Manifest.permission.SEND_SMS,
        )
        private const val SMS_SENT_ACTION = "dev.bridgey.android.SMS_SENT"
        private const val MMS_SENT_ACTION = "dev.bridgey.android.MMS_SENT"
    }

    /** P5: a PDU left by a process that died mid-send (recipient, text, attachment) goes at start. */
    fun removeLeftoverMms() {
        java.io.File(context.cacheDir, "mms").listFiles()?.forEach { it.delete() }
    }

    fun hasPermissions(): Boolean = PERMISSIONS.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    private val names = object : LinkedHashMap<String, String>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?) = size > 500
    }

    /** The contact's name for a number, or "" (cached; PhoneLookup matches number formats). */
    @Synchronized
    fun nameFor(address: String): String {
        if (address.isBlank()) return ""
        names[address]?.let { return it }
        val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(address))
        val name = runCatching {
            context.contentResolver.query(uri, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0).orEmpty() else ""
            }
        }.getOrNull().orEmpty()
        names[address] = name
        return name
    }

    /** Every contact with a number: name, numbers (with their label), e-mails (for the Mac's calendar), starred. */
    fun contacts(): List<JSONObject> {
        data class Entry(val name: String, val starred: Boolean, val numbers: MutableList<JSONObject> = mutableListOf(), val emails: MutableList<String> = mutableListOf())
        val byId = linkedMapOf<Long, Entry>()
        val projection = arrayOf(
            ContactsContract.Data.CONTACT_ID, ContactsContract.Data.DISPLAY_NAME_PRIMARY, ContactsContract.Data.STARRED,
            ContactsContract.Data.MIMETYPE, ContactsContract.Data.DATA1, ContactsContract.Data.DATA2,
        )
        val selection = "${ContactsContract.Data.MIMETYPE} IN (?, ?)"
        val args = arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE, ContactsContract.CommonDataKinds.Email.CONTENT_ITEM_TYPE)
        context.contentResolver.query(ContactsContract.Data.CONTENT_URI, projection, selection, args,
                                      "${ContactsContract.Data.DISPLAY_NAME_PRIMARY} COLLATE LOCALIZED ASC")?.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                val name = c.getString(1).orEmpty()
                val entry = byId.getOrPut(id) { Entry(name.take(128), c.getInt(2) == 1) }
                val value = c.getString(4)?.trim().orEmpty()
                if (value.isEmpty()) continue
                if (c.getString(3) == ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE) {
                    if (entry.numbers.size < 6 && entry.numbers.none { it.optString("number") == value }) {
                        val label = ContactsContract.CommonDataKinds.Phone.getTypeLabel(context.resources, c.getInt(5), "").toString()
                        entry.numbers += JSONObject().put("number", value.take(32)).put("label", label.take(24))
                    }
                } else if (entry.emails.size < 4 && value.length <= 128) {
                    entry.emails += value.lowercase()
                }
            }
        }
        return byId.mapNotNull { (id, e) ->
            if (e.numbers.isEmpty()) return@mapNotNull null
            JSONObject().put("id", id).put("name", e.name).put("starred", e.starred)
                .put("numbers", JSONArray(e.numbers)).put("emails", JSONArray(e.emails))
        }
    }

    /**
     * One contact's whole card (user 2026-11-25: as the phone shows it): numbers and e-mails with
     * their labels, company and job title, addresses, birthday and other dates, websites, nickname,
     * note and its small photo. Bounded so it fits one page; null when it is gone.
     */
    fun contactCard(id: Long): JSONObject? {
        val card = JSONObject().put("id", id)
        val numbers = JSONArray(); val emails = JSONArray(); val addresses = JSONArray()
        val events = JSONArray(); val websites = JSONArray()
        var found = false
        val projection = arrayOf(ContactsContract.Data.DISPLAY_NAME_PRIMARY, ContactsContract.Data.STARRED, ContactsContract.Data.MIMETYPE,
                                 ContactsContract.Data.DATA1, ContactsContract.Data.DATA2, ContactsContract.Data.DATA3, ContactsContract.Data.DATA4)
        context.contentResolver.query(ContactsContract.Data.CONTENT_URI, projection, "${ContactsContract.Data.CONTACT_ID} = ?",
                                      arrayOf(id.toString()), null)?.use { c ->
            while (c.moveToNext()) {
                found = true
                card.put("name", c.getString(0).orEmpty().take(128)).put("starred", c.getInt(1) == 1)
                val value = c.getString(3)?.trim().orEmpty()
                if (value.isEmpty()) continue
                val type = c.getInt(4)
                val custom = c.getString(5).orEmpty()
                fun label(text: CharSequence) = text.toString().take(24)
                when (c.getString(2)) {
                    ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE -> if (numbers.length() < 8) numbers.put(JSONObject().put("number", value.take(32))
                        .put("label", label(ContactsContract.CommonDataKinds.Phone.getTypeLabel(context.resources, type, custom))))
                    ContactsContract.CommonDataKinds.Email.CONTENT_ITEM_TYPE -> if (emails.length() < 6 && value.length <= 128) emails.put(JSONObject().put("email", value.lowercase())
                        .put("label", label(ContactsContract.CommonDataKinds.Email.getTypeLabel(context.resources, type, custom))))
                    ContactsContract.CommonDataKinds.StructuredPostal.CONTENT_ITEM_TYPE -> if (addresses.length() < 4) addresses.put(JSONObject().put("address", value.take(300))
                        .put("label", label(ContactsContract.CommonDataKinds.StructuredPostal.getTypeLabel(context.resources, type, custom))))
                    ContactsContract.CommonDataKinds.Event.CONTENT_ITEM_TYPE -> if (events.length() < 4) events.put(JSONObject().put("date", value.take(16))
                        .put("label", label(if (type == ContactsContract.CommonDataKinds.Event.TYPE_BIRTHDAY) "birthday" else ContactsContract.CommonDataKinds.Event.getTypeLabel(context.resources, type, custom))))
                    ContactsContract.CommonDataKinds.Website.CONTENT_ITEM_TYPE -> if (websites.length() < 4) websites.put(value.take(200))
                    ContactsContract.CommonDataKinds.Organization.CONTENT_ITEM_TYPE -> {
                        card.put("company", value.take(128))
                        c.getString(6)?.trim()?.takeIf { it.isNotEmpty() }?.let { card.put("jobTitle", it.take(128)) }
                    }
                    ContactsContract.CommonDataKinds.Nickname.CONTENT_ITEM_TYPE -> card.put("nickname", value.take(64))
                    ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE -> card.put("note", value.take(1_000))
                }
            }
        }
        if (!found) return null
        card.put("numbers", numbers).put("emails", emails).put("addresses", addresses).put("events", events).put("websites", websites)
        // The small photo (the contacts provider's thumbnail, about 96 px), when it fits the page.
        runCatching {
            val uri = android.content.ContentUris.withAppendedId(ContactsContract.Contacts.CONTENT_URI, id)
            ContactsContract.Contacts.openContactPhotoInputStream(context.contentResolver, uri, false)?.use { it.readBytes() }
        }.getOrNull()?.takeIf { it.size <= 12_000 }?.let {
            card.put("photo", android.util.Base64.encodeToString(it, android.util.Base64.NO_WRAP))
        }
        return card
    }

    /** The last calls, newest first: number, name, type (incoming/outgoing/missed/rejected), date, seconds. */
    fun calls(limit: Int = PhoneAppsProtocol.MAX_CALLS): List<JSONObject> {
        val out = mutableListOf<JSONObject>()
        val projection = arrayOf(CallLog.Calls._ID, CallLog.Calls.NUMBER, CallLog.Calls.CACHED_NAME, CallLog.Calls.TYPE,
                                 CallLog.Calls.DATE, CallLog.Calls.DURATION, CallLog.Calls.PHONE_ACCOUNT_ID)
        val accounts = subIdsByAccountId()
        context.contentResolver.query(CallLog.Calls.CONTENT_URI, projection, null, null, "${CallLog.Calls.DATE} DESC")?.use { c ->
            while (c.moveToNext() && out.size < limit) {
                val number = c.getString(1).orEmpty()
                val type = when (c.getInt(3)) {
                    CallLog.Calls.INCOMING_TYPE -> "incoming"
                    CallLog.Calls.OUTGOING_TYPE -> "outgoing"
                    CallLog.Calls.MISSED_TYPE -> "missed"
                    CallLog.Calls.REJECTED_TYPE, CallLog.Calls.BLOCKED_TYPE -> "rejected"
                    else -> "other"
                }
                val name = c.getString(2)?.takeIf { it.isNotBlank() } ?: nameFor(number)
                out += JSONObject().put("id", c.getLong(0)).put("number", number.take(32)).put("name", name.take(128))
                    .put("type", type).put("date", c.getLong(4)).put("duration", c.getLong(5))
                    .apply { c.getString(6)?.let(accounts::get)?.let { put("subId", it) } }
            }
        }
        return out
    }

    private fun smsRows(selection: String?, args: Array<String>?, limit: Int): List<PhoneAppsProtocol.SmsRow> {
        val out = mutableListOf<PhoneAppsProtocol.SmsRow>()
        val projection = arrayOf(Telephony.Sms._ID, Telephony.Sms.THREAD_ID, Telephony.Sms.ADDRESS, Telephony.Sms.BODY,
                                 Telephony.Sms.DATE, Telephony.Sms.TYPE, Telephony.Sms.READ, Telephony.Sms.SUBSCRIPTION_ID)
        context.contentResolver.query(Telephony.Sms.CONTENT_URI, projection, selection, args, "${Telephony.Sms.DATE} DESC")?.use { c ->
            while (c.moveToNext() && out.size < limit) {
                val type = c.getInt(5)
                // Drafts and failed or queued messages are not part of the conversation yet.
                if (type != Telephony.Sms.MESSAGE_TYPE_INBOX && type != Telephony.Sms.MESSAGE_TYPE_SENT) continue
                out += PhoneAppsProtocol.SmsRow(c.getLong(0), c.getLong(1), c.getString(2).orEmpty(), c.getString(3).orEmpty(),
                                                c.getLong(4), type == Telephony.Sms.MESSAGE_TYPE_SENT, c.getInt(6) == 1,
                                                subId = if (c.isNull(7)) -1 else c.getInt(7))
            }
        }
        return out
    }

    /**
     * Inbox and sent MMS (HW 2026-11-24: a sent MMS was missing from a conversation), without their
     * content: [withContent] reads it for the few that are shown. MMS dates are in seconds.
     */
    private fun mmsRows(selection: String?, args: Array<String>?, limit: Int): List<PhoneAppsProtocol.SmsRow> {
        val out = mutableListOf<PhoneAppsProtocol.SmsRow>()
        val projection = arrayOf(Telephony.Mms._ID, Telephony.Mms.THREAD_ID, Telephony.Mms.DATE, Telephony.Mms.MESSAGE_BOX, Telephony.Mms.READ,
                                 Telephony.Mms.SUBSCRIPTION_ID)
        // Counts and the error's class only, never content.
        runCatching {
            context.contentResolver.query(Telephony.Mms.CONTENT_URI, projection, selection, args, "${Telephony.Mms.DATE} DESC")?.use { c ->
                while (c.moveToNext() && out.size < limit) {
                    val box = c.getInt(3)
                    if (box != Telephony.Mms.MESSAGE_BOX_INBOX && box != Telephony.Mms.MESSAGE_BOX_SENT) continue
                    out += PhoneAppsProtocol.SmsRow(PhoneAppsProtocol.MMS_ID_OFFSET + c.getLong(0), c.getLong(1), "", "",
                                                    c.getLong(2) * 1_000, box == Telephony.Mms.MESSAGE_BOX_SENT, c.getInt(4) == 1,
                                                    subId = if (c.isNull(5)) -1 else c.getInt(5))
                }
            } ?: android.util.Log.w("Bridgey", "PHONE_APPS mms query returned no cursor")
        }.onFailure { android.util.Log.w("Bridgey", "PHONE_APPS mms read failed error=${it.javaClass.simpleName}") }
        return out
    }

    /** An MMS row with its text, its attachments and the other party's number filled in ([labels]: the
     *  attachments named in the text too, for a conversation's snippet). */
    private fun withContent(row: PhoneAppsProtocol.SmsRow, labels: Boolean = false): PhoneAppsProtocol.SmsRow {
        if (!PhoneAppsProtocol.isMms(row.id)) return row
        val id = row.id - PhoneAppsProtocol.MMS_ID_OFFSET
        val parts = mmsParts(id)
        val typed = parts.map { it.type to it.text }
        val attachments = parts.filter { PhoneAppsProtocol.isAttachment(it.type) }
            .map { PhoneAppsProtocol.Attachment(it.id, it.type, it.name) }
        val body = if (labels || attachments.isEmpty()) PhoneAppsProtocol.mmsBody(typed) else PhoneAppsProtocol.mmsText(typed)
        return row.copy(body = body, address = mmsAddress(id, row.sent), attachments = attachments)
    }

    private class MmsPart(val id: Long, val type: String, val name: String, val text: String?)

    private fun mmsParts(id: Long): List<MmsPart> = runCatching {
        val parts = mutableListOf<MmsPart>()
        context.contentResolver.query(Uri.parse("content://mms/part"), arrayOf("_id", "ct", "text", "_data", "cl", "name"), "mid = ?", arrayOf(id.toString()), null)?.use { c ->
            while (c.moveToNext()) {
                val type = c.getString(1).orEmpty().lowercase()
                val text = if (type != "text/plain") null else c.getString(2) ?: if (c.isNull(3)) null else runCatching {
                    context.contentResolver.openInputStream(Uri.parse("content://mms/part/${c.getLong(0)}"))?.use {
                        it.readBytes().take(PhoneAppsProtocol.MAX_BODY_CHARS * 4).toByteArray().toString(Charsets.UTF_8)
                    }
                }.getOrNull()
                parts += MmsPart(c.getLong(0), type, (c.getString(4) ?: c.getString(5)).orEmpty(), text)
            }
        }
        parts
    }.getOrDefault(emptyList())

    /** One attachment of an MMS (by part id): its type and bytes, or null when it is not one or too large. */
    fun mediaPart(partId: Long): Pair<String, ByteArray>? = runCatching {
        val type = context.contentResolver.query(Uri.parse("content://mms/part"), arrayOf("ct"), "_id = ?", arrayOf(partId.toString()), null)?.use { c ->
            if (c.moveToFirst()) c.getString(0).orEmpty().lowercase() else null
        } ?: return null
        if (!PhoneAppsProtocol.isAttachment(type)) return null
        context.contentResolver.openInputStream(Uri.parse("content://mms/part/$partId"))?.use { input ->
            val buffer = java.io.ByteArrayOutputStream()
            val chunk = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(chunk)
                if (n < 0) break
                buffer.write(chunk, 0, n)
                if (buffer.size() > PhoneAppsProtocol.MAX_MEDIA_BYTES) return null
            }
            type to buffer.toByteArray()
        }
    }.getOrNull()

    // Dual SIM (2026-11-24). READ_PHONE_STATE is already the Calls feature's permission.

    /** The active SIMs, by slot; empty without READ_PHONE_STATE or with one SIM's worth of nothing. */
    fun sims(): List<JSONObject> = runCatching {
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) return emptyList()
        val manager = context.getSystemService(android.telephony.SubscriptionManager::class.java) ?: return emptyList()
        val sms = android.telephony.SubscriptionManager.getDefaultSmsSubscriptionId()
        val voice = android.telephony.SubscriptionManager.getDefaultVoiceSubscriptionId()
        (manager.activeSubscriptionInfoList ?: emptyList()).sortedBy { it.simSlotIndex }.map { info ->
            val name = info.displayName?.toString()?.takeIf { it.isNotBlank() } ?: info.carrierName?.toString().orEmpty()
            JSONObject().put("subId", info.subscriptionId).put("slot", info.simSlotIndex)
                .put("name", name.ifBlank { "SIM ${info.simSlotIndex + 1}" }.take(32))
                .put("color", String.format("#%06X", info.iconTint and 0xFFFFFF))
                .put("defaultSms", info.subscriptionId == sms).put("defaultVoice", info.subscriptionId == voice)
        }
    }.getOrDefault(emptyList())

    fun isActiveSim(subId: Int): Boolean = sims().any { it.optInt("subId", -1) == subId }

    /** The SMS manager of [subId] (an active SIM), else the phone's default one. */
    private fun smsManager(subId: Int?): SmsManager? {
        val base = if (Build.VERSION.SDK_INT >= 31) context.getSystemService(SmsManager::class.java) else @Suppress("DEPRECATION") SmsManager.getDefault()
        if (subId == null) return base
        return if (Build.VERSION.SDK_INT >= 31) base?.createForSubscriptionId(subId) else @Suppress("DEPRECATION") SmsManager.getSmsManagerForSubscriptionId(subId)
    }

    /** Telecom's account for [subId], to place a call from that SIM. */
    fun phoneAccount(subId: Int): android.telecom.PhoneAccountHandle? = phoneAccounts().entries.firstOrNull { it.value == subId }?.key

    private fun phoneAccounts(): Map<android.telecom.PhoneAccountHandle, Int> = runCatching {
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) return emptyMap()
        val telecom = context.getSystemService(android.telecom.TelecomManager::class.java)
        val telephony = context.getSystemService(android.telephony.TelephonyManager::class.java)
        telecom.callCapablePhoneAccounts.mapNotNull { handle ->
            telephony.createForPhoneAccountHandle(handle)?.subscriptionId?.let { handle to it }
        }.toMap()
    }.getOrDefault(emptyMap())

    /** The call log's account id → SIM. */
    private fun subIdsByAccountId(): Map<String, Int> = phoneAccounts().mapKeys { it.key.id }

    /** The carrier's MMS size limit (300 KB when it does not say). */
    fun maxMmsBytes(): Int = runCatching {
        val manager = if (Build.VERSION.SDK_INT >= 31) context.getSystemService(SmsManager::class.java) else @Suppress("DEPRECATION") SmsManager.getDefault()
        @Suppress("DEPRECATION") manager?.carrierConfigValues?.getInt(SmsManager.MMS_CONFIG_MAX_MESSAGE_SIZE)
    }.getOrNull()?.takeIf { it > 0 } ?: 300 * 1024

    /**
     * Sends an encoded m-send-req through the phone's MMS service; [onResult] once: true when the
     * service sent it. The service files a message sent by an app that is not the default SMS app.
     */
    fun sendMms(pdu: ByteArray, subId: Int?, onResult: (Boolean, String?) -> Unit) {
        val manager = smsManager(subId) ?: run { onResult(false, "no_sms"); return }
        val folder = java.io.File(context.cacheDir, "mms").apply { mkdirs() }
        val file = java.io.File(folder, "send-${System.nanoTime()}.pdu")
        runCatching { file.writeBytes(pdu) }.onFailure { onResult(false, "write_failed"); return }
        val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        listOf("com.android.phone", "com.android.mms.service").forEach {
            runCatching { context.grantUriPermission(it, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
        val action = "$MMS_SENT_ACTION.${System.nanoTime()}"
        var done = false
        lateinit var receiver: BroadcastReceiver
        fun finish(ok: Boolean, error: String?) {
            if (done) return
            done = true
            runCatching { context.unregisterReceiver(receiver) }
            // F7: with no answer the MMS service may still be reading the file: it goes later.
            val release = {
                runCatching { context.revokeUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                file.delete()
            }
            if (error == "unknown") handler.postDelayed({ release() }, 10 * 60_000L) else release()
            onResult(ok, error)
        }
        receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                finish(resultCode == android.app.Activity.RESULT_OK, if (resultCode == android.app.Activity.RESULT_OK) null else "mms_$resultCode")
            }
        }
        // F7: no answer is "unknown" (it may still go out), never a failure the Mac offers to retry.
        handler.postDelayed({ finish(false, "unknown") }, 120_000)
        val filter = IntentFilter(action)
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else context.registerReceiver(receiver, filter)
        val sent = PendingIntent.getBroadcast(context, 0, Intent(action).setPackage(context.packageName), PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_ONE_SHOT)
        runCatching { manager.sendMultimediaMessage(context, uri, null, null, sent) }.onFailure { finish(false, it.javaClass.simpleName) }
    }

    /** Who sent an incoming MMS (FROM, 137), or to whom a sent one went (TO, 151). */
    private fun mmsAddress(id: Long, sent: Boolean): String = runCatching {
        val wanted = if (sent) 151 else 137
        context.contentResolver.query(Uri.parse("content://mms/$id/addr"), arrayOf("address", "type"), null, null, null)?.use { c ->
            var found = ""
            while (c.moveToNext()) {
                val address = c.getString(0).orEmpty()
                if (c.getInt(1) == wanted && address.isNotBlank() && address != "insert-address-token") { found = address; break }
            }
            found
        }
    }.getOrNull().orEmpty()

    /** One row per conversation, newest first, with the contact's name (SMS and MMS). */
    fun threads(): List<JSONObject> {
        // F12: a renamed contact shows its new name with the next list (the cache lives one read).
        synchronized(this) { names.clear() }
        return PhoneAppsProtocol.threads(smsRows(null, null, limit = 5_000) + mmsRows(null, null, limit = 2_000)).map { t ->
            // Only a conversation whose newest message is an MMS reads that one MMS.
            val mms = if (PhoneAppsProtocol.isMms(t.newestId)) withContent(PhoneAppsProtocol.SmsRow(t.newestId, t.threadId, "", "", t.date, false, true), labels = true) else null
            val address = t.address.ifBlank { mms?.address.orEmpty() }
            JSONObject().put("threadId", t.threadId).put("address", address.take(64)).put("name", nameFor(address).take(128))
                .put("snippet", (mms?.body ?: t.snippet).take(160)).put("date", t.date).put("unread", t.unread).put("count", t.count)
        }
    }

    /** A conversation's messages (SMS and MMS), newest first, older than [before] when given; one more than asked says "more". */
    fun messages(threadId: Long, before: Long?): Pair<List<JSONObject>, Boolean> {
        val limit = PhoneAppsProtocol.MESSAGES_PER_PAGE
        val selection = if (before != null) "${Telephony.Sms.THREAD_ID} = ? AND ${Telephony.Sms.DATE} < ?" else "${Telephony.Sms.THREAD_ID} = ?"
        val args = if (before != null) arrayOf(threadId.toString(), before.toString()) else arrayOf(threadId.toString())
        // MMS dates are seconds: "older than before" is a second earlier than before rounded up.
        val mmsArgs = if (before != null) arrayOf(threadId.toString(), ((before + 999) / 1_000).toString()) else arrayOf(threadId.toString())
        val mms = mmsRows(selection, mmsArgs, limit + 1)
        val (rows, more) = PhoneAppsProtocol.newest(smsRows(selection, args, limit + 1), mms, limit)
        return rows.map { PhoneAppsProtocol.smsJson(withContent(it)) } to more
    }

    /**
     * Messages of a conversation this app cannot read (HW 2026-11-24: Samsung hides an MMS marked
     * "restricted" from every app but its own): the conversation's own count minus every SMS and MMS
     * row visible here. 0 when unknown.
     */
    fun hiddenInThread(threadId: Long): Int = runCatching {
        val total = context.contentResolver.query(Uri.parse("content://mms-sms/conversations?simple=true"), arrayOf("_id", "message_count"),
            "_id = ?", arrayOf(threadId.toString()), null)?.use { if (it.moveToFirst()) it.getInt(1) else null } ?: return 0
        fun count(uri: Uri) = context.contentResolver.query(uri, arrayOf("_id"), "thread_id = ?", arrayOf(threadId.toString()), null)?.use { it.count } ?: 0
        maxOf(0, total - count(Telephony.Sms.CONTENT_URI) - count(Telephony.Mms.CONTENT_URI))
    }.getOrDefault(0)

    /** Sends [body] to [address]; [onResult] gets true once the radio took every part. */
    fun sendSms(address: String, body: String, subId: Int?, onResult: (Boolean, String?) -> Unit) {
        val manager = smsManager(subId) ?: run { onResult(false, "no_sms"); return }
        val parts = manager.divideMessage(body)
        val action = "$SMS_SENT_ACTION.${System.nanoTime()}"
        var pending = parts.size
        var failed: String? = null
        var done = false
        lateinit var receiver: BroadcastReceiver
        // Answered exactly once: when the radio took every part, or after a minute without it (QA D2).
        fun finish(ok: Boolean, error: String?) {
            if (done) return
            done = true
            runCatching { context.unregisterReceiver(receiver) }
            onResult(ok, error)
        }
        receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                if (resultCode != android.app.Activity.RESULT_OK) failed = "radio_$resultCode"
                pending -= 1
                if (pending == 0) finish(failed == null, failed)
            }
        }
        handler.postDelayed({ finish(false, "unknown") }, 60_000)
        val filter = IntentFilter(action)
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else context.registerReceiver(receiver, filter)
        val intents = ArrayList((0 until parts.size).map { i ->
            PendingIntent.getBroadcast(context, i, Intent(action).setPackage(context.packageName), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)
        })
        runCatching { manager.sendMultipartTextMessage(address, null, parts, intents, null) }.onFailure {
            finish(false, it.javaClass.simpleName)
        }
    }

    private var observers: List<ContentObserver> = emptyList()
    private val handler = Handler(Looper.getMainLooper())

    /** Calls [onChanged] ("messages" or "calls") at most once a second while watching. */
    @Synchronized
    fun watch(onChanged: (String) -> Unit) {
        if (observers.isNotEmpty() || !hasPermissions()) return
        fun observer(what: String): ContentObserver {
            val fire = Runnable { onChanged(what) }
            return object : ContentObserver(handler) {
                override fun onChange(selfChange: Boolean) {
                    handler.removeCallbacks(fire)
                    handler.postDelayed(fire, 1_000)
                }
            }
        }
        val sms = observer("messages")
        val calls = observer("calls")
        runCatching {
            context.contentResolver.registerContentObserver(Telephony.Sms.CONTENT_URI, true, sms)
            context.contentResolver.registerContentObserver(Telephony.Mms.CONTENT_URI, true, sms)
            context.contentResolver.registerContentObserver(CallLog.Calls.CONTENT_URI, true, calls)
            observers = listOf(sms, calls)
        }
    }

    @Synchronized
    fun stopWatching() {
        observers.forEach { runCatching { context.contentResolver.unregisterContentObserver(it) } }
        observers = emptyList()
    }
}
