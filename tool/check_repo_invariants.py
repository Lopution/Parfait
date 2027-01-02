#!/usr/bin/env python3
"""Checks non-Dart repository invariants (CI, Rust plugin, vendored forks, docs).

Enforces previously-manual spec rules via stdlib Python (no external deps):
  - REL-08: cargokit Swatinem/rust-cache workspaces map `->` to cargokit target
            dirs (never `rust/target`), and Android release jobs share
            `shared-key: android`.
  - REL-12: One `rust-toolchain.toml` at repo root, none nested under `plugins/`.
  - REL-17: Every third-party workflow `uses:` is pinned to a 40-char commit SHA.
  - REL-18: Every vendored directory under `plugins/*/` carries `UPSTREAM.md`.
  - RHTTP-04: `plugins/parfait_native/android/build.gradle.kts` does not apply
              `org.jetbrains.kotlin.android`.
  - RHTTP-05: `parfait-ffi`/`parfait-net`/`Cargo.lock` forbid legacy
              `reqwest`/`rustls-platform-verifier`/`jni`/`ndk-context`/`icu_*`
              bloat, and `parfait-core` stays Flutter/runtime-free.
  - RHTTP-06: `rust/Cargo.toml` keeps release `opt-level = 3`.
  - RHTTP-08: `rust/Cargo.lock` pins `libc >= 0.2.191`.
  - SQLITE-01: `rusqlite` keeps `default-features = false` + `bundled`,
               `.cargo/config.toml` sets trimmed `LIBSQLITE3_FLAGS`,
               `parfait-core` forbids `rusqlite`, and `pubspec.yaml` retires
               `sqflite` / `sqflite_common_ffi`.
  - PERF-ANDROID: Kotlin files under `android/app/src/*/kotlin` (excluding
                  `test` and `DisplayPolicyChannel.kt`) must not call
                  `setSystemUiVisibility`, `systemUiVisibility`, or
                  `preferredDisplayModeId`.
  - SHADERS: `shaders/*.frag` and `pubspec.yaml` `flutter.shaders:` match in
             both directions, and each shader filename is referenced in
             comment-stripped `lib/`.
  - DOC-LINKS: Tracked project Markdown files have no broken local links.

Usage:
  python3 tool/check_repo_invariants.py
  python3 tool/check_repo_invariants.py --self-test
"""

from __future__ import annotations

import re
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

_SHA_RE = re.compile(r'^[0-9a-f]{40}$')
_USES_RE = re.compile(r'^\s*(?:-\s*)?uses:\s*([^\s#]+)')
_JOB_RE = re.compile(r'^  ([A-Za-z0-9_-]+):\s*$')
_MD_LINK_RE = re.compile(r'\[[^\]]*\]\(([^)\s]+)\)')
_FENCE_RE = re.compile(r'```.*?```', re.S)
_MIN_LIBC = (0, 2, 191)
_FORBIDDEN_TRANSPORT_CRATES = frozenset({
    'reqwest',
    'rustls-platform-verifier',
    'jni',
    'ndk-context',
    'async-compression',
    'tower',
})
_FORBIDDEN_LOCK_CRATES = _FORBIDDEN_TRANSPORT_CRATES | frozenset({
    'icu_normalizer_data',
    'icu_properties_data',
})
_FORBIDDEN_CORE_CRATES = frozenset({
    'flutter_rust_bridge',
    'tokio',
    'hyper',
    'rustls',
    'reqwest',
    'jni',
    'rusqlite',
    'libsqlite3-sys',
})
_REQUIRED_SQLITE_FLAGS = (
    '-USQLITE_ENABLE_FTS5',
    '-USQLITE_ENABLE_RTREE',
    '-DSQLITE_OMIT_JSON',
    '-DSQLITE_DQS=0',
)
_RETIRED_SQLITE_PUB_PACKAGES = ('sqflite', 'sqflite_common_ffi')
_ANDROID_DISPLAY_FORBIDDEN_RE = re.compile(
    r'\b(?:setSystemUiVisibility|systemUiVisibility|preferredDisplayModeId)\b'
)
_PUBSPEC_FLUTTER_KEY_RE = re.compile(r'^flutter:\s*(?:#.*)?$')
_PUBSPEC_SHADERS_KEY_RE = re.compile(r'^(\s+)shaders:\s*(?:\[(.*)\]\s*)?(?:#.*)?$')


