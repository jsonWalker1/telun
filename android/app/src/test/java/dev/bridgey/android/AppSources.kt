package dev.bridgey.android

import java.io.File

/**
 * The production Kotlin sources of the app, wherever they live (`android/app/src/main/java`, the domain folders and each feature's android folder).
 * The source-scan tests read files through this, so moving a file between folders does not break them. Same folders as `build.gradle.kts`.
 */
object AppSources {
    private val root = File(System.getProperty("bridgey.repoRoot"))

    private val directories: List<File> by lazy {
        val fixed = listOf("android/app/src/main/java", "app/android", "ui/android", "diagnostics/android", "context/android", "platform/android/ble") +
            listOf("identity", "trust", "presence", "connection", "messaging", "authorization").map { "core/$it/android" }
        val features = File(root, "features").listFiles().orEmpty().filter { it.isDirectory }.sortedBy { it.name }.map { "features/${it.name}/android" }
        (fixed + features).map { File(root, it) }.filter { it.isDirectory }
    }

    val files: List<File> by lazy { directories.flatMap { dir -> dir.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList() } }

    /** The one production file called [name]. */
    fun file(name: String): File = files.filter { it.name == name }.also { check(it.size == 1) { "$name: ${it.size} production files" } }.single()
}
