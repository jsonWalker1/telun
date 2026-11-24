package dev.bridgey.android

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream

class MmsPduTest {
    private fun uintvar(value: Int) = ByteArrayOutputStream().also { MmsPdu.uintvar(it, value) }.toByteArray()

    @Test fun uintvarsAreSevenBitGroupsMostSignificantFirst() {
        assertArrayEquals(byteArrayOf(0x00), uintvar(0))
        assertArrayEquals(byteArrayOf(0x7F), uintvar(127))
        assertArrayEquals(byteArrayOf(0x81.toByte(), 0x00), uintvar(128))
        assertArrayEquals(byteArrayOf(0x83.toByte(), 0xFF.toByte(), 0x7F), uintvar(65_535))
    }

    /** Reads the PDU back the way an MMSC does: headers, then the multipart body. */
    @Test fun aSendRequestCarriesTheHeadersSmilAttachmentAndText() {
        val photo = ByteArray(40_000) { (it % 251).toByte() }
        val pdu = MmsPdu.sendRequest("+420602118440", "Ahoj 😊", listOf(MmsPdu.Part("image/jpeg", "image.jpg", photo)), transactionId = "T1")
        var i = 0
        fun byte() = pdu[i++].toInt() and 0xFF
        fun text(): String { val start = i; while (pdu[i] != 0.toByte()) i++; return String(pdu, start, i++ - start, Charsets.UTF_8) }
        fun uint(): Int { var v = 0; while (true) { val b = byte(); v = (v shl 7) or (b and 0x7F); if (b and 0x80 == 0) return v } }
        assertEquals(0x8C, byte()); assertEquals(0x80, byte())
        assertEquals(0x98, byte()); assertEquals("T1", text())
        assertEquals(0x8D, byte()); assertEquals(0x92, byte())
        assertEquals(0x89, byte()); assertEquals(0x01, byte()); assertEquals(0x81, byte())
        assertEquals(0x97, byte()); assertEquals("+420602118440/TYPE=PLMN", text())
        assertEquals(0x8A, byte()); assertEquals(0x80, byte())
        assertEquals(0x84, byte())
        val typeLength = byte()
        val typeEnd = i + typeLength
        assertEquals(0xB3, byte())
        assertEquals(0x8A, byte()); assertEquals("<smil>", text())
        assertEquals(0x89, byte()); assertEquals("application/smil", text())
        assertEquals(typeEnd, i)
        assertEquals(3, uint())
        val types = mutableListOf<String>()
        val sizes = mutableListOf<Int>()
        repeat(3) {
            val headersLength = uint()
            val dataLength = uint()
            val headersEnd = i + headersLength
            val ctLength = byte().let { if (it == 0x1F) uint() else it }
            val ctEnd = i + ctLength
            types += text()
            i = ctEnd
            assertEquals(0xC0, byte())
            i = headersEnd
            sizes += dataLength
            if (types.last() == "image/jpeg") assertArrayEquals(photo, pdu.copyOfRange(i, i + dataLength))
            if (types.last() == "text/plain") assertEquals("Ahoj 😊", String(pdu, i, dataLength, Charsets.UTF_8))
            i += dataLength
        }
        assertEquals(listOf("application/smil", "image/jpeg", "text/plain"), types)
        assertEquals(pdu.size, i)
        assertTrue(MmsPdu.smil(listOf(MmsPdu.Part("image/jpeg", "image.jpg", photo)), true).contains("<img src=\"image.jpg\" region=\"Image\"/>"))
    }

    @Test fun anMmsFromTheMacIsBoundedAndComesInOrder() {
        val header = JSONObject().put("address", "602 118 440").put("body", "x").put("clientId", "c1")
            .put("type", "image/gif").put("name", "../cat.gif").put("size", 5)
        val mms = MmsOutgoing.parse(header)!!
        assertEquals("..cat.gif", mms.name)
        assertFalse(mms.add(1, byteArrayOf(1)))
        assertTrue(mms.add(0, byteArrayOf(1, 2, 3)))
        assertFalse(mms.add(1, byteArrayOf(1, 2, 3)))
        assertTrue(mms.add(1, byteArrayOf(4, 5)))
        assertTrue(mms.complete)
        assertArrayEquals(byteArrayOf(1, 2, 3, 4, 5), mms.part().data)
        assertNull(MmsOutgoing.parse(JSONObject(header.toString()).put("type", "application/x-sh")))
        assertNull(MmsOutgoing.parse(JSONObject(header.toString()).put("size", MmsOutgoing.MAX_BYTES + 1)))
        assertNull(MmsOutgoing.parse(JSONObject(header.toString()).put("address", "Vodafone")))
        assertNotNull(MmsOutgoing.parse(JSONObject(header.toString()).put("body", "")))
    }

    @Test fun mediaRequestsNeedAPart() {
        assertNull(PhoneAppsProtocol.parseRequest(JSONObject().put("what", "media").put("requestId", "r")))
        assertEquals(9L, PhoneAppsProtocol.parseRequest(JSONObject().put("what", "media").put("part", 9).put("requestId", "r"))!!.part)
        assertFalse(PhoneAppsProtocol.fitsLink(PhoneAppsProtocol.What.MEDIA))
    }

    @Test fun onlyAPageWithHiddenMessagesSaysSo() {
        val request = PhoneAppsProtocol.Request(PhoneAppsProtocol.What.MESSAGES, 80, null, "r")
        assertEquals(1, PhoneAppsProtocol.pagePayload(request, 0, 1, emptyList(), hidden = 1).getInt("hidden"))
        assertFalse(PhoneAppsProtocol.pagePayload(request, 0, 1, emptyList()).has("hidden"))
    }

    @Test fun aTextOrMmsMayNameItsSim() {
        val text = JSONObject().put("address", "602118440").put("body", "x").put("clientId", "c")
        assertNull(PhoneAppsProtocol.parseSend(text)!!.subId)
        assertEquals(2, PhoneAppsProtocol.parseSend(JSONObject(text.toString()).put("subId", 2))!!.subId)
        assertNull(PhoneAppsProtocol.parseSend(JSONObject(text.toString()).put("subId", -5))!!.subId)
        val mms = JSONObject(text.toString()).put("type", "image/jpeg").put("size", 10).put("subId", 1)
        assertEquals(1, MmsOutgoing.parse(mms)!!.subId)
        assertTrue(PhoneAppsProtocol.fitsLink(PhoneAppsProtocol.What.SIMS))
    }
}
