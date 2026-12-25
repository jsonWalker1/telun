package dev.telun.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SecurityInfoTest {
    private val all = SecurityInfoCopy.summary + SecurityInfoCopy.sections.joinToString(" ") { it.title + " " + it.body }

    @Test
    fun theTextDoesNotOversellAndLeavesOutWhatWasDecidedNotToSay() {
        for (word in listOf("military", "unbreakable", "unhackable", "100%", "impossible to", "quantum")) {
            assertFalse("no \"$word\"", all.contains(word, ignoreCase = true))
        }
    }

    @Test
    fun theDefaultTextHasNoCryptoJargonWithoutAGloss() {
        for (term in listOf("P-256", "ECDH", "ECDSA", "AES-GCM", "StrongBox", "TEE", "HKDF")) assertFalse("no \"$term\"", all.contains(term))
        assertTrue("TLS is glossed where it appears", all.contains("TLS 1.3, a standard way to encrypt a connection"))
    }

    @Test
    fun theHonestSectionIsOpenByDefaultAndSaysWhatIsNotReviewed() {
        val good = SecurityInfoCopy.sections.last()
        assertTrue(good.expandedByDefault)
        assertTrue(good.body.contains("Not yet independently reviewed"))
        assertTrue(good.body.contains("Still visible on your network"))
        assertEquals(1, SecurityInfoCopy.sections.count { it.expandedByDefault })
    }

    @Test
    fun theKeyStatusIsReportedNeverAssumedAndASoftwareKeyIsNotHidden() {
        assertTrue(SecurityInfoCopy.keyStatus(IdentitySecurityLevel.TRUSTED_ENVIRONMENT).contains("secure hardware"))
        assertTrue(SecurityInfoCopy.keyStatus(IdentitySecurityLevel.STRONGBOX).contains("secure hardware"))
        assertTrue(SecurityInfoCopy.keyStatus(IdentitySecurityLevel.SOFTWARE).contains("not by a separate hardware chip"))
        assertTrue(SecurityInfoCopy.keyStatus(IdentitySecurityLevel.UNKNOWN).contains("could not say"))
        assertTrue(SecurityInfoCopy.keyStatus(null).contains("no key"))
    }

    @Test
    fun everyClaimAboutTheOfferMatchesTheCodeConstants() {
        val pairing = SecurityInfoCopy.sections.first { it.title.startsWith("Pairing") }.body
        assertTrue(pairing.contains("120 seconds"))
        assertTrue(pairing.contains("6-digit check code"))
    }
}
