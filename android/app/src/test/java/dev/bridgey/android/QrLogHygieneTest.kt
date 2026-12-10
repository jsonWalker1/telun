package dev.bridgey.android

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * M2.4-T4, a SOURCE SCAN (static check run as a test, not a behaviour test): no log or diagnostics statement in
 * the QR pairing code names a secret or a message (rule N10, docs/QR_PAIRING_V1.md). It finds the statements by
 * their call names and looks at the identifiers inside them. It cannot see a secret that reaches a log through a
 * helper, a `toString` or an exception message; it guards the direct mistake of writing one into a statement.
 */
class QrLogHygieneTest {
    private val root = File(System.getProperty("bridgey.repoRoot"))
    private val main = File(root, "android/app/src/main/java/dev/bridgey/android")

    private val logCall = Regex("""(Log\.[a-z]\(|diagnostics\.record\(|println\(|Timber\.)""")
    private val forbidden = Regex(
        """\b(ps|pid|uri|secret|payload|binder|keys|sessionKey|session_key|checkCode|check_code|identityKey|privateKey|""" +
            """handOver|nonce|ephemeral|ephemeralKey|macAuth|phoneAuth|m6|raw|write|reply|message|record)\b""",
    )

    /** Every log statement of [source] (the call and its continuation lines until the parentheses close). */
    private fun statements(source: String): List<String> {
        val lines = source.lines()
        val found = mutableListOf<String>()
        for (i in lines.indices) {
            val trimmed = lines[i].trim()
            if (trimmed.startsWith("//") || trimmed.startsWith("*") || trimmed.startsWith("/*")) continue
            if (!logCall.containsMatchIn(trimmed)) continue
            var text = trimmed
            var depth = trimmed.count { it == '(' } - trimmed.count { it == ')' }
            var j = i + 1
            while (depth > 0 && j < lines.size && j < i + 8) {
                text += "\n" + lines[j].trim()
                depth += lines[j].count { it == '(' } - lines[j].count { it == ')' }
                j++
            }
            found += text
        }
        return found
    }

    /**
     * The statement without the text of its string literals: only identifiers outside literals and the expressions
     * interpolated into them (`$name`, `${...}`) remain, so the word "message" inside a literal is not data.
     */
    private fun code(s: String): String {
        val out = StringBuilder()
        var i = 0
        while (i < s.length) {
            if (s[i] != '"') { out.append(s[i++]); continue }
            i++
            while (i < s.length && s[i] != '"') {
                if (s[i] == '\\') { i += 2; continue }
                if (s[i] == '$' && i + 1 < s.length && s[i + 1] == '{') {
                    var depth = 1
                    var j = i + 2
                    while (j < s.length && depth > 0) { if (s[j] == '{') depth++ else if (s[j] == '}') depth--; j++ }
                    out.append(' ').append(code(s.substring(i + 2, j - 1))).append(' ')
                    i = j
                } else if (s[i] == '$' && i + 1 < s.length && (s[i + 1].isLetter() || s[i + 1] == '_')) {
                    var j = i + 1
                    while (j < s.length && (s[j].isLetterOrDigit() || s[j] == '_')) j++
                    out.append(' ').append(s.substring(i + 1, j)).append(' ')
                    i = j
                } else {
                    i++
                }
            }
            i++
        }
        return out.toString()
    }

    /** The forbidden identifiers in a statement; the name of `diagnostics.record` itself is not an identifier of data. */
    private fun leaks(statement: String): List<String> =
        forbidden.findAll(code(statement).replace("diagnostics.record(", "diagnostics.event(")).map { it.value }.toList()

    private fun region(file: String, start: String, end: String): String {
        val text = File(main, file).readText()
        val from = text.indexOf(start)
        assertTrue("$start not found in $file", from >= 0)
        val to = text.indexOf(end, from + start.length)
        assertTrue("$end not found after $start", to > from)
        return text.substring(from, to)
    }

    @Test
    fun theDetectorFindsASecretWrittenIntoALogStatement() {
        assertEquals(listOf("ps"), leaks("android.util.Log.i(\"Bridgey\", \"offer ps=\$ps\")").take(1))
        assertTrue(leaks("Log.w(\"Bridgey\", \"uri \${payload.uri}\")").containsAll(listOf("payload", "uri")))
        assertTrue(leaks("diagnostics.record(\"qr\", \"x\", write.name)").contains("write"))
        assertEquals(1, statements("val a = 1\nLog.i(\"t\",\n  \"x \$ps\")\nval b = 2").size)
        assertTrue(leaks("Log.i(\"t\",\n  \"x \$ps\")").contains("ps"))
        assertTrue("a comment is not a statement", statements("// Log.i(\"t\", ps)").isEmpty())
        assertTrue("words inside a literal are not data", leaks("Log.i(\"t\", \"the ps and the message\")").isEmpty())
        assertTrue("a nested literal inside an interpolation is not data", leaks("Log.i(\"t\", \"x \${if (a) \"closed\" else \"message\"}\")").isEmpty())
        assertTrue("an interpolated expression is", leaks("Log.i(\"t\", \"x \${if (a) ps else 1}\")").contains("ps"))
        assertTrue("an ordinary diagnostics event is clean", leaks("diagnostics.record(\"qr\", \"pin_written\", result.javaClass.simpleName.lowercase())").isEmpty())
    }

    @Test
    fun noLogStatementOfTheQrCodeNamesASecret() {
        val sources = listOf(
            "the coordinator's QR region" to region("PairingCoordinator.kt", "// region QR PAIRING V1 PHASE 2", "// endregion"),
        ) + main.listFiles { f -> f.name.startsWith("QrPairing") && f.name.endsWith(".kt") }!!.sortedBy { it.name }
            .map { it.name to it.readText() } + ("TrustTransactions.kt" to File(main, "TrustTransactions.kt").readText())
        val all = sources.flatMap { (name, text) -> statements(text).map { name to it } }
        val bad = all.map { (name, statement) -> Triple(name, statement, leaks(statement)) }.filter { it.third.isNotEmpty() }
        assertTrue(
            "log statements that name a secret or a message:\n" + bad.joinToString("\n") { "${it.first}: ${it.third} in ${it.second.lines().first()}" },
            bad.isEmpty(),
        )
        assertTrue("the scan must find the coordinator's QR statements (found ${all.size})", all.count { it.first == "the coordinator's QR region" } >= 4)
    }

    @Test
    fun thePureQrFilesDoNotLogAtAll() {
        // The phone's state machine, codec and screen helpers have no logging today; adding one needs a review.
        val files = main.listFiles { f -> f.name.startsWith("QrPairing") && f.name.endsWith(".kt") }!!.sortedBy { it.name }
        assertFalse(files.isEmpty())
        val withLogs = files.filter { statements(it.readText()).isNotEmpty() }.map { it.name }
        assertEquals("pure QR files with a log statement: $withLogs", emptyList<String>(), withLogs)
    }
}
