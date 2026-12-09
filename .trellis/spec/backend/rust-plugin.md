---
prefix: RHTTP
applies_to:
  - plugins/parfait_native/**
  - rust/**
  - tool/frb_check.sh
reviewed: 2026-12-09
---

# Unified Rust FFI plugin (`parfait_native`) and native `parfait-net` transport

### RHTTP-01 Single unified `.so`; `parfait-core` stays Flutter-free; native `parfait-net` transport
- **Rule:** Parfait ships one Rust FFI binary (`libparfait_native.so` / `libparfait_native.a`
  / `parfait_native.dll`) built from workspace member `rust/crates/parfait-ffi`.
  `rust/crates/parfait-core` keeps zero Flutter/FRB/tokio/hyper/rustls/JNI dependencies.
  `rust/crates/parfait-net` owns the native `hyper` + `tokio-rustls` + `rustls`
  (WebPKI + ECH + NoSni) transport with zero Flutter/FRB/JNI dependencies; the
  transitional vendored `rhttp` / `reqwest` layer is retired and no GPL-3 code
  is copied in. Upstream tooling provenance stays recorded in
  `plugins/parfait_native/UPSTREAM.md`.
- **Why:** A second FRB `.so`/`.a` duplicates TLS/tokio (~2.8–3.3 MB compressed)
  and collides on Apple staticlib symbols; owning `parfait-net` removes `reqwest`,
  `jni`, `rustls-platform-verifier`, `icu_*`, and `freezed` bloat while keeping
  a clean MIT/Apache-2.0 lineage.
- **Check:** `tool/check_repo_invariants.py`
- **Code:** `rust/crates/parfait-core`, `rust/crates/parfait-net`, `rust/crates/parfait-ffi`, `plugins/parfait_native/UPSTREAM.md`

### RHTTP-02 The FRB version moves as one triplet
- **Rule:** `plugins/parfait_native/pubspec.yaml`, `rust/crates/parfait-ffi/Cargo.toml`,
  `rust/Cargo.lock`, `pubspec.lock`, and generated `codegenVersion` pin the same
  `flutter_rust_bridge`; `tool/frb_check.sh` checks them. Regenerate bindings with
  the matching codegen; never edit generated code or relax pins. The entrypoint
  keeps `forceSameCodegenVersion: false`.
- **Why:** A mismatched triplet fails at runtime on init.
- **Check:** `tool/frb_check.sh`
- **Code:** `plugins/parfait_native/lib/src/parfait_native.dart`, `plugins/parfait_native/pubspec.yaml`

### RHTTP-03 Cargokit cleans its ABI output and resolves the root toolchain
- **Rule:** Gradle `CargoKitBuildTask` deletes `jniLibs/<buildType>` before each
  build, and `cargokit/build_tool/lib/src/builder.dart` resolves `<app root>/rust-toolchain.toml`
  without hardcoding a plugin name. Keep both when updating Cargokit.
- **Why:** A single-ABI build previously packaged stale ABIs, and a hardcoded
  plugin path silently fell back to `stable`.
- **Check:** manual
- **Code:** `plugins/parfait_native/cargokit`

### RHTTP-04 The plugin keeps its own Android versions and pure FFI packaging
- **Rule:** `plugins/parfait_native/android/build.gradle.kts` keeps its own AGP,
  `compileSdk`, and `minSdk`, independent of the app, packages Android as a
  pure FFI plugin (`ffiPlugin: true`, zero Kotlin/JNI bridge), and does not apply
  `org.jetbrains.kotlin.android` under AGP 9.
- **Why:** Applying the Kotlin plugin under AGP 9's built-in Kotlin broke
  the build, and retiring `rustls-platform-verifier`/`jni` removed the only
  reason for an Android Kotlin hook.
- **Check:** `tool/check_repo_invariants.py`
- **Code:** `plugins/parfait_native/android/build.gradle.kts`, `plugins/parfait_native/pubspec.yaml`

### RHTTP-05 Native transport crate graph stays free of retired `rhttp`/`reqwest`/`jni`/`icu_*` bloat
- **Rule:** `rust/crates/parfait-ffi/Cargo.toml`, `rust/crates/parfait-net/Cargo.toml`,
  and `rust/Cargo.lock` forbid `reqwest`, `rustls-platform-verifier`, `jni`,
  `ndk-context`, `icu_normalizer_data`, `icu_properties_data`, `async-compression`,
  and `tower`. `rust/crates/parfait-core/Cargo.toml` forbids `flutter_rust_bridge`,
  `tokio`, `hyper`, `rustls`, `reqwest`, and `jni`. After editing `Cargo.toml`,
  run `cargo update -w` and `cargo test --workspace --locked`.
- **Why:** Pulling `reqwest` or `jni`/`icu_*` back in re-inflates the Android
  `.so` and violates the APK size budget (`REL-08`).
- **Check:** `tool/check_repo_invariants.py`
- **Code:** `rust/crates/parfait-core/Cargo.toml`, `rust/crates/parfait-net/Cargo.toml`, `rust/crates/parfait-ffi/Cargo.toml`

### RHTTP-06 Release opt-level changes need a device gate
- **Rule:** Workspace `[profile.release]` stays at `opt-level = 3`. `"s"` is
  adopted only after the user's device shows no wall-clock regression for listing
  and a large download.
- **Why:** `"s"` saves about 1.5 MB raw on arm64, which does not justify an
  unmeasured slowdown of every transfer.
- **Check:** `tool/check_repo_invariants.py`
- **Code:** `rust/Cargo.toml`

### RHTTP-07 Android verifies with webpki roots only
- **Rule:** Every client verifies against bundled `webpki-root-certs` only;
  `RootCertSource.platform` is not used, the Android build ships no
  `rustls-platform-verifier` AAR or JNI hook, and `parfait-net` exposes no
  `.dangerous()` certificate-verification opt-out.
- **Why:** R8 dropped the verifier's Java classes anyway, 0.7.1 moved its AAR
  to GitHub Maven with an app-wide network security config, and deterministic
  WebPKI verification guarantees uniform TLS semantics across all platforms.
- **Check:** `test/architecture/layering_and_hygiene_test.dart` "RHTTP-07 lib never uses RootCertSource.platform"
- **Code:** `plugins/parfait_native/android/build.gradle.kts`, `rust/crates/parfait-net/src/tls.rs`, `plugins/parfait_native/lib/src/transport.dart`

### RHTTP-08 iOS builds need libc 0.2.191 or newer
- **Rule:** Keep `libc` at 0.2.191 or newer in `rust/Cargo.lock`. With 0.2.190
  the iOS build fails: `backtrace` 0.3.76 calls `_dyld_*` functions on every Apple
  target, and only 0.2.191 declares them outside macOS.
- **Why:** The first iOS CI build stopped on four E0425 errors in `backtrace`.
- **Check:** `tool/check_repo_invariants.py`
- **Code:** `rust/Cargo.lock`
