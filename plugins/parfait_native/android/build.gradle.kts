group = "com.flutter_rust_bridge.parfait_native"
version = "1.0-SNAPSHOT"

buildscript {
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:8.11.2")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    id("com.android.library")
}

// Pure FFI Android library (ffiPlugin: true): zero Kotlin/JNI bridge needed
// since parfait-net uses bundled webpki roots only (RHTTP-04, RHTTP-07).
// Do NOT apply org.jetbrains.kotlin.android here.

android {
    namespace = "com.flutter_rust_bridge.parfait_native"

    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        minSdk = 24
    }
}

apply(from = "../cargokit/gradle/plugin.gradle")

extensions.getByName("cargokit").withGroovyBuilder {
    setProperty("manifestDir", "../../../rust/crates/parfait-ffi")
    setProperty("libname", "parfait_native")
}
