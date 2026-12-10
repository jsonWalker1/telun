// TLS authentication core (docs/architecture/security/tls13/interfaces.md): a separate Gradle module so that the app can use only its public
// surface. Nothing depends on it yet. Pure Kotlin with no Android API; kept as an Android library to follow the existing :core:discovery pattern.
plugins {
    id("com.android.library")
}

android {
    namespace = "dev.bridgey.core.tlsauth"
    compileSdk = 36

    defaultConfig { minSdk = 26 }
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
    testImplementation("junit:junit:4.13.2")
}
