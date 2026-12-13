package dev.bridgey.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * A pin never changes over the network (security milestone N1-N3). Since TLS step 5 the transport-side checks are tls.auth's
 * (TlsConnectionRegistry tests); these are the identity and message invariants that remain. Mirror of the Mac's tests.
 */
class IdentityTrustTest {
    @Test
    fun olderHandshakeFieldsAreNotPartOfTheProtocol() {
        val decoded = Message.decode("""{"kind":"heartbeat.ping","sessionId":"s","paired":true,"reverify":true}""")
        assertEquals("heartbeat.ping", decoded.kind)
        assertFalse(decoded.encode().contains("reverify"))
        assertFalse(decoded.encode().contains("paired"))
    }

    @Test
    fun aLostIdentityIsNeverRecreatedSilently() {
        assertEquals(IdentityStart.LOAD, IdentityLifecycle.start(keyPresent = true, hadIdentity = true))
        assertEquals(IdentityStart.LOAD, IdentityLifecycle.start(keyPresent = true, hadIdentity = false))
        assertEquals("first install", IdentityStart.CREATE, IdentityLifecycle.start(keyPresent = false, hadIdentity = false))
        assertEquals("key lost: recovery, not a new key", IdentityStart.LOST, IdentityLifecycle.start(keyPresent = false, hadIdentity = true))
    }
}
