import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// migration/Build-Native.ps1 writes libkeep_sodium.so for device keys here.
val nativeLibraries = rootProject.projectDir.parentFile.resolve("build/device-keys/android")

dependencies {
    // The camera and decoder stay in this APK. Scanning works without a service
    // account, a downloaded Play Services module, or sending the image off device.
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
}

android {
    sourceSets["main"].jniLibs.srcDir(nativeLibraries)
    namespace = "com.sanderstek.keep_reconstruction"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // This ID owns the installed vault and must survive release upgrades.
        applicationId = "com.sanderstek.keep.flutter"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // force-version-code-ignoring-abi keeps the signed ARM64 upgrade counter stable.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val keyDir = System.getenv("KEEP_SIGNING_DIR")?.let { file(it) }
    val signingFile = keyDir?.resolve("key.properties")
    val unsignedRelease = providers.environmentVariable("KEEP_UNSIGNED_RELEASE").orNull == "1"
    signingConfigs {
        if (!unsignedRelease && keyDir != null && signingFile != null && signingFile.isFile) {
            create("keepRelease") {
                val keys = Properties().apply { signingFile.inputStream().use { load(it) } }
                storeFile = keyDir.resolve("keep-release.keystore")
                storePassword = keys.getProperty("storePassword")
                keyAlias = keys.getProperty("keyAlias")
                keyPassword = keys.getProperty("keyPassword")
            }
        }
    }
    buildTypes {
        // Field rehearsals use a separate application sandbox and keystore namespace.
        debug { applicationIdSuffix = ".lab" }
        release {
            signingConfig = signingConfigs.findByName("keepRelease")
            if (!unsignedRelease && signingConfig == null && gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }) {
                error("Set KEEP_SIGNING_DIR to the release keystore directory.")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
