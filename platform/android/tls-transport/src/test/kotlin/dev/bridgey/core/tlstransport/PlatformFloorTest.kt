package dev.bridgey.core.tlstransport

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Android release floor (platform decision of 2026-12-11): Android 12 / API 31 for the app and every shipped module, with no manifest override. Static checks of the build files. */
class PlatformFloorTest {
    private fun minSdk(path: String): Int? = Regex("""minSdk\s*=\s*(\d+)""").find(repositoryFile(path).readText())?.groupValues?.get(1)?.toInt()

    @Test fun theAppAndEveryShippedAndroidModuleHaveMinSdk31() {
        for (path in listOf("android/app/build.gradle.kts", "platform/android/discovery/build.gradle.kts", "core/connection/tls-auth/android/build.gradle.kts", "platform/android/tls-transport/build.gradle.kts"))
            assertEquals("minSdk of $path", 31, minSdk(path))
    }

    @Test fun theAppManifestHasNoMinSdkOverrideAndNoUsesSdkElement() {
        val manifest = repositoryFile("android/app/src/main/AndroidManifest.xml").readText()
        assertFalse("tools:overrideLibrary is not needed at a common floor", manifest.contains("overrideLibrary"))
        assertFalse(manifest.contains("<uses-sdk"))
    }

    @Test fun noGateOrApi31AnnotationRemainsInTheTlsModule() {
        val dir = repositoryFile("platform/android/tls-transport/src/main/kotlin/dev/bridgey/core/tlstransport")
        for (file in dir.listFiles { f -> f.extension == "kt" }!!) {
            val text = file.readText()
            assertFalse("${file.name} must not carry @RequiresApi", text.contains("@RequiresApi"))
            assertFalse("${file.name} must not read the SDK level", text.contains("SDK_INT"))
        }
        assertTrue(!dir.resolve("TlsTransportGate.kt").exists())
    }
}
