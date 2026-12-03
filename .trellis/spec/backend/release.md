---
prefix: REL
applies_to:
  - android/app/build.gradle.kts
  - android/settings.gradle.kts
  - .github/workflows/**
  - tool/apk_size_report.py
  - tool/update_release.py
  - tool/RELEASE.md
  - lib/core/updater/**
  - lib/core/download/download_request.dart
  - android/app/src/github/**
  - android/app/src/fdroid/**
  - pubspec.yaml
  - pubspec.lock
  - rust-toolchain.toml
  - CHANGELOG.md
  - .github/pull_request_template.md
reviewed: 2026-11-28
---

# Release artifacts, updater and toolchain

## Contents

- [Artifacts and signing](#artifacts-and-signing)
- [Updater](#updater)
- [CI](#ci)
- [Toolchain](#toolchain)
- [Process](#process)

## Artifacts and signing

### REL-01 Releases are per-ABI splits
- **Rule:** Release builds are per-ABI splits for `arm64-v8a` and
  `armeabi-v7a` only, built with `--split-debug-info` and without
  `--obfuscate` (the AGPL source is public anyway, and logs keep readable
  type names); the symbols ship as `parfait-v<ver>-symbols.zip` on the release.
  No universal or x86_64 APK. Split `versionCode`s keep Flutter's offsets
  (`1000 + n`, `2000 + n`); never pass
  `-Pforce-version-code-ignoring-abi`. `libsqlite3.so` stays excluded on
  Android. Native libraries are deflated (`jniLibs.useLegacyPackaging`).
- **Why:** A universal APK doubled the download; ignoring offsets broke
  updates between splits. Stored libraries were 29 of the 31 MB arm64
  download, which no store compresses for GitHub or the in-app updater;
  deflated they are 13 MB, at the cost of extracting them on install.
- **Check:** `tool/apk_size_report.py`
- **Code:** `android/app/build.gradle.kts`, `.github/workflows/release.yml`

### REL-02 Release signing never falls back silently
- **Rule:** The `github` flavor signs release builds only with the four
  `PIXIV_RELEASE_*` Gradle properties; without them
  `verifyGithubReleaseSigning` fails and names them. A local debug-signed
  release needs `-PPIXIV_ALLOW_DEBUG_RELEASE_SIGNING=true` and prints a
  warning. `fdroid` release builds are unsigned. A new signing path keeps
  this shape.
- **Why:** A debug-signed release would not update over installed copies.
- **Check:** manual
- **Code:** `android/app/build.gradle.kts`

### REL-03 Size gate thresholds live in the workflows
- **Rule:** `tool/apk_size_report.py` fails on an APK carrying another ABI
  or exceeding its threshold and emits a `::warning::` when headroom falls
  below 500,000 bytes; arm64 also has a hard cap of 32,000,000 bytes.
  Thresholds are the `PIXIV_APK_MAX_BYTES_*` defaults, identical in
  `ci.yml` and `release.yml`. Release-signed size checks need the secrets
  and must not be bypassed; the fdroid `android-size` job is for forks.
- **Why:** Diverging caps let a release fail after CI passed; low-headroom
  warnings flag approaching limits before a release PR blocks.
- **Check:** `tool/apk_size_report.py`
- **Code:** `tool/apk_size_report.py`, `.github/workflows/ci.yml`

### REL-04 Measurement packages build from a detached worktree
- **Rule:** A profiling build passes `--dart-define=PIXIV_FRAME_PROBE=true`
  on the signed arm64 github release command; published releases never do.
  The "before" side of a comparison builds from
  `git worktree add --detach <dir> main`.
- **Why:** A plain `main` checkout made the cherry-pick land on local
  `main`.
- **Check:** `test/frame_probe_test.dart` "PIXIV_FRAME_PROBE stays unset in a default build"
- **Code:** `lib/core/debug/frame_probe.dart`

## Updater

### REL-05 The manifest is signed with its own P-256 key
- **Rule:** The update manifest is schema 2 with exact top-level keys and
  an `assets[]` list (one entry per ABI). It is signed with a separate EC
  P-256 key (`tool/update_release.py genkey`), never the APK keystore; the
  Kotlin verifier checks `SHA256withECDSA` over the raw bytes before parsing
  and reports exactly `public_key_missing`, `algorithm_unavailable`,
  `signature_mismatch`, `message_missing` or `signature_missing`. Keys stay
  outside the tree.
- **Why:** A manifest trusted before verification could point at any APK.
- **Check:** `test/updater_manifest_test.dart` "valid signature is required before a release is available" "rejects schema 1 and each malformed field with its code" "each flavor owns the same updater channel with different capability"
- **Code:** `lib/core/updater`, `tool/update_release.py`

### REL-06 ABI and version selection never claim "up to date" wrongly
- **Rule:** The first supported ABI present in `assets[]` wins; none is
  `invalid` with `abi_unsupported`. Versions compare by semver, then by
  `versionCode` against the installed code modulo 1000.
- **Why:** An unsupported device was told it was up to date.
- **Check:** `test/updater_manifest_test.dart` "a failed check reports its status and code and offers no release" "ABI selection picks the first supported ABI present in assets" "installed 2001 is up to date against manifest base 1"
- **Code:** `lib/core/updater`

### REL-07 Updates install only after confirmation and full verification
- **Rule:** `apply` requires explicit confirmation, streams to app-private
  `files/updates/`, and checks size, SHA-256, package and signer before a
  `content://` install intent. F-Droid never fetches a manifest. Redirects
  follow only `kUpdateDownloadHosts`, measured CDN hosts, or the exact
  configured `UpdateMirror` HTTPS prefix wrapping those hosts; a new host
  needs a transport test. Stale recovery (`recovery_identity_mismatch`) and
  missing/corrupt cached APKs clean up and fall through to a fresh download
  on tap 1; `pruneInstalled` deletes already-installed APKs. Resumed
  downloads obey Cancel, read terminal state before waiting, and expose
  in-flight status (`isApplying`, `lastApplyResult`, listeners) across About
  re-entry.
- **Why:** Unchecked or shared-storage APKs allow tampering; leaving prior
  `UpdateDownloadState` behind made tap 1 fail with `recovery_identity_mismatch`.
- **Check:** `test/updater_download_test.dart` "apply requires explicit confirmation and never silently installs; confirmed, it reuses a verified recovery before any download" "hash or exact-size mismatch fails closed and cleans the APK" "cancel stops a recovered updater download too" "a recovered download that ends before its state is saved" "first apply after a prior release cleans stale state and downloads on tap 1" "strict updater transport with mirror prefix accepts wrapped CDN hops and rejects escape redirects", `test/updater_manifest_test.dart` "F-Droid capability never fetches a manifest or signature" "auto mode falls over from unreachable direct GitHub and skips hijacked mirrors", `test/updater_about_test.dart` "in-flight update download keeps progress and cancel button across About re-entry"
- **Code:** `lib/core/updater`, `lib/core/download/download_request.dart`

## CI

### REL-08 The Rust cache names cargokit's target directory
- **Rule:** cargokit builds into `build/rhttp/build` (Android),
  `build/windows/x64/plugins/rhttp/cargokit_build` (Windows),
  `build/linux/x64/<mode>/plugins/rhttp/cargokit_build` (Linux) and the Xcode
  Pods `rhttp.build` intermediates (macOS/iOS), not `rust/target`; the
  `Swatinem/rust-cache` `workspaces` entry must name those directories and
  separate `shared-key` by build profile. `ci.yml` and `release.yml` share
  `shared-key: android`.
- **Why:** Naming `rust/target` gave cache hits that rebuilt rhttp from
  scratch.
- **Check:** manual
- **Code:** `.github/workflows/ci.yml`, `.github/workflows/windows.yml`, `.github/workflows/linux.yml`, `.github/workflows/apple.yml`

### REL-09 Platform compile guards run debug on PRs and release on schedule
- **Rule:** `windows.yml`, `linux.yml` and `apple.yml` run `--debug` guards
  on matching PRs (with `apple.yml` covering changed macOS/iOS targets on one
  runner), both `--debug` and `--release` nightly on `main` (warming the
  debug Rust cache while keeping release coverage), and `--release` by
  default on `workflow_dispatch`. PR runs cancel stale in-progress runs per
  branch; `main` and dispatch runs do not. Dispatch `windows.yml` on the
  release ref before publishing. A path joins its trigger only if that build
  reads it.
- **Why:** Running full release builds and competing macOS jobs on every PR
  doubled wall clock and hit runner queue timeouts.
- **Check:** manual
- **Code:** `.github/workflows/windows.yml`, `.github/workflows/linux.yml`, `.github/workflows/apple.yml`, `.github/workflows/ci.yml`

### REL-13 Branch lanes, Android PR gating, and main as the size backstop
- **Rule:** User decision: `dev` is the long-lived integration branch
  (protected against deletion and force-push on GitHub); task branches
  merge into `dev` via `--no-ff`, and `dev -> main` opens a milestone PR.
  On PRs, `analyze`, `workflows-and-secrets`, and full `test` shards run
  (`analyze-and-test` required), while `android-release`, `android-size`,
  `android-unit` (skipping Flutter Dart/asset tasks), and `plugin` run
  only when their path filters match. Pushes to `dev` run `analyze`,
  `workflows-and-secrets`, and a single-runner `test-dev` pass. Pushes to
  `main` skip redundant tests/lints (already proven by strict PR checks)
  and run `android-release` on every build-affecting merge as the official
  signing and size backstop (covering Dart-only and fork PRs). Gradle and
  Rust Android caches write only from `main` (`setup-gradle`
  `cache-read-only` / `rust-cache` `save-if`), and nightly `linux.yml`
  prunes stale PR caches older than 24h so repo cache stays below 10 GB.
- **Why:** Re-running 7 test shards on `push: main`, compiling Dart inside
  `android-unit`, and duplicating 1.35 GB PR Gradle caches caused 10 GB
  cache eviction thrashing and ~11 min Android rebuilds.
- **Check:** manual
- **Code:** `.github/workflows/ci.yml`, `.github/workflows/linux.yml`

## Toolchain

### REL-10 Stay inside Flutter's validated Android matrix
- **Rule:** AGP, Gradle and Kotlin stay inside the range the pinned Flutter
  validates. `compileSdk` may lead Flutter's default when a dependency
  requires it; `minSdk` and `targetSdk` change only in their own task.
  `targetSdk` is 37, ahead of Flutter's default 36; it returns to
  `flutter.targetSdkVersion` once that reaches 37.
- **Why:** Versions outside the matrix broke plugin builds; a target SDK
  bump changes runtime behaviour.
- **Check:** manual
- **Code:** `android/settings.gradle.kts`, `android/app/build.gradle.kts`

### REL-11 Lockfiles are the contract
- **Rule:** `pubspec.lock` (app and plugin) and `Cargo.lock` are committed;
  CI uses `--enforce-lockfile` and `--locked`. Refresh them with
  `flutter pub upgrade` or `cargo update` in a dedicated commit; resolve
  conflicts by regenerating, never by hand. Coupled upgrades (`archive`
  with `image`; `flutter_secure_storage` with `compileSdk`, AGP and
  `androidx.core`) move together after reading their changelogs.
- **Why:** Hand-merged locks and half-done coupled upgrades broke builds
  and storage formats.
- **Check:** manual
- **Code:** `pubspec.lock`, `plugins/rhttp/rhttp/rust/Cargo.lock`

### REL-12 One Rust pin, at the app root
- **Rule:** `rust-toolchain.toml` lives at the repository root; bumping
  Rust means editing its channel, then `cargo test --locked` and an APK
  build.
- **Why:** cargokit reads only `<app root>/rust-toolchain.toml` and
  otherwise falls back to `stable`.
- **Check:** manual
- **Code:** `rust-toolchain.toml`

### REL-18 A vendored package records its fork
- **Rule:** A package vendored under `plugins/` keeps an `UPSTREAM.md`
  with the upstream repository, tag and version, every difference and why,
  and when the fork can be dropped. The commit that syncs upstream or
  changes the fork updates it. `plugins/rhttp/UPSTREAM.md` and
  `plugins/flutter_inappwebview_android/UPSTREAM.md` are the two today. A
  dependency pinned to a fork commit in `pubspec.yaml` says the same in
  its comment there (`easy_refresh`).
- **Why:** The webview fork's pubspec note claimed one difference while
  it carried two; a sync would have dropped the reverse-image upload slot.
- **Check:** manual
- **Code:** `plugins/rhttp/UPSTREAM.md`, `plugins/flutter_inappwebview_android/UPSTREAM.md`, `pubspec.yaml`

### REL-17 Dependency upgrades start from a risk table
- **Rule:** Once a month, look at `flutter pub outdated` (app and plugin),
  `cargo update --dry-run`, Flutter's stable hotfix notes, the latest
  `deps-report` artifact and the open Dependabot alerts. An upgrade first
  fills one row per dependency: from and to, what the changelogs say
  (breaking, behaviour, security), where the app calls it, risk, and the
  tests and device checks that verify it. Read changelogs and source, not
  version numbers. One PR, one commit per layer (SDK and Dart packages,
  Rust and FRB, each major package) so each reverts alone. A package that
  cannot move goes to the user with options; a held version says why at
  its pin. An alert on code the app runs exposed (network, TLS, parsing)
  gets its own PR when it appears; otherwise the next upgrade closes it.
  Dependabot does not see Gradle: check AndroidX by hand. Workflows pin
  each action to a release's commit SHA with the version in a comment
  (`uses: owner/action@<sha> # vX.Y.Z`); the monthly check moves them.
- **Why:** Upgrades were judged by version numbers. A compatible
  rustls-platform-verifier release would have broken the Android build,
  and easy_refresh 4 changed the profile's fling.
- **Check:** manual
- **Code:** `pubspec.yaml`, `plugins/rhttp/rhttp/rust/Cargo.toml`, `.github/workflows/ci.yml`

## Process

### REL-14 Releases follow the checklist in `tool/RELEASE.md`
- **Rule:** User decision: a release ships when its features are
  complete, not on a schedule. Version and `CHANGELOG.md` move in one PR;
  that CHANGELOG section becomes the draft's notes before `release.yml`
  runs, and the workflow pins the draft to the commit it built. The user
  accepts the APK on a device before it is published; a large or risky
  version is a pre-release first, which the in-app updater skips.
- **Why:** v0.9.0's notes were first generated from developer-facing PR
  titles, and a draft without a target tags whatever `main` holds when it
  is published.
- **Check:** manual
- **Code:** `tool/RELEASE.md`, `.github/workflows/release.yml`

### REL-15 Unfinished features stay hidden on `main`
- **Rule:** A feature that lands over several PRs keeps its entry point
  (route, tab, menu item, setting) hidden until the last one merges, so
  every commit on `main` can be released. Hide the entry, not the code;
  the PR that reveals it adds the CHANGELOG entry.
- **Why:** Ranking categories and the bottom bar land in stages while a
  hotfix may have to ship from `main` at any time.
- **Check:** manual
- **Code:** `lib/app`

### REL-16 PRs follow the template; high-risk ones may get a second review
- **Rule:** PR titles use Conventional Commits, like the commits. The
  template's "User-facing change" (Chinese and English, or "none") feeds
  `CHANGELOG.md`. User decision: an independent review, one read-only
  Codex run (`codex exec -s read-only "<prompt>"`) whose adversarial
  prompt has it read and attack `git diff main...HEAD` itself, is
  suggested for high-risk PRs (network and
  TLS, credentials and accounts, persistence and migrations, downloads,
  release and signing, CI workflows) and never required. cubic (free
  for public repositories, configured in `cubic.yaml`, read from the
  default branch) comments on every non-draft PR; it only advises: it
  is not a required check, does not approve, does not edit the
  description and does not commit. Each finding, from either review,
  is fixed or answered in the PR's "Independent review" section or its
  thread.
- **Why:** One agent wrote, checked and merged every change; the first
  review caught a cross-account replay the tests had missed. The user
  moved from CodeRabbit to cubic when CodeRabbit's free tier fell to
  about one review an hour for this repository.
- **Check:** manual
- **Code:** `.github/pull_request_template.md`, `cubic.yaml`

### REL-19 CI lints the workflows and scans added commits for secrets
- **Rule:** CI's `workflows-and-secrets` job runs actionlint over
  `.github/workflows/` and gitleaks over the commits a change adds
  (`HEAD^1..HEAD`, so a secret added and removed again inside a PR still
  fails). `analyze-and-test` requires it. Both tools are release binaries
  pinned by version and SHA-256 in the job; Dependabot does not bump
  them. A finding that is not a secret goes into `.gitleaksignore` by
  fingerprint with a comment saying why, never by widening a rule.
- **Why:** Nothing else checked either once the AI reviewer that ran
  them as a side effect was replaced. The repository is public, so a
  pushed secret is exposed even after a revert.
- **Check:** `.github/workflows/ci.yml` (the workflows-and-secrets job)
- **Code:** `.github/workflows/ci.yml`, `.gitleaksignore`