def _semver_tuple(raw: str) -> tuple[int, ...]:
    core = raw.split('-', 1)[0].split('+', 1)[0]
    return tuple(int(part) for part in core.split('.'))


def _strip_comments(src: str, *, kotlin: bool) -> str:
    """Strips `//` and nested `/* ... */` comments while preserving strings."""
    out: list[str] = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if src.startswith('//', i):
            end = src.find('\n', i)
            i = n if end < 0 else end
            continue
        if src.startswith('/*', i):
            i += 2
            depth = 1
            while depth > 0 and i < n:
                if src.startswith('/*', i):
                    depth += 1
                    i += 2
                elif src.startswith('*/', i):
                    depth -= 1
                    i += 2
                else:
                    if src[i] == '\n':
                        out.append('\n')
                    i += 1
            continue
        if c in ('"', "'"):
            if kotlin and c == '"' and src.startswith('"""', i):
                end = src.find('"""', i + 3)
                stop = n if end < 0 else end + 3
                out.append(src[i:stop])
                i = stop
                continue
            if not kotlin and src.startswith(c * 3, i):
                quote = c * 3
            else:
                quote = c
            raw = (not kotlin) and i > 0 and src[i - 1] == 'r'
            j = i + len(quote)
            while j < n and not src.startswith(quote, j):
                j += 2 if (not raw and src[j] == '\\') else 1
            stop = min(n, j + len(quote))
            out.append(src[i:stop])
            i = stop
            continue
        out.append(c)
        i += 1
    return ''.join(out)


def _strip_kotlin_comments(src: str) -> str:
    return _strip_comments(src, kotlin=True)


def check_workflows(repo: Path) -> list[str]:
    errors: list[str] = []
    wf_dir = repo / '.github/workflows'
    if not wf_dir.is_dir():
        return ['REL-17 missing .github/workflows/ directory']

    android_shared_keys: dict[str, set[str]] = {}
    for wf in sorted(wf_dir.glob('*.yml')):
        rel = wf.relative_to(repo).as_posix()
        lines = wf.read_text(encoding='utf-8').splitlines()
        cur_job = ''
        i = 0
        while i < len(lines):
            line = lines[i]
            jm = _JOB_RE.match(line)
            if jm:
                cur_job = jm.group(1)
            um = _USES_RE.match(line)
            if um:
                ref = um.group(1).strip('"\'')
                if not ref.startswith('./') and not ref.startswith('docker://'):
                    if '@' not in ref or not _SHA_RE.fullmatch(ref.split('@', 1)[1]):
                        errors.append(
                            f'REL-17 {rel}:{i + 1}: action not pinned to 40-char SHA: {ref}'
                        )
                if ref.startswith('Swatinem/rust-cache@'):
                    step_indent = len(line) - len(line.lstrip())
                    block: list[str] = []
                    j = i + 1
                    while j < len(lines):
                        nxt = lines[j]
                        if nxt.strip() and not nxt.lstrip().startswith('#'):
                            nxt_indent = len(nxt) - len(nxt.lstrip())
                            if nxt_indent <= step_indent:
                                break
                        block.append(nxt)
                        j += 1
                    block_text = '\n'.join(block)
                    is_host_cargo_job = (
                        (wf.name == 'ci.yml' and cur_job in ('plugin', 'test', 'test-dev'))
                        or (wf.name == 'nightly-matrix.yml' and cur_job == 'matrix')
                    )
                    if not is_host_cargo_job:
                        if '->' not in block_text:
                            errors.append(
                                f'REL-08 {rel}:{i + 1} (job {cur_job}): Swatinem/rust-cache '
                                'must map workspaces with `->` to cargokit target dir'
                            )
                        for bl in block:
                            stripped = bl.strip()
                            if not stripped or stripped.startswith('#'):
                                continue
                            if 'rust/target' in stripped:
                                errors.append(
                                    f'REL-08 {rel}:{i + 1}: rust-cache must not point at rust/target'
                                )
                    sk = re.search(r'^\s*shared-key:\s*([^\s#]+)', block_text, re.M)
                    is_android_release_job = wf.name == 'release.yml' or (
                        wf.name == 'ci.yml'
                        and cur_job in ('android-release', 'android-size')
                    )
                    if is_android_release_job:
                        if not sk:
                            errors.append(
                                f'REL-08 {rel}:{i + 1} (job {cur_job}): Android release '
                                'rust-cache must set shared-key: android'
                            )
                        else:
                            android_shared_keys.setdefault(wf.name, set()).add(
                                sk.group(1)
                            )
            i += 1

    if android_shared_keys:
        all_keys = set().union(*android_shared_keys.values())
        if all_keys != {'android'}:
            errors.append(
                f'REL-08 ci.yml/release.yml Android release jobs must share '
                f'shared-key: android (found {android_shared_keys})'
            )
    return errors


