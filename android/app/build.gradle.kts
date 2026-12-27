import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

val releaseStoreFile = System.getenv("TELUN_ANDROID_KEYSTORE")
val releaseStorePassword = System.getenv("TELUN_ANDROID_STORE_PASSWORD")
val releaseKeyAlias = System.getenv("TELUN_ANDROID_KEY_ALIAS")
val releaseKeyPassword = System.getenv("TELUN_ANDROID_KEY_PASSWORD")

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
val features = listOf("calls", "clipboard", "files", "find", "handoff", "kvm", "media", "notifications", "phone-apps", "photos", "ping", "quick-actions", "screen-share", "telemetry")
fun featureDirectories(subdirectory: String): List<File> =
    features.map { repositoryRoot.resolve("features/$it/$subdirectory") }.filter { it.isDirectory }
/** Non-feature domains with Android code in <domain>/android and <domain>/tests/android (keep in sync with Package.swift). */
val domains = listOf(
    "context", "diagnostics", "app", "ui",
    "core/identity", "core/trust", "core/presence", "core/connection", "core/messaging", "core/authorization",
)
/** Platform adapters that live in platform/android/<adapter> (the others there are their own Gradle modules). */
val platformAdapters = listOf("platform/android/ble")
fun domainDirectories(subdirectory: String): List<File> =
    domains.map { repositoryRoot.resolve("$it/$subdirectory") }.filter { it.isDirectory }

android {
    namespace = "dev.telun.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.telun.android"
        minSdk = 31
        targetSdk = 36
        versionCode = telunVersion.getProperty("VERSION_CODE").toInt()
        versionName = telunVersion.getProperty("VERSION_NAME")
        // Diagnostics header: which commit a report comes from (a release versionName does not name it).
        buildConfigField("String", "GIT_SHA", "\"$gitShortSha\"")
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
            // REL-29: Labs (KVM, screen share) exist in test builds only; the manifest parts are in src/debug.
            buildConfigField("boolean", "LABS", "true")
        }
        release {
            buildConfigField("boolean", "LABS", "false")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release")
        }
    }

    sourceSets {
        getByName("main").kotlin.directories.addAll((featureDirectories("android") + domainDirectories("android") + platformAdapters.map { repositoryRoot.resolve(it) }).map { it.path })
        getByName("test").kotlin.directories.addAll((featureDirectories("tests/android") + domainDirectories("tests/android")).map { it.path })
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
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
    testImplementation("junit:junit:4.13.2")
    // Real org.json implementation for local JVM unit tests - the bundled android.jar stub throws
    // "not mocked" for JSONObject.put/opt* outside instrumented/Robolectric tests.
    testImplementation("org.json:json:20231013")
}

// C2.7 (K12): the test-only TLS entry points are annotated @TestOnlyTlsApi (a RequiresOptIn at ERROR level). Only the UNIT-TEST compilations opt in, so a production source that
// calls one does not compile.
tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
    if (name.contains("UnitTest", ignoreCase = true)) compilerOptions.optIn.add("dev.telun.android.TestOnlyTlsApi")
}

tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
    systemProperty("telun.repoRoot", rootProject.projectDir.parentFile.absolutePath)
}
