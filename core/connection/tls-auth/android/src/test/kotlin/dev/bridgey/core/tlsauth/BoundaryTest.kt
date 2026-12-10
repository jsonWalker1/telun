package dev.bridgey.core.tlsauth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The authentication boundary on the Kotlin side. Visibility facts: SecureChannel is a sealed interface, so another MODULE cannot implement it;
 * its implementation is private to Authenticator.kt. Inside this module another file could still implement a sealed interface of the same package,
 * so the rule is also enforced by these source scans (and by review). A failing-compile check across modules is NOT done on this platform.
 */
class BoundaryTest {
    private val sources: List<File> get() = repositoryFile("core/connection/tls-auth/android/src/main/kotlin/dev/bridgey/core/tlsauth").listFiles { f -> f.extension == "kt" }!!.toList()

    @Test fun onlyTheAuthenticatorFileImplementsOrConstructsASecureChannel() {
        assertTrue(sources.isNotEmpty())
        for (file in sources) {
            val text = file.readText()
            if (file.name == "Authenticator.kt") {
                assertTrue(text.contains("sealed interface SecureChannel")); assertTrue(text.contains("private class AuthenticatedChannel"))
                assertEquals("exactly one construction site", 1, Regex("AuthenticatedChannel\\(").findAll(text).count { !text.substring(maxOf(0, it.range.first - 20), it.range.first).contains("class ") })
            } else {
                assertFalse("${file.name} must not implement SecureChannel", Regex(":\\s*SecureChannel\\b").containsMatchIn(text))
                assertFalse("${file.name} must not construct an authenticated channel", text.contains("AuthenticatedChannel("))
            }
        }
    }

    @Test fun theRouterHasExactlyOneConstructorAndItTakesASecureChannel() {
        val text = File(sources.first { it.name == "Authenticator.kt" }.path).readText()
        val router = text.substringAfter("class ApplicationRouter").substringBefore("\n}\n")
        assertTrue(router.startsWith("(channel: SecureChannel)") || router.startsWith("(private val channel: SecureChannel)"))
        assertFalse("no secondary constructor", router.contains("constructor("))
    }

    @Test fun theCoreIsSansIoAndKeepsNothingOnDisk() {
        for (file in sources) {
            val text = file.readText()
            for (forbidden in listOf("import java.net", "import javax.net", "import android.", "java.io.File", "SharedPreferences", "KeyStore", "FileOutputStream")) assertFalse("${file.name}: $forbidden", text.contains(forbidden))
        }
    }

    @Test fun publicSurfaceDoesNotExposeTheMachinesTheCodecOrTheContext() {
        for (name in listOf("AcceptorMachine", "DialerMachine", "TlsAuthCodec", "TlsAuthContext", "P256Verifier")) {
            val declaration = sources.map { it.readText() }.flatMap { Regex("(?m)^(\\w+ )*(class|object) $name\\b").findAll(it).map { m -> m.value }.toList() }
            assertTrue("$name must be declared", declaration.isNotEmpty()); assertTrue("$name must be internal: $declaration", declaration.all { it.startsWith("internal ") })
        }
    }
}
