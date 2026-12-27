package dev.telun.android

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Production builds the initiator with its secure defaults (AGENTS.md, "Standing review requirement: QR pairing call sites"):
 * a fresh pair.bind nonce per scan and no injected randomness. The QR v1 handshake replay went with that handshake
 * (TLS step 5); pair-v1 bytes are pinned by PairTlsTest against protocol/test-vectors/tls13/pair-v1.json.
 */
class QrPairingVectorReplayTest {
    private val payload = QrPairingV1.Payload(ByteArray(16) { 1 }, ByteArray(32) { 2 }, QrPairingV1.uuidBytes("ff185f1a-3937-46c7-af02-a48265daecbf")!!,
        ByteArray(32) { 3 })

    @Test
    fun theProductionDefaultUsesAFreshNoncePerScan() {
        fun bind() = QrPairingInitiator(payload, QrScanMode.New, "25b15cab-0000-4000-8000-000000000001", "n", ByteArray(65), { null }, { null })
            .tlsBind(ByteArray(32), ByteArray(65), ByteArray(65))
        val first = bind()
        val second = bind()
        assertTrue(first.nonce.size == 32)
        assertFalse(first.nonce.contentEquals(second.nonce))
        assertNotEquals(first.binder.toList(), second.binder.toList())
    }

    @Test
    fun noProductionCodeInjectsFixedValues() {
        // A supplementary static check (a source scan run as a test): the coordinator's call of the initiator passes no randomness.
        val main = File(System.getProperty("telun.repoRoot"), "android/app/src/main/java/dev/telun/android")
        val coordinator = File(main, "PairingCoordinator.kt").readText()
        val start = coordinator.indexOf("QrPairingInitiator(")
        assertTrue(start >= 0)
        var depth = 0
        var end = start
        for (i in start until coordinator.length) {
            if (coordinator[i] == '(') depth++
            if (coordinator[i] == ')') { depth--; if (depth == 0) { end = i; break } }
        }
        val call = coordinator.substring(start, end)
        for (parameter in listOf("fresh", "random")) assertFalse("the coordinator passes no $parameter", call.contains(parameter))
    }
}
