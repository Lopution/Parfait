# Upstream Attribution & Provenance

`plugins/parfait_native` is Parfait's single unified Flutter FFI plugin (compiled
from the workspace member `rust/crates/parfait-ffi`, package `parfait_native`).
It exposes both `parfait-core` (pure Rust domain codecs) and `parfait-net`
(Parfait's native `hyper` + `tokio-rustls` + `rustls` WebPKI/ECH/NoSni HTTP
transport) inside one shared library (`libparfait_native.so` /
`libparfait_native.a` / `parfait_native.dll`) across all five platforms as a
pure `ffiPlugin: true` package with zero Kotlin/JNI hooks.

The transitional vendored MIT `rhttp` transport layer (`reqwest`, `jni`,
`rustls-platform-verifier`, `rhttp_compat.dart`, and Freezed DTOs) was fully
retired in Stage 2B.

## Embedded upstream component: `cargokit`

- Directory: `plugins/parfait_native/cargokit/`
- Upstream: https://github.com/irondash/cargokit (via `flutter_rust_bridge` 2.13.0)
- License: MIT (see `cargokit/LICENSE`)

### Local build adjustments retained (`RHTTP-03` / `RHTTP-04` / `REL-12`)

- `cargokit/gradle/plugin.gradle`: deletes `jniLibs/<buildType>` before build
  (`RHTTP-03`), resolves `manifestDir` from
  `sourceFile.parentFile.toPath().toRealPath()`, and parses `compileSdkVersion`
  major from `"android-37.0"`.
- `cargokit/cmake/cargokit.cmake` & `cargokit/build_pod.sh`: resolve plugin
  symlink roots (`REALPATH` + `resolve_symlinks.ps1` on Windows; `pwd -P` in
  `build_pod.sh`) before applying `../../../rust/crates/parfait-ffi`.
- `cargokit/build_tool/lib/src/builder.dart`: walks ancestor directories from
  `CARGOKIT_MANIFEST_DIR`, `CARGOKIT_ROOT_PROJECT_DIR`, and cwd to locate
  `<app root>/rust-toolchain.toml` across all 5 platforms (`REL-12`), and maps
  `$HOME/.cargo/` paths cleanly without any `reqwest_unstable` cfg flags.
- `android/build.gradle.kts`: pure FFI Android library (`ffiPlugin: true`,
  `compileSdk = 36`, `minSdk = 24`, no `org.jetbrains.kotlin.android` under
  AGP 9, `RHTTP-04`).
- `RHTTP-02` / `RHTTP-05` / `RHTTP-06` / `RHTTP-07` / `RHTTP-08`: exact FRB
  `2.13.0` triplet (`tool/frb_check.sh`), `[profile.release]` `opt-level = 3`,
  bundled `webpki-root-certs` only, zero `reqwest`/`jni`/`icu_*` crates, and
  `libc >= 0.2.191`.
