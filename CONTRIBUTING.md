# Contributing to Parfait

Thanks for your interest in Parfait. Bug reports and feature ideas go to [Issues](https://github.com/Lopution/Parfait/issues); security issues are reported privately as described in [SECURITY.md](SECURITY.md).

## Project layout

| Path | What lives there |
|---|---|
| `lib/app/` | App shell: navigation (`go_router`), custom Parfait UI foundation (`lib/app/ui/`), theme/HCT color engine, motion, desktop shell, and shared widgets |
| `lib/core/` | Domain models, settings, download/backup orchestration, and Dart facades over the native Rust core |
| `lib/features/` | Feature screens (UI primitives come from `lib/app/`; no direct `material_ui` imports) |
| `lib/l10n/` | Translations (`app_*.arb`) and generated `AppLocalizations` + lookup tables |
| `rust/` | Multi-platform Rust workspace (`parfait-core`, `parfait-net`, `parfait-storage`, `parfait-ffi`, `parfait-cli`) |
| `plugins/parfait_native/` | Unified pure-FFI plugin (`ffiPlugin: true`) bridging `parfait-ffi` (`libparfait_native`) via `flutter_rust_bridge` |
| `plugins/flutter_inappwebview_android/` | Patched Android WebView plugin used through `dependency_overrides` (see its `UPSTREAM.md`) |
| `shaders/` | Custom GLSL runtime shaders (such as `liquid_glass.frag`) |
| `test/` | Unit, widget, architecture-guard, and multi-locale layout tests |
| `tool/` | Quality gate (`gate.sh`), spec/invariant/budget scripts, icon compiler, release signing, and README asset generator |

The UI and state layer are written in Flutter (Riverpod + `go_router`). Direct-access networking (`hyper` + `rustls` + DoH/ECH/policy routing), Pixiv OAuth/API, the unified image pipeline, all 6 local SQLite databases (bundled SQLite), on-device recommendation scoring, and ugoira/JPEG media codecs live in `rust/` behind `plugins/parfait_native/`.

## Requirements

- Flutter **3.50.4** (stable), the version CI uses
- Rust through [rustup](https://rustup.rs/); `rust-toolchain.toml` pins the toolchain and Android targets, so running `rustup toolchain install` in the repository root is enough
- Android SDK with the NDK version Flutter selects, and JDK 17
- On Linux hosts running `flutter test` or `flutter build linux`: `clang`, `pkg-config`, `libgtk-3-dev`, `libx11-dev`, and `libxi-dev` (required by `cnativeapi`'s native build hook)

## Build and run

```bash
git clone https://github.com/Lopution/Parfait.git
cd Parfait
rustup toolchain install
flutter pub get --enforce-lockfile
flutter run --flavor github
```

There are two Android flavors: `github` (the APKs on Releases, with the in-app updater) and `fdroid` (no self-updater). Debug builds need no signing material. A `github` release build requires the official signing key and fails without it; for a local, non-publishable test build add `-PPIXIV_ALLOW_DEBUG_RELEASE_SIGNING=true`. The in-app updater only works in officially signed builds.

## Checks

CI requires all relevant checks to pass before a pull request can merge. The fastest way locally is the repository gate script:

```bash
bash tool/gate.sh --fast   # while iterating (affected tests + static checks)
bash tool/gate.sh --full   # before opening a PR
```

Or run individual checks directly:

```bash
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
python3 tool/check_spec.py
python3 tool/check_repo_invariants.py
```

When you touch `rust/` or `plugins/parfait_native/`:

```bash
tool/frb_check.sh
(cd plugins/parfait_native && flutter analyze && flutter test)
cargo fmt --manifest-path rust/Cargo.toml --all -- --check
cargo clippy --manifest-path rust/Cargo.toml --workspace --all-targets --locked -- -D warnings
cargo test --manifest-path rust/Cargo.toml --workspace --locked
```

When you touch `tool/icons/svg/` or `assets/icon.ttf`:

```bash
python3 tool/build_icons.py --check
```

## Translations

Strings live in `lib/l10n/app_*.arb`; `app_zh.arb` is the template. After adding or renaming keys, regenerate both localizations and the lookup table:

```bash
flutter gen-l10n
python3 tool/gen_l10n_lookup.py
```

## Pull requests

- `main` stays releasable (protected: pull requests only, `analyze-and-test` required, merge commits only); `dev` is the long-lived integration branch. External pull requests may target `main` (or `dev` for ongoing work).
- Keep a pull request focused, with clear English commit messages following [Conventional Commits](https://www.conventionalcommits.org/) (`fix(network): …`).
- Fill in `.github/pull_request_template.md`. Its **User-facing change** lines feed [CHANGELOG.md](CHANGELOG.md) and release notes, so write them for users.
- Link any resolved issue with `Closes #N`.
- Keep your branch up to date with `main` (sync shared branches by merging; never hand-merge `pubspec.lock` or `Cargo.lock`—regenerate them with `flutter pub get` or `cargo update`).
- UI changes: follow the [design language](docs/design-language.md) (in Chinese) and include before/after screenshots in the pull request.

## README images

The framed screenshots and banners in `.github/readme/` are generated by `tool/build_readme_assets.py` from `1440x3136` device/emulator captures; see the script's header for inputs and usage.

## License

By contributing you agree that your contributions are licensed under [AGPL-3.0-only](LICENSE).
