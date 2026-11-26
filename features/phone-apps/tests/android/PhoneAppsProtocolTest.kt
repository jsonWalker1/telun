package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneAppsProtocolTest {
    private fun row(id: Long, thread: Long, date: Long, sent: Boolean = false, read: Boolean = true, address: String = "+420602118440") =
        PhoneAppsProtocol.SmsRow(id, thread, address, "body $id", date, sent, read)

    @Test fun requestsAreParsedAndBounded() {
        val ok = PhoneAppsProtocol.parseRequest(JSONObject().put("what", "messages").put("threadId", 7).put("before", 99).put("requestId", "r1"))
        assertEquals(PhoneAppsProtocol.Request(PhoneAppsProtocol.What.MESSAGES, 7, 99, "r1"), ok)
        assertNull(PhoneAppsProtocol.parseRequest(JSONObject().put("what", "messages").put("requestId", "r1"))) // no thread
        assertNull(PhoneAppsProtocol.parseRequest(JSONObject().put("what", "photos").put("requestId", "r1")))
        assertNull(PhoneAppsProtocol.parseRequest(JSONObject().put("what", "contacts")))
        assertEquals(64, PhoneAppsProtocol.parseRequest(JSONObject().put("what", "calls").put("requestId", "x".repeat(200)))!!.requestId.length)
    }

    @Test fun onlyPlainNumbersCanBeTexted() {
        assertEquals("+420602118440", PhoneAppsProtocol.normalizedAddress(" +420 602-118 440 "))
        assertEquals("112", PhoneAppsProtocol.normalizedAddress("112"))
        assertNull(PhoneAppsProtocol.normalizedAddress("*#06#"))
        assertNull(PhoneAppsProtocol.normalizedAddress("jana@example.com"))
        assertNull(PhoneAppsProtocol.normalizedAddress("12"))
        assertNull(PhoneAppsProtocol.normalizedAddress("+" + "1".repeat(21)))
    }

    @Test fun sendNeedsABodyWithinTheLimit() {
        fun send(body: String) = PhoneAppsProtocol.parseSend(JSONObject().put("address", "602118440").put("body", body).put("clientId", "c"))
        assertEquals("ahoj", send("ahoj")?.body)
        assertNull(send("   "))
        assertNull(send("x".repeat(PhoneAppsProtocol.MAX_BODY_CHARS + 1)))
    }

    @Test fun pagesStayUnderTheBudgetAndKeepOrder() {
        val items = (0 until 50).map { JSONObject().put("i", it).put("pad", "x".repeat(90)) }
        val pages = PhoneAppsProtocol.pages(items, budget = 1_000)
        assertTrue(pages.size > 1)
        assertTrue(pages.all { page -> page.sumOf { it.toString().length + 1 } <= 1_000 })
        assertEquals((0 until 50).toList(), pages.flatten().map { it.getInt("i") })
        assertEquals(listOf(emptyList<JSONObject>()), PhoneAppsProtocol.pages(emptyList()))
    }

    @Test fun anOversizedItemGetsAPageOfItsOwnThatStillFitsTheMacsLimit() {
        val big = JSONObject().put("body", "ř".repeat(15_000)) // 30 KB, over the page budget
        val pages = PhoneAppsProtocol.pages(listOf(JSONObject().put("i", 1), big, JSONObject().put("i", 2)))
        assertEquals(3, pages.size)
        val request = PhoneAppsProtocol.Request(PhoneAppsProtocol.What.MESSAGES, 1, null, "r")
        assertTrue(PhoneAppsProtocol.pagePayload(request, 1, 3, pages[1]).toString().toByteArray().size < 60_000)
    }

    @Test fun threadsAreNewestFirstWithUnreadCountsAndTheOtherPartysNumber() {
        val threads = PhoneAppsProtocol.threads(listOf(
            row(1, thread = 10, date = 100, read = false),
            row(2, thread = 20, date = 300, sent = true, address = "+420777000111"),
            row(3, thread = 10, date = 200, sent = true),
            row(4, thread = 10, date = 150, read = false),
        ))
        assertEquals(listOf(20L, 10L), threads.map { it.threadId })
        assertEquals(2, threads[1].unread)
        assertEquals(3, threads[1].count)
        assertEquals("body 3", threads[1].snippet)
        assertEquals("+420777000111", threads[0].address)
    }

    // Labs 2026-11-24: over the BLE link an answer is one page that fits one 8 KiB link message.
    @Test fun aLinkPageIsTheNewestItemsThatFitAndSaysSomeWereLeftOut() {
        val items = (1..60).map { JSONObject().put("id", it).put("body", "ř".repeat(2_000)) }
        val (page, cut) = PhoneAppsProtocol.linkPage(items)
        assertTrue(cut)
        assertEquals(1, page.first().getInt("id"))
        assertTrue(page.all { it.getString("body").length <= PhoneAppsProtocol.LINK_BODY_CHARS + 1 })
        val request = PhoneAppsProtocol.Request(PhoneAppsProtocol.What.MESSAGES, 1, null, "r")
        assertTrue(PhoneAppsProtocol.pagePayload(request, 0, 1, page, more = true).toString().toByteArray().size <= BleWire.MAX_MESSAGE_PLAINTEXT)
        val (all, notCut) = PhoneAppsProtocol.linkPage(listOf(JSONObject().put("id", 1)))
        assertEquals(1, all.size)
        assertTrue(!notCut)
    }

    // User 2026-11-25: only attachments need Wi-Fi; contacts and the call log come in several link pages.
    @Test fun onlyAttachmentsStayOnWifi() {
        PhoneAppsProtocol.What.entries.forEach { assertEquals(it.wire, it != PhoneAppsProtocol.What.MEDIA, PhoneAppsProtocol.fitsLink(it)) }
        assertEquals(25, PhoneAppsProtocol.linkMaxPages(PhoneAppsProtocol.What.CONTACTS))
        assertEquals(1, PhoneAppsProtocol.linkMaxPages(PhoneAppsProtocol.What.THREADS))
        val contacts = (1..400).map { JSONObject().put("id", it).put("name", "Contact $it").put("numbers", "+420 777 000 ${100 + it}") }
        val (pages, cut) = PhoneAppsProtocol.linkPages(contacts, 25)
        assertTrue(pages.size in 2..25 && pages.all { p -> p.sumOf { it.toString().length + 1 } <= PhoneAppsProtocol.LINK_PAGE_BUDGET_BYTES })
        assertEquals(400, pages.sumOf { it.size })
        assertTrue(!cut)
        val (one, oneCut) = PhoneAppsProtocol.linkPages(contacts, 1)
        assertEquals(1, one.size)
        assertTrue(oneCut)
    }

    @Test fun aCardOverTheLinkGoesWithoutItsPhoto() {
        val card = JSONObject().put("id", 7).put("name", "A").put("photo", "x".repeat(12_000))
        val (pages, _) = PhoneAppsProtocol.linkPages(listOf(card), 1)
        assertTrue(!pages.single().single().has("photo"))
        assertTrue(card.has("photo"))
    }

    // HW 2026-11-24: a sent MMS was missing from a conversation.
    @Test fun anMmsSaysItsTextAndLabelsItsAttachments() {
        assertEquals("Ahoj\n📷 Photo", PhoneAppsProtocol.mmsBody(listOf("application/smil" to null, "image/jpeg" to null, "text/plain" to " Ahoj ")))
        assertEquals("MMS", PhoneAppsProtocol.mmsBody(emptyList()))
        assertEquals("🎬 Video\n📎 Attachment", PhoneAppsProtocol.mmsBody(listOf("video/mp4" to null, "application/pdf" to null)))
    }

    @Test fun smsAndMmsMixNewestFirstAndMmsIdsNeverMeetSmsIds() {
        val sms = listOf(row(3, thread = 80, date = 300), row(1, thread = 80, date = 100))
        val mms = listOf(row(PhoneAppsProtocol.MMS_ID_OFFSET + 3, thread = 80, date = 200, sent = true))
        val (rows, more) = PhoneAppsProtocol.newest(sms, mms, limit = 2)
        assertEquals(listOf(300L, 200L), rows.map { it.date })
        assertTrue(more)
        assertTrue(PhoneAppsProtocol.isMms(rows[1].id))
        assertTrue(!PhoneAppsProtocol.isMms(rows[0].id))
        val summary = PhoneAppsProtocol.threads(mms + sms).single()
        assertEquals(3L, summary.newestId)
    }

    @Test fun anErrorForAConversationNamesIt() {
        // F3: the Mac ends that conversation's spinner, also when the request itself did not parse.
        val request = PhoneAppsProtocol.parseRequest(JSONObject().put("version", 1).put("what", "messages").put("requestId", "r1").put("threadId", 7))
        assertEquals(7L, PhoneAppsProtocol.errorPayload(request, "off").getLong("threadId"))
        val raw = JSONObject().put("what", "messages").put("requestId", "r2").put("threadId", 9)
        val error = PhoneAppsProtocol.errorPayload(null, "not_allowed", raw)
        assertEquals("r2", error.getString("requestId"))
        assertEquals(9L, error.getLong("threadId"))
    }

    @Test fun aTextIsSentOncePerMacAndClientId() {
        // P2: a replayed envelope (new message id, same clientId inside the AEAD) sends nothing.
        var now = 0L
        val sent = PhoneAppsSentIds(ttlMillis = 1_000, max = 2, now = { now })
        assertTrue(sent.claim("mac-1", "c1"))
        assertTrue(!sent.claim("mac-1", "c1"))
        assertTrue(sent.claim("mac-2", "c1"))
        now = 2_000
        assertTrue("forgotten after the TTL", sent.claim("mac-1", "c1"))
        sent.claim("mac-1", "c2"); sent.claim("mac-1", "c3")
        assertTrue("bounded: the oldest goes", !sent.contains("mac-1", "c1") || !sent.contains("mac-2", "c1"))
    }

    @Test fun anInstallThatHadPhoneAppsOnKeepsItForTheMacItUses() {
        assertEquals(setOf("mac-a"), phoneAppsMacsAfterUpdate(true, "mac-a", setOf("mac-a", "mac-b")))
        assertEquals(setOf("mac-a"), phoneAppsMacsAfterUpdate(true, null, setOf("mac-a")))
        assertTrue("several Macs, none preferred: the user chooses", phoneAppsMacsAfterUpdate(true, null, setOf("mac-a", "mac-b")).isEmpty())
        assertTrue("a forgotten preferred Mac is not allowed", phoneAppsMacsAfterUpdate(true, "gone", setOf("mac-a", "mac-b")).isEmpty())
        assertTrue(phoneAppsMacsAfterUpdate(false, "mac-a", setOf("mac-a")).isEmpty())
    }

    @Test fun aContactCardRequestNeedsItsContact() {
        val ok = PhoneAppsProtocol.parseRequest(JSONObject().put("version", 1).put("what", "contact").put("requestId", "r").put("contactId", 7))
        assertEquals(7L, ok?.contactId)
        assertNull(PhoneAppsProtocol.parseRequest(JSONObject().put("version", 1).put("what", "contact").put("requestId", "r")))
        assertTrue(PhoneAppsProtocol.fitsLink(PhoneAppsProtocol.What.CONTACT))
        assertEquals(7L, PhoneAppsProtocol.pagePayload(ok!!, 0, 1, emptyList()).getLong("contactId"))
    }
}