def check_rust_toolchain_and_plugins(repo: Path) -> list[str]:
    errors: list[str] = []
    if not (repo / 'rust-toolchain.toml').is_file():
        errors.append('REL-12 missing root rust-toolchain.toml')

    plugins_dir = repo / 'plugins'
    if plugins_dir.is_dir():
        for nested in sorted(plugins_dir.rglob('rust-toolchain.toml')):
            errors.append(
                f'REL-12 nested rust-toolchain.toml forbidden: {nested.relative_to(repo).as_posix()}'
            )
        for entry in sorted(plugins_dir.iterdir()):
            if entry.is_dir() and not entry.name.startswith('.'):
                if not (entry / 'UPSTREAM.md').is_file():
                    errors.append(
                        f'REL-18 vendored plugin plugins/{entry.name}/ is missing UPSTREAM.md'
                    )
    return errors


def check_rhttp_config(repo: Path) -> list[str]:
    errors: list[str] = []
    gradle = repo / 'plugins/parfait_native/android/build.gradle.kts'
    if gradle.is_file():
        code = _strip_kotlin_comments(gradle.read_text(encoding='utf-8'))
        if 'org.jetbrains.kotlin.android' in code:
            errors.append(
                'RHTTP-04 plugins/parfait_native/android/build.gradle.kts must not '
                'apply org.jetbrains.kotlin.android under AGP 9'
            )
    else:
        errors.append('RHTTP-04 missing plugins/parfait_native/android/build.gradle.kts')

    for rel_toml, forbidden in (
        ('rust/crates/parfait-ffi/Cargo.toml', _FORBIDDEN_TRANSPORT_CRATES),
        ('rust/crates/parfait-net/Cargo.toml', _FORBIDDEN_TRANSPORT_CRATES),
        ('rust/crates/parfait-core/Cargo.toml', _FORBIDDEN_CORE_CRATES),
    ):
        toml_path = repo / rel_toml
        if toml_path.is_file():
            data = tomllib.loads(toml_path.read_text(encoding='utf-8'))
            deps = set((data.get('dependencies') or {}).keys())
            for target_cfg in (data.get('target') or {}).values():
                if isinstance(target_cfg, dict):
                    deps.update((target_cfg.get('dependencies') or {}).keys())
            bad = sorted(deps & forbidden)
            if bad:
                errors.append(
                    f'RHTTP-05 {rel_toml} must not depend on forbidden crates: {", ".join(bad)}'
                )
        else:
            errors.append(f'RHTTP-05 missing {rel_toml}')

    ws_toml = repo / 'rust/Cargo.toml'
    if ws_toml.is_file():
        ws_data = tomllib.loads(ws_toml.read_text(encoding='utf-8'))
        opt = ((ws_data.get('profile') or {}).get('release') or {}).get('opt-level')
        if opt != 3:
            errors.append(
                f'RHTTP-06 rust/Cargo.toml profile.release.opt-level '
                f'must stay 3 (got {opt!r})'
            )
    else:
        errors.append('RHTTP-06 missing rust/Cargo.toml')

    cargo_lock = repo / 'rust/Cargo.lock'
    if cargo_lock.is_file():
        lock = tomllib.loads(cargo_lock.read_text(encoding='utf-8'))
        lock_packages = lock.get('package') or []
        bad_lock = sorted({
            pkg.get('name', '')
            for pkg in lock_packages
            if pkg.get('name') in _FORBIDDEN_LOCK_CRATES
        })
        if bad_lock:
            errors.append(
                f'RHTTP-05 rust/Cargo.lock must not include retired transport bloat: '
                f'{", ".join(bad_lock)}'
            )
        libc_versions = [
            pkg.get('version', '')
            for pkg in lock_packages
            if pkg.get('name') == 'libc'
        ]
        if not libc_versions:
            errors.append('RHTTP-08 libc package not found in rust/Cargo.lock')
        else:
            for ver in libc_versions:
                if _semver_tuple(ver) < _MIN_LIBC:
                    errors.append(
                        f'RHTTP-08 rust/Cargo.lock libc {ver} < 0.2.191 (breaks iOS backtrace build)'
                    )
    else:
        errors.append('RHTTP-08 missing rust/Cargo.lock')
    return errors


