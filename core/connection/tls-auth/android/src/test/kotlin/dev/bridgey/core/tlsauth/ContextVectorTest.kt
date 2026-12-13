package dev.bridgey.core.tlsauth

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The shared vectors (docs/architecture/security/tls13/vectors/tls-auth-v3.json) are read from the repository, never copied. */
class ContextVectorTest {
    @Suppress("UNCHECKED_CAST")
    private fun document() = Json.parse(repositoryFile("docs/architecture/security/tls13/vectors/tls-auth-v3.json").readText()) as Map<String, Any?>

    @Suppress("UNCHECKED_CAST")
    @Test fun everyVectorRebuildsTheExactContextAndVerifiesAsExpected() {
        val doc = document()
        assertEquals(3L, doc["version"])
        val inputs = doc["inputs"] as Map<String, String>
        var checked = 0
        for (group in listOf("positive", "negative")) for (c in doc[group] as List<Map<String, Any?>>) {
            val name = c["name"] as String
            val signer = c["signer_role"] as String
            val checkedRole = (c["checked_role"] as? String) ?: signer
            val o = ((c["overrides"] as? Map<String, String>) ?: emptyMap()).toMutableMap()
            val version = (o.remove("version") ?: "1").toInt()
            val purpose = (o.remove("purpose") ?: "1").toInt()
            val dialerId = o.remove("dialer_id") ?: inputs["dialer_id"]!!
            val acceptorId = o.remove("acceptor_id") ?: inputs["acceptor_id"]!!
            fun pick(key: String, input: String) = (o[key] ?: inputs[input]!!).unhex()
            val ctx = TlsAuthContext.bytes(Role.valueOf(checkedRole.uppercase()), version, purpose, dialerId, acceptorId, pick("leaf_d", "leaf_dialer_pub_hex"),
                pick("leaf_a", "leaf_acceptor_pub_hex"), pick("ik_d", "ik_dialer_pub_hex"), pick("ik_a", "ik_acceptor_pub_hex"), pick("exporter", "exporter_hex"))
            assertArrayEquals("context bytes differ for $name", (c["ctx_hex"] as String).unhex(), ctx)
            val signerKey = if (signer == "acceptor") inputs["ik_acceptor_pub_hex"]!! else inputs["ik_dialer_pub_hex"]!!
            val valid = P256Verifier.verify(signerKey.unhex(), ctx, (c["signature_hex"] as String).unhex())
            assertEquals("signature verdict differs for $name", c["expected_valid"] as Boolean, valid)
            checked++
        }
        assertEquals("the vector file is expected to hold 2 positive and 20 negative cases", 22, checked)
    }

    @Suppress("UNCHECKED_CAST")
    @Test fun vectorFramesDecodeToTheDocumentedMessagesAndEncodingMatches() {
        val doc = document()
        val frames = doc["frames"] as Map<String, String>
        val inputs = doc["inputs"] as Map<String, String>
        val cap = 1024
        var buffer = frames["hello_hex"]!!.unhex()
        val result = TlsAuthCodec.decode(buffer, cap)!!
        assertEquals(TlsAuthFrame.Hello(1, inputs["dialer_id"]!!, inputs["acceptor_id"]!!), result.frame)
        assertEquals(0, result.rest.size)
        assertArrayEquals(frames["hello_hex"]!!.unhex(), TlsAuthCodec.encode(TlsAuthFrame.Hello(1, inputs["dialer_id"]!!, inputs["acceptor_id"]!!)))
        assertEquals(TlsAuthFrame.Ok, TlsAuthCodec.decode(frames["ok_hex"]!!.unhex(), cap)!!.frame)
        assertArrayEquals(frames["ok_hex"]!!.unhex(), TlsAuthCodec.encode(TlsAuthFrame.Ok))
        assertTrue(TlsAuthCodec.decode(frames["auth_acceptor_hex"]!!.unhex(), cap)!!.frame is TlsAuthFrame.AuthAcceptor)
        assertTrue(TlsAuthCodec.decode(frames["auth_dialer_hex"]!!.unhex(), cap)!!.frame is TlsAuthFrame.AuthDialer)
    }
}
