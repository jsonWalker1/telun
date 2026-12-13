import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

val releaseStoreFile = System.getenv("BRIDGEY_ANDROID_KEYSTORE")
val releaseStorePassword = System.getenv("BRIDGEY_ANDROID_STORE_PASSWORD")
val releaseKeyAlias = System.getenv("BRIDGEY_ANDROID_KEY_ALIAS")
val releaseKeyPassword = System.getenv("BRIDGEY_ANDROID_KEY_PASSWORD")

// DOMAIN SOURCE TREE (see ARCHITECTURE.md): feature code lives in <repo>/features/<feature>/android
// and its JVM unit tests in <repo>/features/<feature>/tests/android. This module stays the Android
// build shell (manifest, resources, build configuration) and compiles those directories as well.
val repositoryRoot: File = rootDir.parentFile

/** TELUN VERSIONING (docs/releasing.md): versionName/versionCode come from <repo>/version.properties. */
val telunVersion = Properties().apply { repositoryRoot.resolve("version.properties").inputStream().use(::load) }
/** Debug builds name their commit as SemVer build metadata (0.7.0-rc.1+g24d66ae): which build a phone runs. */
val gitShortSha: String = providers.exec {
    commandLine("git", "-C", repositoryRoot.path, "rev-parse", "--short", "HEAD")
    isIgnoreExitValue = true
}.standardOutput.asText.get().trim().ifEmpty { "nogit" }
/** Feature domains that have moved into features/<name>/ (keep in sync with the root Package.swift). */
val features = listOf("calls", "clipboard", "files", "find", "handoff", "media", "notifications", "phone-apps", "photos", "ping", "screen-share", "telemetry")
fun featureDirectories(subdirectory: String): List<File> =
    features.map { repositoryRoot.resolve("features/$it/$subdirectory") }.filter { it.isDirectory }
/** Non-feature domains with Android code in <domain>/android and <domain>/tests/android (keep in sync with Package.swift). */
val domains = listOf("context", "diagnostics")
fun domainDirectories(subdirectory: String): List<File> =
    domains.map { repositoryRoot.resolve("$it/$subdirectory") }.filter { it.isDirectory }
/** Experiments compiled into DEBUG builds only, never into a release (see experiments/README.md). */
val debugExperiments = listOf("ble-transport-poc")
fun experimentDirectories(subdirectory: String): List<File> =
    debugExperiments.map { repositoryRoot.resolve("experiments/$it/$subdirectory") }.filter { it.isDirectory }

android {
    namespace = "dev.bridgey.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.bridgey.android"
        minSdk = 31
        targetSdk = 36
        versionCode = telunVersion.getProperty("VERSION_CODE").toInt()
        versionName = telunVersion.getProperty("VERSION_NAME")
    }

    signingConfigs {
        if (releaseStoreFile != null && releaseStorePassword != null && releaseKeyAlias != null && releaseKeyPassword != null) {
            create("release") {
                storeFile = file(releaseStoreFile)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }
    buildTypes {
        debug {
            versionNameSuffix = "+g$gitShortSha"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release")
        }
    }

    // BRIDGEY SMB POC: jfileserver's transitive deps (JNA, bouncycastle, guava) duplicate a few
    // META-INF license/notice files. DELETE this block alongside the POC.
    packaging {
        resources {
            excludes += setOf("META-INF/AL2.0", "META-INF/LGPL2.1", "META-INF/DEPENDENCIES", "META-INF/LICENSE.md", "META-INF/NOTICE.md")
        }
    }

    sourceSets {
        getByName("main").kotlin.directories.addAll((featureDirectories("android") + domainDirectories("android")).map { it.path })
        getByName("test").kotlin.directories.addAll((featureDirectories("tests/android") + domainDirectories("tests/android")).map { it.path })
        getByName("debug").kotlin.directories.addAll(experimentDirectories("android").map { it.path })
        getByName("testDebug").kotlin.directories.addAll(experimentDirectories("tests/android").map { it.path })
    }

    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":core:discovery"))
    // TLS transport (phase-c-plan.md). Nothing calls it yet. The release floor is Android 12 (API 31) for the app and every module.
    implementation(project(":core:tls-auth")) // C2.1: the TLS auth ports implemented by TlsAdapters.kt
    implementation(project(":core:tls-transport"))
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.compose.material3:material3:1.3.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    // QR Pairing v1 (docs/QR_PAIRING_V1.md §10.1, §10.2; owner decision 2026-11-08): the in-app scanner.
    // ZXing Java core only (no zxing-android-embedded, no ML Kit); CameraX for the preview and frames.
    implementation("androidx.camera:camera-camera2:1.4.1")
    implementation("androidx.camera:camera-lifecycle:1.4.1")
    implementation("androidx.camera:camera-view:1.4.1")
    implementation("com.google.zxing:core:3.5.3")
    // BRIDGEY SMB POC (feasibility spike only - see SmbPocServer.kt/SmbPocActivity.kt/SmbPocService.kt).
    // DELETE this whole block, the JitPack repo in settings.gradle.kts, and the three Smb*.kt files
    // to fully remove the POC. org.filesys/jfileserver's only Android-friendly build is this fork.
    implementation("com.github.buttercookie42:jfileserver:ff550a7") {
        exclude(group = "com.hazelcast", module = "hazelcast")
        exclude(group = "org.bouncycastle", module = "bcprov-jdk15on")
    }
    implementation("org.bouncycastle:bcprov-jdk15to18:1.79")
    implementation("org.slf4j:slf4j-nop:2.0.16")
    implementation("com.google.guava:guava:33.4.0-android")
    implementation("org.apache.commons:commons-lang3:3.17.0")
    testImplementation("junit:junit:4.13.2")
    // Real org.json implementation for local JVM unit tests - the bundled android.jar stub throws
    // "not mocked" for JSONObject.put/opt* outside instrumented/Robolectric tests.
    testImplementation("org.json:json:20231013")
}

// C2.7 (K12): the test-only TLS entry points are annotated @TestOnlyTlsApi (a RequiresOptIn at ERROR level). Only the UNIT-TEST compilations opt in, so a production source that
// calls one does not compile.
tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
    if (name.contains("UnitTest", ignoreCase = true)) compilerOptions.optIn.add("dev.bridgey.android.TestOnlyTlsApi")
}

tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
    systemProperty("bridgey.repoRoot", rootProject.projectDir.parentFile.absolutePath)
}
