package dev.bridgey.android

import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * M2.4-T3: the shared, hand-authored corpus protocol/test-vectors/qr-pairing-v1-corpus.json. The expectations
 * come from docs/QR_PAIRING_V1.md, not from this implementation; the Mac test reads the same file. A case the two
 * platforms disagree on is a finding to report, not an expectation to edit. Only the `scan` part is still used: the
 * qrpair.* messages went with the QR v1 handshake (TLS step 5).
 */
class QrPairingCorpusTest {
    private val json = JSONObject(File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/qr-pairing-v1-corpus.json").readText())
    private val scan = json.getJSONArray("scan")

    private fun scanName(result: QrPairingV1.ScanResult) = when (result) {
        is QrPairingV1.ScanResult.Code -> "payload"
        QrPairingV1.ScanResult.NotBridgey -> "notBridgey"
        QrPairingV1.ScanResult.NewerVersion -> "newerVersion"
    }

    @Test
    fun theScanCorpusIsNotEmptyAndCoversEveryOutcome() {
        assertTrue(scan.length() >= 40)
        assertEquals(setOf("payload", "notBridgey", "newerVersion"), (0 until scan.length()).map { scan.getJSONObject(it).getString("expect") }.toSet())
    }

    @Test
    fun everyScanCaseIsClassifiedAsTheCorpusSays() {
        val wrong = (0 until scan.length()).map { scan.getJSONObject(it) }.mapNotNull { item ->
            val got = scanName(QrPairingV1.scan(item.getString("input")))
            if (got == item.getString("expect")) null else "${item.getString("name")}: expected ${item.getString("expect")}, got $got"
        }
        assertTrue("scan disagreements:\n" + wrong.joinToString("\n"), wrong.isEmpty())
    }
}
