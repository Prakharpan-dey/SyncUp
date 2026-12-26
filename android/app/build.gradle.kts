import java.util.Properties
import java.io.FileInputStream
import java.util.Base64

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing credentials live in android/key.properties, which is
// gitignored. When absent (CI without secrets, fresh clone), release builds fall
// back to debug signing so `flutter run --release` still works locally — but
// such a build is NOT uploadable to Play.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "app.syncup.mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // Permanent once published — Play ties the listing to this ID forever.
        applicationId = "app.syncup.mobile"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        multiDexEnabled = true
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = keystoreProperties["storeFile"]?.let { file(it) }
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                logger.warn(
                    "WARNING: android/key.properties not found — signing release with DEBUG keys. " +
                    "This build cannot be uploaded to Google Play."
                )
                signingConfigs.getByName("debug")
            }
        }
    }
}

// A release has to be told where the server is. Without it the app falls back to
// an address that only exists on a developer's emulator, and the build used to
// succeed all the same: installed on a phone, nothing in it could connect.
//
// Flutter passes each --dart-define base64-encoded in the `dart-defines` property.
val apiBaseUrl = (project.findProperty("dart-defines") as String?)
    .orEmpty()
    .split(",")
    .filter { it.isNotBlank() }
    .map { String(Base64.getDecoder().decode(it)) }
    .firstOrNull { it.startsWith("API_BASE_URL=") }
    ?.substringAfter("=")
    .orEmpty()

gradle.taskGraph.whenReady {
    val isRelease = allTasks.any {
        it.project == project && it.name in setOf("assembleRelease", "bundleRelease")
    }
    if (isRelease && !apiBaseUrl.startsWith("https://")) {
        throw GradleException(
            "A release build needs the server's address, starting with https://. " +
                (if (apiBaseUrl.isEmpty()) "None was given." else "Got \"$apiBaseUrl\".") +
                " Add: --dart-define=API_BASE_URL=https://api.zeusdotdev.app"
        )
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