def check_markdown_links(repo: Path, tracked_md: list[str] | None = None) -> list[str]:
    errors: list[str] = []
    if tracked_md is None:
        out = subprocess.run(
            ['git', 'ls-files', '*.md'],
            cwd=repo,
            check=True,
            capture_output=True,
            text=True,
        ).stdout.splitlines()
        tracked_md = [
            p for p in out
            if p != 'CHANGELOG.md'
            and not p.startswith('plugins/flutter_inappwebview_android/CHANGELOG')
        ]

    for rel in sorted(tracked_md):
        p = repo / rel
        if not p.is_file():
            continue
        cleaned = _FENCE_RE.sub('', p.read_text(encoding='utf-8', errors='replace'))
        for m in _MD_LINK_RE.finditer(cleaned):
            href = m.group(1)
            if href.startswith(('http://', 'https://', 'mailto:', '#', 'data:')):
                continue
            target_part = href.split('#', 1)[0]
            if not target_part:
                continue
            target = (p.parent / target_part).resolve()
            if not target.exists():
                errors.append(f'DOC-LINKS {rel}: broken local link ({href})')
    return errors


def check_storage_config(repo: Path) -> list[str]:
    errors: list[str] = []
    ws_toml = repo / 'rust/Cargo.toml'
    if ws_toml.is_file():
        ws_data = tomllib.loads(ws_toml.read_text(encoding='utf-8'))
        rusqlite = ((ws_data.get('workspace') or {}).get('dependencies') or {}).get(
            'rusqlite'
        )
        if not isinstance(rusqlite, dict):
            errors.append(
                'SQLITE-01 rust/Cargo.toml [workspace.dependencies].rusqlite '
                'must be an inline table with default-features = false'
            )
        else:
            if rusqlite.get('default-features') is not False:
                errors.append(
                    'SQLITE-01 rust/Cargo.toml rusqlite must set default-features = false'
                )
            feats = rusqlite.get('features') or []
            if 'bundled' not in feats:
                errors.append(
                    'SQLITE-01 rust/Cargo.toml rusqlite must enable feature "bundled"'
                )
            extra = sorted(set(feats) - {'bundled'})
            if extra:
                errors.append(
                    f'SQLITE-01 rust/Cargo.toml rusqlite enables unexpected features: {", ".join(extra)}'
                )
    else:
        errors.append('SQLITE-01 missing rust/Cargo.toml')

    cargo_cfg = repo / '.cargo/config.toml'
    if cargo_cfg.is_file():
        cfg_data = tomllib.loads(cargo_cfg.read_text(encoding='utf-8'))
        raw_flags = (cfg_data.get('env') or {}).get('LIBSQLITE3_FLAGS')
        flags_val = raw_flags.get('value') if isinstance(raw_flags, dict) else raw_flags
        if not isinstance(flags_val, str) or not flags_val.strip():
            errors.append('SQLITE-01 .cargo/config.toml must define [env].LIBSQLITE3_FLAGS')
        else:
            tokens = set(flags_val.split())
            missing_flags = [f for f in _REQUIRED_SQLITE_FLAGS if f not in tokens]
            if missing_flags:
                errors.append(
                    'SQLITE-01 .cargo/config.toml LIBSQLITE3_FLAGS missing: '
                    + ', '.join(missing_flags)
                )
    else:
        errors.append('SQLITE-01 missing .cargo/config.toml')

    pubspec = repo / 'pubspec.yaml'
    if pubspec.is_file():
        pub_text = pubspec.read_text(encoding='utf-8')
        for pkg in _RETIRED_SQLITE_PUB_PACKAGES:
            if re.search(rf'^\s+{re.escape(pkg)}:', pub_text, re.M):
                errors.append(
                    f'SQLITE-01 pubspec.yaml must not depend on retired package {pkg}'
                )
    return errors


