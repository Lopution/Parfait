import java.io.File
import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android Gradle Plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "io.github.lopution.parfait"
    // Flutter 3.47.7 defaults compileSdkVersion to 36; 37 is required by
    // androidx.core 1.19 and flutter_secure_storage 11. Revisit when flutter.compileSdkVersion reaches 37.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    flavorDimensions += "distribution"

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    val devDartDefineRequested = (project.findProperty("dart-defines") as String?)
        ?.split(",")
        ?.any { raw ->
            runCatching {
                String(Base64.getDecoder().decode(raw))
            }.getOrNull() == "PARFAIT_DEV_APP_ID=true"
        } == true
    val devTargetRequested = (project.findProperty("target") as String?)
        ?.trim()
        ?.replace('\\', '/')
        ?.let { normalized ->
            normalized == "lib/main_dev.dart" || normalized.endsWith("/main_dev.dart")
        } == true
    val devAppIdRequested =
        project.findProperty("parfaitDevAppId")?.toString()?.toBoolean() == true ||
            devDartDefineRequested ||
            devTargetRequested

    defaultConfig {
        applicationId = "io.github.lopution.parfait"
        // minSdk = 29 (Android 10): MediaStoreChannel throws on <29 so the
        // download feature never worked there; exposing Android 7-9 devices
        // to an app whose downloads always fail is worse than excluding
        // them. API 29 is in the acceptance matrix (R4).
        minSdk = 29
        // Ahead of Flutter's default (36): Android 17 behaviour, notably the
        // local network permission (LocalNetworkChannel). Return to
        // flutter.targetSdkVersion once Flutter's default reaches 37.
        targetSdk = 37
        // Split APK versionCodes use Flutter ABI_VERSION offsets
        // (io.flutter.FlutterPluginConstants):
        //   armeabi-v7a ABI_VERSION=1 → 1000+n
        //   arm64-v8a   ABI_VERSION=2 → 2000+n
        // x86_64 (ABI_VERSION=4) is not built. Do not pass
        // -Pforce-version-code-ignoring-abi: F-Droid multi-APK same-version
        // releases require distinct versionCodes, and the updater compares
        // versionCode % 1000.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // The app only ships zh/en/ja/ru strings; drop androidx/plugin
        // resources for every other locale.
        resourceConfigurations += setOf("en", "ja", "ru", "zh-rCN", "zh-rTW")
    }

    // Resolve release signing material once, but defer the missing-material
    // error until the GitHub release variant is requested. F-Droid's release
    // artifact is intentionally store-managed and must remain buildable
    // without the project's private keystore.
    // Local developers may keep the generated release material in the
    // documented out-of-repository directory. CI properties always win, so
    // this fallback never changes the GitHub Actions secret contract.
    val localReleaseDir = File(System.getProperty("user.home"), ".pixivfunc-release")
    fun localSecret(name: String): String? = runCatching {
        localReleaseDir.resolve(name).takeIf { it.isFile }?.readText()?.trim()
    }.getOrNull()?.takeIf { it.isNotEmpty() }
    val releaseKeystorePath = providers.gradleProperty("PIXIV_RELEASE_KEYSTORE").orNull
        ?: localReleaseDir.resolve("pixivfunc-release.jks")
            .takeIf { it.isFile }?.path
    val releaseStorePassword =
        providers.gradleProperty("PIXIV_RELEASE_KEYSTORE_PASSWORD").orNull
            ?: localSecret(".keystore-password")
    val releaseKeyAlias = providers.gradleProperty("PIXIV_RELEASE_KEY_ALIAS").orNull
        ?: "pixivfunc"
    val releaseKeyPassword = providers.gradleProperty("PIXIV_RELEASE_KEY_PASSWORD").orNull
        ?: localSecret(".key-password")
    val hasOfficialReleaseMaterial = releaseKeystorePath != null &&
        releaseStorePassword != null &&
        releaseKeyAlias != null &&
        releaseKeyPassword != null &&
        releaseKeystorePath.isNotEmpty() &&
        releaseStorePassword.isNotEmpty() &&
        releaseKeyAlias.isNotEmpty() &&
        releaseKeyPassword.isNotEmpty()
    val allowDebugReleaseSigning = providers.gradleProperty(
        "PIXIV_ALLOW_DEBUG_RELEASE_SIGNING",
    ).orNull?.equals("true", ignoreCase = true) == true
    val pixivReleaseSigningConfig = if (hasOfficialReleaseMaterial) {
        signingConfigs.create("pixivRelease").apply {
            storeFile = file(releaseKeystorePath!!)
            storePassword = releaseStorePassword
            keyAlias = releaseKeyAlias!!
            keyPassword = releaseKeyPassword
        }
    } else {
        null
    }

    productFlavors {
        create("github") {
            dimension = "distribution"
            buildConfigField("boolean", "UPDATE_SELF_UPDATER_ENABLED", "true")
            val publicKey = providers.gradleProperty("PIXIV_UPDATE_PUBLIC_KEY_DER_B64")
                .orNull
                ?: localSecret("update-signing-key.pub.b64")
                ?.trim()
                ?.replace("\\", "\\\\")
                ?.replace("\"", "\\\"")
                ?: ""
            buildConfigField("String", "UPDATE_PUBLIC_KEY_DER_B64", "\"$publicKey\"")

            // Only the distributable GitHub variant consumes the project's
            // release keystore. A local debug flag is explicitly non-
            // publishable and is useful for compile/package smoke tests.
            if (pixivReleaseSigningConfig != null) {
                signingConfig = pixivReleaseSigningConfig
                buildConfigField("boolean", "RELEASE_SIGNED_OFFICIALLY", "true")
                println("release signing: official keystore (${releaseKeyAlias})")
            } else if (allowDebugReleaseSigning) {
                signingConfig = signingConfigs.getByName("debug")
                buildConfigField("boolean", "RELEASE_SIGNED_OFFICIALLY", "false")
                println(
                    "!!! RELEASE SIGNING: DEBUG KEYS (explicitly allowed via " +
                        "PIXIV_ALLOW_DEBUG_RELEASE_SIGNING=true) — this build is NOT " +
                        "publishable and cannot be overwritten-installed over an " +
                        "officially signed release.",
                )
            } else {
                // The task-level check below emits the actionable error only when
                // the githubRelease variant is actually requested.
                buildConfigField("boolean", "RELEASE_SIGNED_OFFICIALLY", "false")
            }
        }
        create("fdroid") {
            dimension = "distribution"
            buildConfigField("boolean", "UPDATE_SELF_UPDATER_ENABLED", "false")
            buildConfigField("String", "UPDATE_PUBLIC_KEY_DER_B64", "\"\"")
            buildConfigField("boolean", "RELEASE_SIGNED_OFFICIALLY", "false")
        }
    }

    buildTypes {
        configureEach {
            if (devAppIdRequested) {
                applicationIdSuffix = ".dev"
            }
        }
        debug {
        }
        release {
            // R8 + resource shrinking: classes.dex was ~2.2MB of unshrunk
            // plugin/androidx code. Flutter embedding and channel-called
            // plugin classes are covered by proguard-rules.pro keeps.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            // Signing is selected by the flavor above. GitHub requires the
            // project key; F-Droid deliberately remains store-managed.
        }
    }

    // Local SQLite is statically linked inside `libparfait_native.so`
    // (`parfait-storage` via `rusqlite(bundled)` with trimmed `LIBSQLITE3_FLAGS`).
    // Keep `libsqlite3.so` excluded as a safeguard against any transitive
    // native asset accidentally reintroducing a duplicate SQLite library.
    packaging {
        jniLibs {
            excludes += "**/libsqlite3.so"
            // Deflate the native libraries (29.1 → 12.9 MB on arm64): the
            // APK ships from GitHub and the in-app updater, not a store that
            // compresses downloads, so the stored libraries were half the
            // download. The installer extracts them, which costs their size
            // again on disk.
            useLegacyPackaging = true
        }
        dex {
            // AGP stores .dex uncompressed in universal APKs; deflate saves
            // ~2MB after R8 shrinking (split-ABI CI APKs already deflate).
            useLegacyPackaging = true
        }
    }

}

