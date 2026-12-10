plugins {
    id("com.android.application")
}

android {
    namespace = "dev.bridgey.tlsspike"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.bridgey.tlsspike"
        minSdk = 31 // android.net.ssl.SSLSockets.exportKeyingMaterial is API 31
        targetSdk = 36
        versionCode = 1
        versionName = "0.0.1-spike"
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
