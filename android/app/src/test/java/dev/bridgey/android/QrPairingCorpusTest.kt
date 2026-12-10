package dev.bridgey.android

import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * M2.4-T3: the shared, hand-authored corpus protocol/test-vectors/qr-pairing-v1-corpus.json. The expectations
 * come from docs/QR_PAIRING_V1.md, not from this implementation; the Mac test reads the same file. A case the two
 * platforms disagree on is a finding to report, not an expectation to edit.
 */
class QrPairingCorpusTest {
    private val json = JSONObject(File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/qr-pairing-v1-corpus.json").readText())
    private val scan = json.getJSONArray("scan")
    private val messages = json.getJSONArray("messages")

    private fun scanName(result: QrPairingV1.ScanResult) = when (result) {
        is QrPairingV1.ScanResult.Code -> "payload"
        QrPairingV1.ScanResult.NotBridgey -> "notBridgey"
        QrPairingV1.ScanResult.NewerVersion -> "newerVersion"
    }

    private fun kindName(message: QrPairingMessage?) = when (message) {
        is QrPairingMessage.Initiate -> "init"
        is QrPairingMessage.Response -> "resp"
        is QrPairingMessage.MacAuth -> "mac_auth"
        is QrPairingMessage.PhoneAuth -> "phone_auth"
        is QrPairingMessage.Done -> "done"
        is QrPairingMessage.Reject -> "reject"
        null -> "refused"
    }

    @Test
    fun theCorpusIsNotEmptyAndCoversEveryOutcome() {
        assertTrue(scan.length() >= 40)
        assertTrue(messages.length() >= 80)
        assertEquals(setOf("payload", "notBridgey", "newerVersion"), (0 until scan.length()).map { scan.getJSONObject(it).getString("expect") }.toSet())
        assertEquals(
            setOf("init", "resp", "mac_auth", "phone_auth", "done", "reject", "refused"),
            (0 until messages.length()).map { messages.getJSONObject(it).getString("expect") }.toSet(),
        )
    }

    @Test
    fun everyScanCaseIsClassifiedAsTheCorpusSays() {
        val wrong = (0 until scan.length()).map { scan.getJSONObject(it) }.mapNotNull { item ->
            val got = scanName(QrPairingV1.scan(item.getString("input")))
            if (got == item.getString("expect")) null else "${item.getString("name")}: expected ${item.getString("expect")}, got $got"
        }
        assertTrue("scan disagreements:\n" + wrong.joinToString("\n"), wrong.isEmpty())
    }

    @Test
    fun everyMessageLineIsAcceptedOrRefusedAsTheCorpusSays() {
        val wrong = (0 until messages.length()).map { messages.getJSONObject(it) }.mapNotNull { item ->
            val got = kindName(QrPairingMessage.decode(item.getString("line")))
            if (got == item.getString("expect")) null else "${item.getString("name")}: expected ${item.getString("expect")}, got $got"
        }
        assertTrue("message disagreements:\n" + wrong.joinToString("\n"), wrong.isEmpty())
    }

    @Test
    fun aByteOrderMarkBeforeAnOtherwiseValidLineIsRefused() {
        // Not in the shared file: Foundation's JSONSerialization drops U+FEFF when it reads the corpus.
        val good = QrPairingMessage.Done("3f2c9e1a-7b4d-4c8e-9a21-5d6e7f8091a2", ByteArray(32)).encoded()
        assertEquals("done", kindName(QrPairingMessage.decode(good)))
        assertEquals("refused", kindName(QrPairingMessage.decode("\uFEFF$good")))
    }

    @Test
    fun anAcceptedLineEncodesBackToExactlyItself() {
        for (i in 0 until messages.length()) {
            val item = messages.getJSONObject(i)
            if (item.getString("expect") == "refused" || item.getString("name").contains("another order") || item.getString("name").contains("a space after")) continue
            val message = QrPairingMessage.decode(item.getString("line")) ?: error(item.getString("name"))
            assertEquals(item.getString("name"), item.getString("line"), message.encoded())
        }
    }
}
