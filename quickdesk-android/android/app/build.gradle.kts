import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: android/key.properties (ignored by git) names the QuickDesk release keystore, which lives
// outside the repo. The install_app tool only accepts QuickDesk APKs signed with that key
// (ApkPolicy.QUICKDESK_CERT), so a build without it is signed with the debug key and a warning is printed.
val releaseKey: Properties? = rootProject.file("key.properties").takeIf { it.exists() }?.let { f ->
    Properties().apply { f.inputStream().use { load(it) } }
}

// The Google Play app only gives support: `flutter build appbundle --release --dart-define=SUPPORT_ONLY=true`.
// Then src/play replaces the Kotlin code and the manifest of src/main, so the accessibility service, screen capture,
// AI tools and updates are not in the app at all. See docs/android-play-release.md.
val supportOnly = (findProperty("dart-defines") as String?).orEmpty().split(",").filter { it.isNotEmpty() }
    .any { String(Base64.getDecoder().decode(it)) == "SUPPORT_ONLY=true" }

android {
    namespace = "com.quickcoder.quickdesk_android"
    // 部分插件（flutter_plugin_android_lifecycle 等）要求 compileSdk >= 36
    compileSdk = maxOf(36, flutter.compileSdkVersion)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // 被控端用到 GestureDescription（API 24）、MotionEvent 注入与 Shizuku。
    buildFeatures {
        aidl = !supportOnly
    }

    if (supportOnly) {
        sourceSets.getByName("main") {
            manifest.srcFile("src/play/AndroidManifest.xml")
            // src/main/java holds only the plugin list Flutter writes.
            java.setSrcDirs(listOf("src/main/java"))
        }
    }

    defaultConfig {
        applicationId = if (supportOnly) "com.dialpos.support" else "com.quickcoder.quickdesk_android"
        // 被控输入（无障碍手势 / Shizuku 注入）要求 API 24+
        minSdk = maxOf(24, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseKey != null) {
            create("release") {
                storeFile = file(releaseKey.getProperty("storeFile"))
                storePassword = releaseKey.getProperty("storePassword")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (releaseKey != null) {
                signingConfigs.getByName("release")
            } else {
                logger.warn("QuickDesk: no android/key.properties - release APK is signed with the DEBUG key")
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
    // Kotlin keeps its own list of source folders.
    if (supportOnly) sourceSets.named("main") { kotlin.setSrcDirs(listOf("src/play/kotlin")) }
}

dependencies {
    // Shizuku 增强档：通过 shell(adb) 权限的 UserService 注入真实输入事件
    if (!supportOnly) {
        val shizukuVersion = "13.1.5"
        implementation("dev.rikka.shizuku:api:$shizukuVersion")
        implementation("dev.rikka.shizuku:provider:$shizukuVersion")
    }

    // 仅编译期依赖 org.webrtc（PeerConnectionFactory.initializeFieldTrials）。
    // 运行时使用 flutter_webrtc 插件自带的 libwebrtc，compileOnly 避免打进
    // 第二份或与插件版本产生冲突；该 API 多年稳定，跨版本二进制兼容。
    compileOnly("io.github.webrtc-sdk:android:144.7559.09")

    // JVM unit tests of the skill logic (android.jar's org.json is a stub off-device).
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}

