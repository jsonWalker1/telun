package dev.bridgey.android

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A source scan, not a behaviour test: the coordinator is not unit-testable, and nothing else would notice if
 * the Durable Forget call lost the trust lock (the TrustTransactions tests use a helper, not the coordinator).
 * The one production call of [DeviceForget.forget] must stay inside `trust.underLock`, the lock that serialises
 * it with the QR pin write and the completion guard.
 */
class ForgetLockWiringTest {
    private val root = File(System.getProperty("bridgey.repoRoot"))
    private val coordinator = File(root, "android/app/src/main/java/dev/bridgey/android/PairingCoordinator.kt").readText()

    @Test
    fun theOneDurableForgetCallRunsUnderTheTrustLock() {
        val calls = Regex("""deviceForget\.forget\(""").findAll(coordinator).count()
        assertEquals("exactly one production call of DeviceForget.forget", 1, calls)
        assertTrue(
            "the call must stay inside trust.underLock { }",
            Regex("""trust\.underLock\s*\{\s*deviceForget\.forget\(""").containsMatchIn(coordinator),
        )
    }

    @Test
    fun noOtherPinWriterBypassesTheTrustTransactions() {
        // replacePin and remember are called from TrustTransactions only (both under its lock).
        val main = File(root, "android/app/src/main/java/dev/bridgey/android")
        val offenders = main.walkTopDown().filter { it.extension == "kt" && it.name != "TrustTransactions.kt" && it.name != "DeviceCore.kt" }
            .filter { Regex("""\.(replacePin|remember)\(""").containsMatchIn(it.readText()) }
            .map { it.name }.toList()
        assertTrue("pin writers outside TrustTransactions: $offenders", offenders.isEmpty())
    }
}