def _parse_pubspec_shaders(pub_text: str) -> set[str]:
    lines = pub_text.splitlines()
    entries: set[str] = set()
    in_flutter = False
    i = 0
    while i < len(lines):
        raw = lines[i]
        stripped = raw.strip()
        if not stripped or stripped.startswith('#'):
            i += 1
            continue
        indent = len(raw) - len(raw.lstrip())
        if indent == 0:
            in_flutter = bool(_PUBSPEC_FLUTTER_KEY_RE.match(raw))
            i += 1
            continue
        if in_flutter:
            m = _PUBSPEC_SHADERS_KEY_RE.match(raw)
            if m:
                inline = m.group(2)
                if inline is not None:
                    for part in inline.split(','):
                        val = part.strip().strip('"\'')
                        if val:
                            entries.add(val)
                    i += 1
                    continue
                key_indent = len(m.group(1))
                j = i + 1
                while j < len(lines):
                    item_raw = lines[j]
                    item_stripped = item_raw.strip()
                    if not item_stripped or item_stripped.startswith('#'):
                        j += 1
                        continue
                    if len(item_raw) - len(item_raw.lstrip()) <= key_indent:
                        break
                    if item_stripped.startswith('-'):
                        val = item_stripped[1:].split('#', 1)[0].strip().strip('"\'')
                        if val:
                            entries.add(val)
                    j += 1
                i = j
                continue
        i += 1
    return entries


