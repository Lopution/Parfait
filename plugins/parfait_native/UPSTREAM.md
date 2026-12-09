# Upstream Attribution & Consolidation

`plugins/parfait_native` is Parfait's single unified Flutter FFI plugin (compiled
from the workspace member `rust/crates/parfait-ffi`, package `parfait_native`).
To avoid shipping duplicate `aws-lc-sys`/`rustls`/`tokio`/`flutter_rust_bridge`
binaries (and duplicate staticlib symbols on Apple platforms), it absorbs the
transitional MIT `rhttp` ECH transport layer alongside `parfait-core` FFI APIs
in one shared library.

## Embedded upstream component: `rhttp`

- Package: `rhttp` (Flutter plugin + Rust crate)
- Upstream: https://codeberg.org/Tienisto/rhttp
- Upstream commit: `9871f1c25d0cf75553af85698b9f03d38f438aed` (main, 2026-07-08)
  ("fix(android): initialize the native context only once per process (#111)")
- Version: 0.18.0
- License: MIT (see `LICENSE`)

### Functional & build differences retained from `rhttp`

- **ECH support (only functional diff vs upstream `rhttp`)**:
  - `rust/crates/parfait-ffi/Cargo.toml`: `rustls = "0.23"` (`aws_lc_rs` provider).
  - `rust/crates/parfait-ffi/src/api/client.rs`: `TlsSettings.ech_config_list: Option<Vec<u8>>`
    enables rustls `EchMode::Enable` via `reqwest::ClientBuilder::tls_backend_preconfigured`.
  - No GPL-3 PixEz code is copied in (`RHTTP-01`).
- **Narrowed Cargo features (`RHTTP-05`/`RHTTP-06`/`RHTTP-07`/`RHTTP-08`)**:
  - `reqwest` keeps `"http2"`, `"query"`, `"rustls"`, `"stream"`, `"gzip"` and drops
    `multipart`, `form`, `socks`, `cookies`, `charset`, `brotli`, `zstd`, `http3`.
  - `tokio` narrowed to `rt-multi-thread`, `net`, `time`, `sync`, `io-util`, `macros`.
  - `rust/Cargo.toml` `[profile.release]` keeps `opt-level = 3`, `strip = true`,
    `panic = "abort"`, `lto = true`, `codegen-units = 1`.
  - Android verifies with bundled `webpki-root-certs` only (`create_client` rejects
    `RootCertSource::Platform` on Android; no `rustls-platform-verifier` AAR).
  - `rust/Cargo.lock` keeps `libc >= 0.2.191` for iOS `backtrace` `_dyld_*` symbols.
- **Cargokit & Android build fixes (`RHTTP-03`/`RHTTP-04`/`REL-12`)**:
  - `cargokit/gradle/plugin.gradle`: deletes `jniLibs/<buildType>` before build (`RHTTP-03`),
    resolves `manifestDir` from `sourceFile.parentFile.toPath().toRealPath()`,
    and parses `compileSdkVersion` major from `"android-37.0"`.
  - `cargokit/cmake/cargokit.cmake` & `cargokit/build_pod.sh`: resolve plugin symlink
    roots (`REALPATH` + `resolve_symlinks.ps1` on Windows; `pwd -P` in `build_pod.sh`)
    before applying `../../../rust/crates/parfait-ffi`.
  - `cargokit/build_tool/lib/src/builder.dart`: walks ancestor directories from
    `CARGOKIT_MANIFEST_DIR`, `CARGOKIT_ROOT_PROJECT_DIR`, and cwd to locate
    `<app root>/rust-toolchain.toml` across all 5 platforms (`REL-12`).
  - `android/build.gradle.kts`: AGP 9 built-in Kotlin (does not apply
    `org.jetbrains.kotlin.android`).
- **FRB exact pin (`RHTTP-02`)**:
  - `pubspec.yaml`, `rust/crates/parfait-ffi/Cargo.toml`, `rust/Cargo.lock`,
    `pubspec.lock`, and `lib/src/rust/frb_generated.dart` pin `flutter_rust_bridge`
    to `2.13.0` (verified by `tool/frb_check.sh`).

### When the embedded `rhttp` layer can be removed

Once Stage 2 (`parfait-net` + `parfait-auth`) migrates Pixiv API/OAuth/image/download
networking directly into `parfait-core` / `parfait-runtime`, delete
`rust/crates/parfait-ffi/src/api/{client,error,http,stream}.rs`, `src/utils/socket_addr.rs`,
and `plugins/parfait_native/lib/rhttp_compat.dart` + `lib/src/{client,interceptor,model,request,rhttp,util}/`.
