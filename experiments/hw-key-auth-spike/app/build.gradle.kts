plugins {
    id("com.android.application")
}

android {
    namespace = "dev.bridgey.keyspike"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.bridgey.keyspike"
        minSdk = 30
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