def check_android_and_shaders(repo: Path) -> list[str]:
    errors: list[str] = []
    android_src = repo / 'android/app/src'
    if android_src.is_dir():
        for src_set in sorted(android_src.iterdir()):
            if not src_set.is_dir() or src_set.name == 'test':
                continue
            kt_dir = src_set / 'kotlin'
            if not kt_dir.is_dir():
                continue
            for kt in sorted(kt_dir.rglob('*.kt')):
                if kt.name == 'DisplayPolicyChannel.kt':
                    continue
                rel = kt.relative_to(repo).as_posix()
                code = _strip_kotlin_comments(kt.read_text(encoding='utf-8'))
                for m in _ANDROID_DISPLAY_FORBIDDEN_RE.finditer(code):
                    errors.append(
                        f'PERF-ANDROID {rel}: forbidden {m.group(0)} outside '
                        'DisplayPolicyChannel.kt'
                    )

    shaders_dir = repo / 'shaders'
    frags = sorted(shaders_dir.glob('*.frag')) if shaders_dir.is_dir() else []
    disk_frags = {frag.relative_to(repo).as_posix(): frag for frag in frags}
    pubspec = repo / 'pubspec.yaml'
    declared = (
        _parse_pubspec_shaders(pubspec.read_text(encoding='utf-8'))
        if pubspec.is_file()
        else set()
    )
    for entry in sorted(declared):
        if entry not in disk_frags and not (repo / entry).is_file():
            errors.append(
                f'SHADERS {entry}: declared in pubspec.yaml shaders: but missing on disk'
            )

    if disk_frags:
        lib_dir = repo / 'lib'
        lib_text = (
            '\n'.join(
                _strip_comments(
                    p.read_text(encoding='utf-8', errors='replace'),
                    kotlin=False,
                )
                for p in sorted(lib_dir.rglob('*.dart'))
            )
            if lib_dir.is_dir()
            else ''
        )
        for rel, frag in disk_frags.items():
            if rel not in declared:
                errors.append(
                    f'SHADERS {rel}: missing from pubspec.yaml shaders:'
                )
            ref_re = re.compile(
                rf'(?<![A-Za-z0-9_.-]){re.escape(frag.name)}(?![A-Za-z0-9_.-])'
            )
            if not ref_re.search(lib_text):
                errors.append(f'SHADERS {rel}: unreferenced in lib/')
    return errors


def run_all(repo: Path, tracked_md: list[str] | None = None) -> list[str]:
    return [
        *check_workflows(repo),
        *check_rust_toolchain_and_plugins(repo),
        *check_rhttp_config(repo),
        *check_storage_config(repo),
        *check_android_and_shaders(repo),
        *check_markdown_links(repo, tracked_md=tracked_md),
    ]


