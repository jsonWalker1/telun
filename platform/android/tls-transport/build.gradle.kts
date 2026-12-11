// TLS adapters and throw-away leaf identities for Android (docs/architecture/security/tls13/interfaces.md section 15).
// minSdk 31: the TLS exporter API (android.net.ssl.SSLSockets.exportKeyingMaterial) starts at API 31. The release floor is Android 12 (API 31) for the app and every module
// (platform decision of 2026-12-11), so no availability gate and no manifest override are needed on Android.
plugins {
    id("com.android.library")
}

android {
    namespace = "dev.bridgey.core.tlstransport"
    compileSdk = 36

    defaultConfig {
        minSdk = 31
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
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

// DEVICE TEST ONLY: the production identity class (android/app/.../IdentityKey.kt, self-contained: Android SDK and the standard library) is compiled into the
// instrumented test APK as it is, without a dependency on the app module. It then runs against the real Android Keystore of the TEST application
// (dev.bridgey.core.tlstransport.test), whose Keystore namespace is isolated from Telun's by the Android UID: the installed Telun, its identity and its data are never touched.
val identityUnderTest = layout.buildDirectory.dir("generated/identity-under-test")
val copyIdentityUnderTest by tasks.registering(Copy::class) {
    from(rootDir.resolve("app/src/main/java/dev/bridgey/android/IdentityKey.kt"))
    into(identityUnderTest.map { it.dir("dev/bridgey/android") })
}
androidComponents {
    onVariants { variant -> variant.androidTest?.sources?.kotlin?.addStaticSourceDirectory(identityUnderTest.get().asFile.path) }
}
tasks.configureEach { if (name.contains("AndroidTest") && name != "copyIdentityUnderTest") dependsOn(copyIdentityUnderTest) }

dependencies {
    implementation(project(":core:tls-auth"))
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
}