// Keep the failure scoped to an actual GitHub package task. AGP configures
// every flavor while resolving many unrelated tasks (including F-Droid's
// Kotlin compile), so a configuration-time throw would incorrectly block the
// store-managed flavor too.
val verifyGithubReleaseSigning = tasks.register("verifyGithubReleaseSigning") {
    doLast {
        val localReleaseDir = File(System.getProperty("user.home"), ".pixivfunc-release")
        fun localSecret(name: String): String? = runCatching {
            localReleaseDir.resolve(name).takeIf { it.isFile }?.readText()?.trim()
        }.getOrNull()?.takeIf { it.isNotEmpty() }
        val keystorePath = providers.gradleProperty("PIXIV_RELEASE_KEYSTORE").orNull
            ?: localReleaseDir.resolve("pixivfunc-release.jks")
                .takeIf { it.isFile }?.path
        val storePassword = providers.gradleProperty("PIXIV_RELEASE_KEYSTORE_PASSWORD")
            .orNull ?: localSecret(".keystore-password")
        val keyAlias = providers.gradleProperty("PIXIV_RELEASE_KEY_ALIAS").orNull
            ?: "pixivfunc"
        val keyPassword = providers.gradleProperty("PIXIV_RELEASE_KEY_PASSWORD").orNull
            ?: localSecret(".key-password")
        val hasOfficialMaterial = keystorePath?.isNotEmpty() == true &&
            storePassword?.isNotEmpty() == true &&
            keyAlias.isNotEmpty() &&
            keyPassword?.isNotEmpty() == true
        val allowDebug = providers.gradleProperty("PIXIV_ALLOW_DEBUG_RELEASE_SIGNING")
            .orNull?.equals("true", ignoreCase = true) == true
        if (!hasOfficialMaterial && !allowDebug) {
            throw GradleException(
                "GitHub release signing material is missing. Provide " +
                    "PIXIV_RELEASE_KEYSTORE, PIXIV_RELEASE_KEYSTORE_PASSWORD, " +
                    "PIXIV_RELEASE_KEY_ALIAS and PIXIV_RELEASE_KEY_PASSWORD " +
                    "as Gradle properties, or explicitly opt into a " +
                    "non-publishable debug test build with " +
                    "-PPIXIV_ALLOW_DEBUG_RELEASE_SIGNING=true.",
            )
        }
    }
}

tasks.configureEach {
    if (name == "assembleGithubRelease" ||
        name == "bundleGithubRelease" ||
        name == "packageGithubRelease") {
        dependsOn(verifyGithubReleaseSigning)
    }
}

// Parfait locks Forui typography to the platform font (THEME-02,
// `forui_theme_bridge.dart`), so Forui's bundled Inter variable fonts
// (~953 KB compressed / 1.78 MB raw per ABI) are never loaded at runtime.
tasks.withType<Copy>().configureEach {
    if (name.startsWith("copyFlutterAssets")) {
        exclude("**/packages/forui/assets/fonts/inter/**")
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

dependencies {
    implementation("androidx.core:core:1.19.0")
    // Plain JVM tests for the platform channels.
    testImplementation("junit:junit:4.13.2")
}