def _self_test() -> int:
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        (tmp / '.github/workflows').mkdir(parents=True)
        (tmp / 'plugins/parfait_native/android').mkdir(parents=True)
        (tmp / 'rust/crates/parfait-ffi').mkdir(parents=True)
        (tmp / 'rust/crates/parfait-net').mkdir(parents=True)
        (tmp / 'rust/crates/parfait-core').mkdir(parents=True)
        (tmp / 'rust-toolchain.toml').write_text('[toolchain]\nchannel = "1.98.0"\n')
        (tmp / 'plugins/parfait_native/UPSTREAM.md').write_text('# upstream\n')
        (tmp / '.github/workflows/ci.yml').write_text(
            'jobs:\n'
            '  android-release:\n'
            '    steps:\n'
            '      - uses: Swatinem/rust-cache@' + 'a' * 40 + ' # v2\n'
            '        with:\n'
            '          workspaces: rust -> ../build/parfait_native/build\n'
            '          shared-key: android\n'
            '  plugin:\n'
            '    steps:\n'
            '      - uses: Swatinem/rust-cache@' + 'a' * 40 + ' # v2\n'
            '        with:\n'
            '          workspaces: rust\n'
        )
        (tmp / 'plugins/parfait_native/android/build.gradle.kts').write_text(
            '// do NOT apply org.jetbrains.kotlin.android\nplugins { id("com.android.library") }\n'
        )
        (tmp / '.cargo').mkdir(parents=True)
        (tmp / '.cargo/config.toml').write_text(
            '[env]\nLIBSQLITE3_FLAGS = "-USQLITE_ENABLE_FTS5 -USQLITE_ENABLE_RTREE -DSQLITE_OMIT_JSON -DSQLITE_DQS=0"\n'
        )
        (tmp / 'pubspec.yaml').write_text(
            'name: parfait\n'
            'dependencies:\n'
            '  path: ^1.9.1\n'
            'flutter: # app config\n'
            '  shaders: # compiled frags\n'
            '    - shaders/liquid_glass.frag\n'
        )
        kt_pkg = tmp / 'android/app/src/main/kotlin/io/example'
        kt_pkg.mkdir(parents=True)
        (kt_pkg / 'DisplayPolicyChannel.kt').write_text(
            'object DisplayPolicyChannel { val x = "preferredDisplayModeId" }\n'
        )
        (kt_pkg / 'MainActivity.kt').write_text(
            '/* outer /* nested */ comment */\n'
            '// Never call setSystemUiVisibility here\n'
            'class MainActivity { val url = "https://example.com"; val ok = 1 }\n'
        )
        (tmp / 'shaders').mkdir()
        (tmp / 'shaders/liquid_glass.frag').write_text('// frag\n')
        (tmp / 'lib').mkdir()
        (tmp / 'lib/glass.dart').write_text(
            "const kShader = 'shaders/liquid_glass.frag';\n"
        )
        (tmp / 'rust/Cargo.toml').write_text(
            '[workspace]\nmembers = ["crates/parfait-core", "crates/parfait-net", "crates/parfait-ffi"]\n\n'
            '[workspace.dependencies]\n'
            'rusqlite = { version = "0.43", default-features = false, features = ["bundled"] }\n\n'
            '[profile.release]\nopt-level = 3\n'
        )
        (tmp / 'rust/crates/parfait-core/Cargo.toml').write_text(
            '[dependencies]\nflate2 = "1.1"\n'
        )
        (tmp / 'rust/crates/parfait-net/Cargo.toml').write_text(
            '[dependencies]\nhyper = "1.12"\n'
        )
        (tmp / 'rust/crates/parfait-ffi/Cargo.toml').write_text(
            '[dependencies]\nparfait-core = { path = "../parfait-core" }\n'
            'parfait-net = { path = "../parfait-net" }\n'
        )
        (tmp / 'rust/Cargo.lock').write_text(
            '[[package]]\nname = "libc"\nversion = "0.2.191"\n'
        )
        (tmp / 'README.md').write_text('[ok](plugins/parfait_native/UPSTREAM.md)\n')

        ok_errs = run_all(tmp, tracked_md=['README.md'])
        assert not ok_errs, f'clean fixture failed: {ok_errs}'

        # Mutate each invariant to verify detection
        (tmp / '.github/workflows/bad.yml').write_text(
            'jobs:\n  build:\n    steps:\n'
            '      - uses: actions/checkout@v4\n'
            '      - uses: Swatinem/rust-cache@' + 'b' * 40 + '\n'
            '        with:\n          workspaces: rust/target\n'
        )
        (tmp / 'plugins/parfait_native/rust-toolchain.toml').write_text('[toolchain]\n')
        (tmp / 'plugins/foo').mkdir()
        (tmp / 'plugins/parfait_native/android/build.gradle.kts').write_text(
            'plugins { id("org.jetbrains.kotlin.android") }\n'
        )
        (tmp / 'rust/Cargo.toml').write_text(
            '[workspace]\nmembers = ["crates/parfait-ffi"]\n\n'
            '[workspace.dependencies]\n'
            'rusqlite = { version = "0.43", features = ["bundled", "modern_sqlite"] }\n\n'
            '[profile.release]\nopt-level = "s"\n'
        )
        (tmp / '.cargo/config.toml').write_text('[env]\nLIBSQLITE3_FLAGS = ""\n')
        (tmp / 'pubspec.yaml').write_text(
            'name: parfait\ndependencies:\n  sqflite: ^2.4.3\n'
        )
        (tmp / 'rust/crates/parfait-ffi/Cargo.toml').write_text(
            '[dependencies]\nreqwest = "0.12"\n'
        )
        (tmp / 'rust/Cargo.lock').write_text(
            '[[package]]\nname = "libc"\nversion = "0.2.190"\n'
            '[[package]]\nname = "jni"\nversion = "0.21.1"\n'
        )
        (tmp / 'README.md').write_text('[broken](missing.md)\n')
        (kt_pkg / 'MainActivity.kt').write_text(
            'class MainActivity { fun bad() { val u = "https://a"; view.systemUiVisibility = 0 } }\n'
        )
        kt_flavor = tmp / 'android/app/src/fdroid/kotlin/io/example'
        kt_flavor.mkdir(parents=True)
        (kt_flavor / 'FlavorUpdater.kt').write_text(
            'class FlavorUpdater { fun bad() { params.preferredDisplayModeId = 1 } }\n'
        )
        (tmp / 'shaders/glass.frag').write_text('// suffix trap\n')
        (tmp / 'shaders/commented.frag').write_text('// comment-only ref\n')
        (tmp / 'lib/commented.dart').write_text('// shaders/commented.frag\n')
        (tmp / 'pubspec.yaml').write_text(
            'name: parfait\n'
            'dependencies:\n'
            '  sqflite: ^2.4.3\n'
            'flutter:\n'
            '  shaders:\n'
            '    - shaders/liquid_glass.frag\n'
            '    - shaders/deleted.frag\n'
        )
        (tmp / 'shaders/unused.frag').write_text('// unused\n')

        (tmp / '.github/workflows/release.yml').write_text(
            'jobs:\n  build-android:\n    steps:\n'
            '      - uses: Swatinem/rust-cache@' + 'c' * 40 + ' # v2\n'
            '        with:\n'
            '          workspaces: rust -> ../build/parfait_native/build\n'
        )
        missing_sk_errs = check_workflows(tmp)
        assert any('must set shared-key: android' in e for e in missing_sk_errs), (
            f'missing shared-key check failed: {missing_sk_errs}'
        )
        (tmp / '.github/workflows/release.yml').unlink()

        bad_errs = run_all(tmp, tracked_md=['README.md'])
        expected_codes = (
            'REL-08', 'REL-12', 'REL-17', 'REL-18',
            'RHTTP-04', 'RHTTP-05', 'RHTTP-06', 'RHTTP-08',
            'SQLITE-01', 'PERF-ANDROID', 'SHADERS', 'DOC-LINKS',
        )
        for code in expected_codes:
            assert any(e.startswith(code) for e in bad_errs), (
                f'missing expected {code} in {bad_errs}'
            )
        for needle in (
            'MainActivity.kt: forbidden systemUiVisibility',
            'fdroid/kotlin/io/example/FlavorUpdater.kt: forbidden preferredDisplayModeId',
            'SHADERS shaders/deleted.frag: declared in pubspec.yaml shaders: but missing on disk',
            'SHADERS shaders/glass.frag: unreferenced in lib/',
            'SHADERS shaders/commented.frag: unreferenced in lib/',
        ):
            assert any(needle in e for e in bad_errs), (
                f'missing expected detail {needle!r} in {bad_errs}'
            )
        # Also verify flow-style YAML `shaders: [...]` is parsed accurately.
        assert _parse_pubspec_shaders('flutter:\n  shaders: [shaders/a.frag, "shaders/b.frag"]\n') == {
            'shaders/a.frag',
            'shaders/b.frag',
        }, 'flow-style pubspec shaders parsing failed'
        # Also verify stale pubspec shader entry is caught when 0 .frag files exist.
        for frag in (tmp / 'shaders').glob('*.frag'):
            frag.unlink()
        empty_frags_errs = check_android_and_shaders(tmp)
        assert any('shaders/deleted.frag' in e and 'missing on disk' in e for e in empty_frags_errs), (
            f'empty shaders/ stale pubspec check failed: {empty_frags_errs}'
        )
    print(f'check_repo_invariants self-test passed (clean + {len(expected_codes)} failure checks)')
    return 0


def main(argv: list[str]) -> int:
    if '--self-test' in argv:
        return _self_test()
    errors = run_all(REPO)
    if errors:
        for err in errors:
            print(f'error: {err}', file=sys.stderr)
        return 1
    print(
        'check_repo_invariants: ok '
        '(REL-08/12/17/18, RHTTP-04/05/06/08, SQLITE-01, PERF-ANDROID, SHADERS, DOC-LINKS)'
    )
    return 0


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
