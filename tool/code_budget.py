#!/usr/bin/env python3
"""Anti-regression code budget & hygiene ratchets for lib/ (spec QUAL-08).

Zero-dependency Python stdlib scanner (~0.5s full-repo) combining one advisory
growth review signal and two hard structural ratchets configured in
`tool/code_budget.json` (only the user raises ceilings), plus informational
total/per-domain `lib/` code-line telemetry:
1. Non-`feat` net `lib/` growth advisory (`--base REF`, token-equivalent lines,
   format-invariant, never blocks):
   - Warns above `non_feat_net_lib_warn` (+250 eqL) with Top-5 net-growing files
     and a review-once trimming prompt (never golf).
   - GitHub PR: warns when `head_ref != dev` and title starts with `fix|perf|refactor|chore`.
   - Push to `dev`: warns when HEAD subject merges or prefixes `fix|perf|refactor|chore`.
   - Local: warns on all branches above threshold.
2. 60-token normalized weak-clone ratio ratchet (`$ID`/`$STR`/`$NUM` + comment/directive strip).
3. Zero-reference ARB l10n key guard + unreachable/orphan `lib/` Dart file guard.
"""

from __future__ import annotations

import argparse
import difflib
import json
import os
import posixpath
import re
import subprocess
import sys
import tempfile
import time
from collections import defaultdict, deque
from dataclasses import dataclass
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
BUDGET_REL = 'tool/code_budget.json'
ARB_REL = 'lib/l10n/app_en.arb'

GEN_L10N_RE = re.compile(
    r'lib/l10n/app_localizations(?:_[a-z]{2,3}(?:_[a-zA-Z]{2,4})*)?\.dart$'
)
PKG_NAME_RE = re.compile(r'^name:\s*(\S+)', re.MULTILINE)
NON_FEAT_TYPES = ('fix', 'perf', 'refactor', 'chore')
NON_FEAT_TITLE_RE = re.compile(r'^(?:fix|perf|refactor|chore)(?:\([^)]+\))?!?:\s', re.IGNORECASE)
NON_FEAT_MERGE_RE = re.compile(
    r"^Merge (?:(?:remote-tracking )?branch '(?:origin/)?|"
    r"pull request #\d+ from [^/\s]+/)?(?:origin/)?(fix|perf|refactor|chore)/",
    re.IGNORECASE,
)

# Dart delimiter-jump regexes supporting nested `${...}` interpolations & nested `/* ... */`.
CODE_DELIM_RE = re.compile(rb"//|/\*|r'''|r\"\"\"|r'|r\"|'''|\"\"\"|'|\"" )
INTERP_DELIM_RE = re.compile(rb"//|/\*|r'''|r\"\"\"|r'|r\"|'''|\"\"\"|'|\"" rb"|\{|\}")
BLOCK_DELIM_RE = re.compile(rb'/\*|\*/')
STR_STEP_RE = {
    b"'": re.compile(rb"\\[\s\S]|'|\$\{"),
    b'"': re.compile(rb'\\[\s\S]|"|\$\{'),
    b"'''": re.compile(rb"\\[\s\S]|'''|\$\{"),
    b'"""': re.compile(rb'\\[\s\S]|"""|\$\{'),
}

DIRECTIVE_STMT_RE = re.compile(
    rb'''^[ \t]*(import|export|part)[ \t]+(?=r?['"])([^;]+);''',
    re.MULTILINE,
)
CLEAN_DIR_RE = re.compile(
    rb'^[ \t]*(?:(?:import|export|part)[ \t]+\$S[^;]*'
    rb'|part[ \t]+of[ \t]+(?:\$S|[A-Za-z_][A-Za-z0-9_.]*)[ \t]*'
    rb'|library(?:[ \t]+[A-Za-z_][A-Za-z0-9_.]*)?[ \t]*);',
    re.MULTILINE,
)
QUOTED_URI_RE = re.compile(rb"""['"]([^'"]+)['"]""")
GEN_DECL_RE = re.compile(
    rb'^(?:abstract\s+)?(?:class|enum|mixin|extension|typedef)\b|^(?:String|void)\s+',
    re.MULTILINE,
)
DOT_IDENT_RE = re.compile(rb'\.\s*([A-Za-z_][A-Za-z0-9_]*)')
IDENT_ONLY_RE = re.compile(rb'^[A-Za-z_][A-Za-z0-9_]*$')
TOKEN_RE = re.compile(
    rb'0[xX][0-9A-Fa-f_]+'
    rb'|(?:[0-9][0-9_]*(?:\.[0-9][0-9_]*)?|\.[0-9][0-9_]*)(?:[eE][+-]?[0-9][0-9_]*)?'
    rb'|[A-Za-z_][A-Za-z0-9_]*|\$S|=>|[^\sA-Za-z0-9_$]'
)

DART_KEYWORDS = (
    b'abstract', b'as', b'assert', b'async', b'await', b'base', b'break', b'case',
    b'catch', b'class', b'const', b'continue', b'covariant', b'default', b'deferred',
    b'do', b'dynamic', b'else', b'enum', b'export', b'extends', b'extension',
    b'external', b'factory', b'false', b'final', b'finally', b'for', b'Function',
    b'get', b'hide', b'if', b'implements', b'import', b'in', b'interface', b'is',
    b'late', b'library', b'mixin', b'new', b'null', b'of', b'on', b'operator', b'part',
    b'required', b'rethrow', b'return', b'sealed', b'set', b'show', b'static', b'super',
    b'switch', b'sync', b'this', b'throw', b'true', b'try', b'typedef', b'var',
    b'void', b'when', b'while', b'with', b'yield',
)
BASE_SYMBOLS: dict[bytes, int] = {b'$ID': 1, b'$S': 2, b'$N': 3}
for _tok in (*DART_KEYWORDS, b'=>', *(bytes([c]) for c in b'{}()[];,.:?+-*/%<>=!&|^~@#')):
    BASE_SYMBOLS[_tok] = len(BASE_SYMBOLS) + 1
ANCHOR_RE = re.compile(
    b'[' + b''.join(
        re.escape(bytes([BASE_SYMBOLS[t]])) for t in (b';', b'{', b'}', b'=>', b'return')
    ) + b']'
)


class _TokenEncoder(dict):
    def __init__(self, base: dict[bytes, int]) -> None:
        super().__init__(base)
        self._next_id = len(base) + 1

    def __missing__(self, key: bytes) -> int:
        c0 = key[0]
        if 48 <= c0 <= 57:
            val = 3  # $NUM
        elif (65 <= c0 <= 90) or (97 <= c0 <= 122) or c0 == 95:
            val = 1  # $ID
        else:
            val = min(self._next_id, 250)
            if self._next_id < 250:
                self._next_id += 1
        self[key] = val
        return val


def is_generated_lib(rel: str) -> bool:
    return (
        bool(GEN_L10N_RE.fullmatch(rel))
        or rel in ('lib/l10n/lookup.dart', 'lib/app/icons/app_icons.dart')
        or rel.endswith(('.g.dart', '.freezed.dart'))
        or '/rust_generated/' in rel
    )


def domain_of(rel: str) -> str:
    for prefix in ('lib/app', 'lib/core', 'lib/features'):
        if rel.startswith(prefix + '/'):
            return prefix
    return 'lib/other'


def is_code_line(line: bytes) -> bool:
    s = line.lstrip()
    return bool(s) and not s.startswith(b'//')


def count_code_lines(data: bytes) -> int:
    total = 0
    for line in data.splitlines():
        s = line.lstrip()
        if s and not s.startswith(b'//'):
            total += 1
    return total


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ['git', '-c', 'core.quotepath=false', *args],
        cwd=repo, check=True, capture_output=True, text=True,
    ).stdout


def read_package_name(repo: Path) -> str:
    pubspec = repo / 'pubspec.yaml'
    if not pubspec.is_file():
        return 'parfait'
    m = PKG_NAME_RE.search(pubspec.read_text(encoding='utf-8'))
    return m.group(1) if m else 'parfait'


def resolve_dart_uri(from_file: str, uri: str, pkg: str) -> str | None:
    prefix = f'package:{pkg}/'
    if uri.startswith(prefix):
        return posixpath.normpath('lib/' + uri[len(prefix):])
    if uri.startswith(('package:', 'dart:')):
        return None
    resolved = posixpath.normpath(posixpath.join(posixpath.dirname(from_file), uri))
    return None if (resolved == '..' or resolved.startswith('../')) else resolved


def list_lib_dart_files(repo: Path) -> list[str]:
    listed = git(repo, 'ls-files', '--cached', '--others', '--exclude-standard', '--', 'lib/').splitlines()
    return sorted(p for p in listed if p.endswith('.dart'))


DEFAULT_TOKENS_PER_EQUIV_LINE = 6
STOP_GOLFING_HINT = (
    'Advisory only (does not block): review the top files once and trim genuinely '
    'redundant logic or helpers where worthwhile — never shorten names, compress '
    'formatting, or drop valid assertions to game line counts.'
)


@dataclass(frozen=True)
class FileDelta:
    path: str
    net_tokens: int
    added_tokens: int
    net_equiv: int
    added_equiv: int
    raw_net_lines: int


def dart_code_tokens(raw: bytes) -> list[bytes]:
    """Format-invariant Dart code tokens (strips comments, normalizes strings, ignores commas)."""
    if not raw:
        return []
    clean, _ = _scan_dart_source(raw, None)
    return [tok for tok in TOKEN_RE.findall(clean) if tok != b',']


def tokens_to_equiv_lines(tokens: int, tokens_per_equiv_line: int = DEFAULT_TOKENS_PER_EQUIV_LINE) -> int:
    """Convert signed token count to signed equivalent lines symmetrically around 0."""
    unit = max(1, int(tokens_per_equiv_line))
    if tokens >= 0:
        return (tokens + unit // 2) // unit
    return -((-tokens + unit // 2) // unit)


def gross_added_tokens(old_tokens: list[bytes], new_tokens: list[bytes]) -> int:
    if not new_tokens:
        return 0
    if not old_tokens:
        return len(new_tokens)
    if old_tokens == new_tokens:
        return 0
    sm = difflib.SequenceMatcher(None, old_tokens, new_tokens, autojunk=False)
    return sum(j2 - j1 for tag, _i1, _i2, j1, j2 in sm.get_opcodes() if tag in ('insert', 'replace'))


def read_git_blobs(repo: Path, ref: str, paths: list[str]) -> dict[str, bytes]:
    if not paths:
        return {}
    query = ''.join(f'{ref}:{p}\n' for p in paths).encode('utf-8')
    out = subprocess.run(
        ['git', '-c', 'core.quotepath=false', 'cat-file', '--batch'],
        cwd=repo, input=query, check=True, capture_output=True,
    ).stdout
    blobs: dict[str, bytes] = {}
    pos = 0
    for p in paths:
        nl = out.index(b'\n', pos)
        header = out[pos:nl]
        pos = nl + 1
        if header.endswith(b' missing'):
            blobs[p] = b''
            continue
        size = int(header.rsplit(b' ', 1)[1])
        blobs[p] = out[pos : pos + size]
        pos += size + 1
    return blobs


def diff_dart_files(
    repo: Path,
    base_ref: str,
    root: str,
    *,
    exclude_fn=None,
    tokens_per_equiv_line: int = DEFAULT_TOKENS_PER_EQUIV_LINE,
) -> list[FileDelta]:
    """Per-file token-equivalent and raw-line deltas between [base_ref] and working tree."""
    changed = git(repo, 'diff', '--name-only', '--no-renames', base_ref, '--', f'{root}/').splitlines()
    untracked = git(repo, 'ls-files', '--others', '--exclude-standard', '--', f'{root}/').splitlines()
    paths = sorted({
        p for p in (*changed, *untracked)
        if p.endswith('.dart') and (exclude_fn is None or not exclude_fn(p))
    })
    if not paths:
        return []
    old_blobs = read_git_blobs(repo, base_ref, paths)
    deltas: list[FileDelta] = []
    for p in paths:
        old_raw = old_blobs.get(p, b'')
        fp = repo / p
        new_raw = fp.read_bytes() if fp.is_file() else b''
        old_toks = dart_code_tokens(old_raw)
        new_toks = dart_code_tokens(new_raw)
        net_tok = len(new_toks) - len(old_toks)
        add_tok = gross_added_tokens(old_toks, new_toks)
        raw_net = count_code_lines(new_raw) - count_code_lines(old_raw)
        if net_tok != 0 or add_tok != 0 or raw_net != 0:
            deltas.append(FileDelta(
                path=p,
                net_tokens=net_tok,
                added_tokens=add_tok,
                net_equiv=tokens_to_equiv_lines(net_tok, tokens_per_equiv_line),
                added_equiv=tokens_to_equiv_lines(add_tok, tokens_per_equiv_line),
                raw_net_lines=raw_net,
            ))
    return deltas


def format_top_file_deltas(deltas: list[FileDelta] | tuple[FileDelta, ...], limit: int = 5) -> str:
    growing = sorted((d for d in deltas if d.net_tokens > 0), key=lambda d: (-d.net_tokens, d.path))
    if not growing:
        return ''
    return '; '.join(
        f'{d.path} ({d.net_equiv:+} eqL / {d.raw_net_lines:+}L)' for d in growing[:limit]
    )


def net_lib_code_lines(repo: Path, base_ref: str) -> int:
    deltas = diff_dart_files(repo, base_ref, 'lib', exclude_fn=is_generated_lib)
    return sum(d.raw_net_lines for d in deltas)


def _skip_block_comment(raw: bytes, pos: int) -> int:
    """Advance past a possibly-nested Dart `/* ... */` block comment."""
    depth = 1
    cur = pos
    n = len(raw)
    while cur < n and depth > 0:
        m = BLOCK_DELIM_RE.search(raw, cur)
        if m is None:
            return n
        depth += 1 if m.group(0) == b'/*' else -1
        cur = m.end()
    return cur


def _scan_string_end(raw: bytes, pos: int, quote: bytes, arb_refs: set[bytes] | None) -> int:
    """Advance past a non-raw Dart string literal, tracking nested `${...}` expressions."""
    step_re = STR_STEP_RE[quote]
    n = len(raw)
    cur = pos
    has_interp = False
    while cur < n:
        m = step_re.search(raw, cur)
        if m is None:
            return n
        tok = m.group(0)
        if tok == quote:
            if not has_interp and arb_refs is not None:
                inner = raw[pos:m.start()]
                if IDENT_ONLY_RE.fullmatch(inner):
                    arb_refs.add(inner)
            return m.end()
        if tok == b'${':
            has_interp = True
            cur = _scan_interp_expr(raw, m.end(), arb_refs)
        else:
            cur = m.end()
    return n


def _scan_interp_expr(raw: bytes, pos: int, arb_refs: set[bytes] | None) -> int:
    """Advance past a `${ ... }` Dart interpolation expression, collecting ARB refs."""
    n = len(raw)
    depth = 1
    cur = pos
    code_chunks: list[bytes] = []
    while cur < n and depth > 0:
        m = INTERP_DELIM_RE.search(raw, cur)
        if m is None:
            code_chunks.append(raw[cur:])
            return n
        code_chunks.append(raw[cur:m.start()])
        tok = m.group(0)
        end = m.end()
        if tok == b'{':
            depth += 1
            cur = end
        elif tok == b'}':
            depth -= 1
            cur = end
        elif tok == b'//':
            nl = raw.find(b'\n', end)
            cur = n if nl == -1 else nl + 1
        elif tok == b'/*':
            cur = _skip_block_comment(raw, end)
        elif tok.startswith(b'r'):
            q = tok[1:]
            close = raw.find(q, end)
            if close == -1:
                cur = n
            else:
                if arb_refs is not None:
                    inner = raw[end:close]
                    if IDENT_ONLY_RE.fullmatch(inner):
                        arb_refs.add(inner)
                cur = close + len(q)
        else:
            cur = _scan_string_end(raw, end, tok, arb_refs)
    if arb_refs is not None and code_chunks:
        arb_refs.update(DOT_IDENT_RE.findall(b' '.join(code_chunks)))
    return cur


def _scan_dart_source(raw: bytes, arb_refs: set[bytes] | None) -> tuple[bytes, bytes]:
    """Return `(cleaned, dir_src)` with accurate comments, raw/multiline strings, and `${...}`.

    `cleaned` replaces all comments with spaces and all string literals with `$S`.
    `dir_src` strips all comments and replaces multiline/interpolated strings with `$S`
    while keeping plain single-line strings intact for directive URI extraction.
    """
    n = len(raw)
    cur = 0
    clean_parts: list[bytes] = []
    dir_parts: list[bytes] = []
    while cur < n:
        m = CODE_DELIM_RE.search(raw, cur)
        if m is None:
            tail = raw[cur:]
            clean_parts.append(tail)
            dir_parts.append(tail)
            break
        chunk = raw[cur:m.start()]
        clean_parts.append(chunk)
        dir_parts.append(chunk)
        tok = m.group(0)
        end = m.end()
        if tok == b'//':
            nl = raw.find(b'\n', end)
            clean_parts.append(b' ')
            dir_parts.append(b' ')
            cur = n if nl == -1 else nl
        elif tok == b'/*':
            clean_parts.append(b' ')
            dir_parts.append(b' ')
            cur = _skip_block_comment(raw, end)
        elif tok.startswith(b'r'):
            q = tok[1:]
            close = raw.find(q, end)
            str_end = n if close == -1 else close + len(q)
            inner = raw[end:close] if close != -1 else b''
            if arb_refs is not None and IDENT_ONLY_RE.fullmatch(inner):
                arb_refs.add(inner)
            clean_parts.append(b' $S ')
            dir_parts.append(
                raw[m.start():str_end] if len(q) == 1 and b'\n' not in inner else b' $S '
            )
            cur = str_end
        else:
            str_end = _scan_string_end(raw, end, tok, arb_refs)
            lit = raw[m.start():str_end]
            clean_parts.append(b' $S ')
            dir_parts.append(
                lit if len(tok) == 1 and b'\n' not in lit and b'${' not in lit else b' $S '
            )
            cur = str_end
    return b''.join(clean_parts), b''.join(dir_parts)


def _extract_directives(rel: str, dir_src: bytes, pkg: str) -> list[str]:
    targets: list[str] = []
    for m in DIRECTIVE_STMT_RE.finditer(dir_src):
        kind, body = m.group(1), m.group(2)
        uris = QUOTED_URI_RE.findall(body)
        if kind == b'part':
            uris = uris[:1]
        for uri in uris:
            target = resolve_dart_uri(rel, uri.decode('utf-8', errors='ignore'), pkg)
            if target and target != rel:
                targets.append(target)
    return targets


@dataclass(frozen=True)
class ScanMetrics:
    domains: dict[str, int]
    total_lib_lines: int
    total_tokens: int
    dup_tokens: int
    weak_clone_pct: float
    top_clone_pairs: list[tuple[int, str, str]]
    unused_arb_keys: list[str]
    orphan_lib_files: list[str]
    elapsed_sec: float


def scan_repo(repo: Path, *, clone_window: int, entrypoints: tuple[str, ...]) -> ScanMetrics:
    t0 = time.perf_counter()
    pkg = read_package_name(repo)
    all_dart = list_lib_dart_files(repo)

    domains = {'lib/app': 0, 'lib/core': 0, 'lib/features': 0, 'lib/other': 0}
    edges: dict[str, list[str]] = {}
    arb_refs: set[bytes] = set()
    encode_tok = _TokenEncoder(BASE_SYMBOLS).__getitem__
    hand_rels: list[str] = []
    streams: list[bytes] = []
    total_tokens = 0

    for rel in all_dart:
        full = repo / rel
        try:
            raw = full.read_bytes()
        except FileNotFoundError:
            continue
        if is_generated_lib(rel):
            # Directives in Dart must precede all declarations; skip scanning huge
            # generated bodies (e.g., app_localizations_*.dart string tables).
            decl = GEN_DECL_RE.search(raw)
            prefix = raw[:decl.start()] if decl else raw
            _, dir_src = _scan_dart_source(prefix, None)
            edges[rel] = _extract_directives(rel, dir_src, pkg)
            continue

        domains[domain_of(rel)] += count_code_lines(raw)
        cleaned, dir_src = _scan_dart_source(raw, arb_refs)
        edges[rel] = _extract_directives(rel, dir_src, pkg)
        arb_refs.update(DOT_IDENT_RE.findall(cleaned))

        body = CLEAN_DIR_RE.sub(b' ', cleaned)
        stream = bytes(map(encode_tok, TOKEN_RE.findall(body)))
        hand_rels.append(rel)
        streams.append(stream)
        total_tokens += len(stream)

    # Weak-clone scan: 60-token sliding window anchored at statement/block boundaries.
    seen: dict[bytes, tuple[int, int]] = {}
    dups: dict[bytes, list[tuple[int, int]]] = defaultdict(list)
    for fidx, stream in enumerate(streams):
        if len(stream) < clone_window:
            continue
        limit = len(stream) - clone_window + 1
        for m in ANCHOR_RE.finditer(stream, 0, limit):
            pos = m.start()
            win = stream[pos:pos + clone_window]
            prev = seen.get(win)
            if prev is None:
                seen[win] = (fidx, pos)
            elif prev[0] != fidx or pos - prev[1] >= clone_window:
                dups[win].append((fidx, pos))

    intervals: list[list[tuple[int, int]]] = [[] for _ in streams]
    pair_counts: dict[tuple[int, int], int] = defaultdict(int)
    for win, others in dups.items():
        p0 = seen[win]
        intervals[p0[0]].append((p0[1], p0[1] + clone_window))
        fset = {p0[0]}
        for fidx, pos in others:
            intervals[fidx].append((pos, pos + clone_window))
            fset.add(fidx)
        fl = sorted(fset)
        pair_counts[(fl[0], fl[1] if len(fl) > 1 else fl[0])] += 1

    dup_tokens = 0
    for ivs in intervals:
        if not ivs:
            continue
        ivs.sort()
        s, e = ivs[0]
        for ns, ne in ivs[1:]:
            if ns <= e:
                e = max(e, ne)
            else:
                dup_tokens += e - s
                s, e = ns, ne
        dup_tokens += e - s

    weak_clone_pct = (dup_tokens / total_tokens * 100.0) if total_tokens else 0.0
    top_pairs = [
        (cnt, hand_rels[f1], hand_rels[f2])
        for (f1, f2), cnt in sorted(pair_counts.items(), key=lambda kv: -kv[1])[:5]
    ]

    arb_path = repo / ARB_REL
    unused_arb: list[str] = []
    if arb_path.is_file():
        arb_data = json.loads(arb_path.read_text(encoding='utf-8'))
        unused_arb = [k for k in arb_data if not k.startswith('@') and k.encode('utf-8') not in arb_refs]

    roots = [ep for ep in entrypoints if ep in edges]
    reachable = set(roots)
    queue: deque[str] = deque(roots)
    while queue:
        cur = queue.popleft()
        for nxt in edges.get(cur, ()):
            if nxt in edges and nxt not in reachable:
                reachable.add(nxt)
                queue.append(nxt)
    orphans = [rel for rel in hand_rels if rel not in reachable]

    return ScanMetrics(
        domains=domains,
        total_lib_lines=sum(domains.values()),
        total_tokens=total_tokens,
        dup_tokens=dup_tokens,
        weak_clone_pct=weak_clone_pct,
        top_clone_pairs=top_pairs,
        unused_arb_keys=unused_arb,
        orphan_lib_files=orphans,
        elapsed_sec=time.perf_counter() - t0,
    )


@dataclass(frozen=True)
class NetGrowthDecision:
    mode: str  # 'warn' | 'exempt'
    reason: str
    net_lib: int
    warn_limit: int
    net_tokens: int = 0
    raw_net_lines: int = 0
    top_files: tuple[FileDelta, ...] = ()

    @property
    def warned(self) -> bool:
        return self.mode != 'exempt' and self.net_lib > self.warn_limit


def resolve_event(
    repo: Path, *, event: str, branch: str | None, head_ref: str | None,
    pr_title: str | None, commit_subject: str | None,
) -> tuple[str, str, str, str]:
    if event == 'auto':
        gh_ev, gh_ref = os.environ.get('GITHUB_EVENT_NAME', ''), os.environ.get('GITHUB_REF', '')
        if gh_ev == 'pull_request':
            event = 'pr'
        elif gh_ev == 'push' and gh_ref == 'refs/heads/dev':
            event = 'dev_push'
        elif os.environ.get('GITHUB_ACTIONS') == 'true':
            event = 'other_ci'
        else:
            event = 'local'
    if event == 'pr':
        hr = head_ref if head_ref is not None else (os.environ.get('PR_HEAD_REF') or os.environ.get('GITHUB_HEAD_REF', ''))
        title = pr_title if pr_title is not None else os.environ.get('PR_TITLE', '')
        return ('pr', '', hr.strip(), title.strip())
    if event == 'dev_push':
        subj = commit_subject.strip() if commit_subject is not None else git(repo, 'log', '-1', '--format=%s', 'HEAD').strip()
        return ('dev_push', 'dev', '', subj)
    if event == 'local':
        if branch is not None:
            return ('local', branch.strip(), '', '')
        p = subprocess.run(['git', 'symbolic-ref', '--quiet', '--short', 'HEAD'], cwd=repo, capture_output=True, text=True)
        return ('local', p.stdout.strip() if p.returncode == 0 else '', '', '')
    return ('other_ci', '', '', '')


def evaluate_net_growth(
    *, event_kind: str, branch: str, head_ref: str, title_or_subject: str,
    net_lib: int, warn_limit: int,
    net_tokens: int = 0, raw_net_lines: int = 0, top_files: tuple[FileDelta, ...] = (),
) -> NetGrowthDecision:
    kw = dict(net_lib=net_lib, warn_limit=warn_limit, net_tokens=net_tokens, raw_net_lines=raw_net_lines, top_files=top_files)
    if event_kind == 'pr':
        if head_ref == 'dev':
            return NetGrowthDecision('exempt', 'dev -> main milestone PR', **kw)
        if NON_FEAT_TITLE_RE.match(title_or_subject):
            return NetGrowthDecision('warn', f'non-feat PR ({head_ref or "unknown"}: {title_or_subject})', **kw)
        return NetGrowthDecision('exempt', f'PR title not fix/perf/refactor/chore ({head_ref or "unknown"})', **kw)
    if event_kind == 'dev_push':
        if NON_FEAT_MERGE_RE.match(title_or_subject) or NON_FEAT_TITLE_RE.match(title_or_subject):
            return NetGrowthDecision('warn', f'dev push non-feat commit ({title_or_subject})', **kw)
        return NetGrowthDecision('exempt', f'dev push not fix/perf/refactor/chore ({title_or_subject})', **kw)
    if event_kind == 'local':
        if any(branch.startswith(f'{t}/') for t in NON_FEAT_TYPES):
            return NetGrowthDecision('warn', f'local non-feat branch ({branch})', **kw)
        return NetGrowthDecision('warn', f'local branch ({branch or "detached HEAD"})', **kw)
    return NetGrowthDecision('exempt', 'non-gated CI event', **kw)


def annotate(level: str, message: str) -> None:
    if os.environ.get('GITHUB_ACTIONS') == 'true':
        print(f'::{level}::{message}')
    else:
        print(f'{level}: {message}', file=sys.stderr)


def check_repo(
    repo: Path, *, base_ref: str | None = None, event: str = 'auto',
    branch: str | None = None, head_ref: str | None = None,
    pr_title: str | None = None, commit_subject: str | None = None,
) -> tuple[list[str], list[str], list[str], list[str]]:
    budget = json.loads((repo / BUDGET_REL).read_text(encoding='utf-8'))
    clone_window = int(budget['clone_window_tokens'])
    max_clone_pct = float(budget['max_weak_clone_pct'])
    max_unused_arb = int(budget['max_unused_arb_keys'])
    max_orphans = int(budget['max_orphan_lib_files'])
    non_feat_warn = int(budget.get('non_feat_net_lib_warn', budget.get('non_feat_net_lib_max', 250)))
    tok_per_eq = int(budget.get('tokens_per_equiv_line', DEFAULT_TOKENS_PER_EQUIV_LINE))
    entrypoints = tuple(budget.get('entrypoints', ['lib/main.dart', 'lib/main_dev.dart']))

    m = scan_repo(repo, clone_window=clone_window, entrypoints=entrypoints)
    warnings: list[str] = []
    errors: list[str] = []
    notes: list[str] = []

    decision: NetGrowthDecision | None = None
    if base_ref:
        ek, br, hr, subj = resolve_event(
            repo, event=event, branch=branch, head_ref=head_ref,
            pr_title=pr_title, commit_subject=commit_subject,
        )
        deltas = diff_dart_files(
            repo, base_ref, 'lib', exclude_fn=is_generated_lib, tokens_per_equiv_line=tok_per_eq
        )
        net_tok = sum(d.net_tokens for d in deltas)
        net_eq = tokens_to_equiv_lines(net_tok, tok_per_eq)
        raw_net = sum(d.raw_net_lines for d in deltas)
        top_sorted = tuple(sorted((d for d in deltas if d.net_tokens > 0), key=lambda d: (-d.net_tokens, d.path))[:5])
        decision = evaluate_net_growth(
            event_kind=ek, branch=br, head_ref=hr, title_or_subject=subj,
            net_lib=net_eq, warn_limit=non_feat_warn,
            net_tokens=net_tok, raw_net_lines=raw_net, top_files=top_sorted,
        )
        top_str = format_top_file_deltas(top_sorted)
        top_part = f' Top files: {top_str}.' if top_str else ''
        if decision.warned:
            warnings.append(
                f'QUAL-08 net lib/ growth is {decision.net_lib:+,} eqL ({decision.net_tokens:+,} tok, '
                f'{decision.raw_net_lines:+,} rawL) against {base_ref} '
                f'(advisory warn +{decision.warn_limit:,}) on {decision.reason}.'
                f'{top_part} {STOP_GOLFING_HINT}'
            )

    if m.weak_clone_pct > max_clone_pct:
        top = '; '.join(
            f'{a} <-> {b} ({c})' if a != b else f'{a} (intra, {c})' for c, a, b in m.top_clone_pairs
        )
        errors.append(
            f'QUAL-08 weak-clone ratio is {m.weak_clone_pct:.2f}%, above ceiling {max_clone_pct:.2f}% '
            f'({m.dup_tokens:,}/{m.total_tokens:,} tokens, {clone_window}-tok). Top: {top}'
        )
    elif max_clone_pct - m.weak_clone_pct >= 0.15:
        notes.append(f'weak clones {m.weak_clone_pct:.2f}%/{max_clone_pct:.2f}%')

    if len(m.unused_arb_keys) > max_unused_arb:
        sample = ', '.join(m.unused_arb_keys[:25])
        more = f' (+{len(m.unused_arb_keys) - 25} more)' if len(m.unused_arb_keys) > 25 else ''
        errors.append(f'QUAL-08 {len(m.unused_arb_keys)} zero-reference ARB keys (ceiling {max_unused_arb}): {sample}{more}')
    elif len(m.unused_arb_keys) < max_unused_arb:
        notes.append(f'unused ARB {len(m.unused_arb_keys)}/{max_unused_arb}')

    if len(m.orphan_lib_files) > max_orphans:
        errors.append(
            f'QUAL-08 {len(m.orphan_lib_files)} unreachable lib/ Dart files '
            f'(ceiling {max_orphans}): {", ".join(m.orphan_lib_files[:20])}'
        )
    elif len(m.orphan_lib_files) < max_orphans:
        notes.append(f'orphan lib/ files {len(m.orphan_lib_files)}/{max_orphans}')

    dom_str = ', '.join(
        f'{d} {m.domains.get(d, 0):,}' for d in ('lib/app', 'lib/core', 'lib/features', 'lib/other')
    )
    log = [
        f'lib/ code lines ({m.total_lib_lines:,}): {dom_str} (info)',
        f'weak clones ({clone_window}-tok): {m.weak_clone_pct:.2f}% / {max_clone_pct:.2f}% ({m.dup_tokens:,}/{m.total_tokens:,})',
        f'unused ARB keys: {len(m.unused_arb_keys)}/{max_unused_arb}; '
        f'orphan lib/ files: {len(m.orphan_lib_files)}/{max_orphans}; scan {m.elapsed_sec:.3f}s',
    ]
    summary = [
        '### Code budget (QUAL-08)', '', '| Metric | Current | Ceiling | Status |', '|---|---:|---:|---|',
        f'| `lib/` code lines (total) | {m.total_lib_lines:,} | — | info ({dom_str}) |',
        f'| Weak clones ({clone_window}-tok) | {m.weak_clone_pct:.2f}% | {max_clone_pct:.2f}% | {"OVER" if m.weak_clone_pct > max_clone_pct else "ok"} |',
        f'| Zero-ref ARB keys | {len(m.unused_arb_keys)} | {max_unused_arb} | {"OVER" if len(m.unused_arb_keys) > max_unused_arb else "ok"} |',
        f'| Orphan `lib/` files | {len(m.orphan_lib_files)} | {max_orphans} | {"OVER" if len(m.orphan_lib_files) > max_orphans else "ok"} |',
    ]
    if decision is not None:
        if decision.mode == 'exempt':
            st = 'exempt'
        elif decision.warned:
            st = 'WARN (advisory)'
        else:
            st = 'ok'
        safe_reason = decision.reason.replace('|', '\\|')
        log.append(
            f'net lib/ vs {base_ref}: {decision.net_lib:+,} eqL ({decision.net_tokens:+,} tok, '
            f'{decision.raw_net_lines:+,} rawL; advisory warn +{decision.warn_limit:,}; {st}: {decision.reason})'
        )
        if decision.top_files and decision.warned:
            log.append('top net lib/ files: ' + format_top_file_deltas(decision.top_files))
        summary.append(
            f'| Net `lib/` vs `{base_ref}` | {decision.net_lib:+,} eqL ({decision.raw_net_lines:+,}L) '
            f'| warn +{decision.warn_limit:,} | {st} ({safe_reason}) |'
        )
    if notes:
        log.append('ratchet tighten hint: ' + '; '.join(notes))
    summary.append('')
    return log, summary, warnings, errors


def _init_temp_repo(root: Path, files: dict[str, str]) -> None:
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding='utf-8')
    for cmd in (
        ['git', 'init', '-q', '-b', 'main'],
        ['git', 'config', 'user.email', 'test@example.com'],
        ['git', 'config', 'user.name', 'Test'],
        ['git', 'add', '.'],
        ['git', 'commit', '-q', '-m', 'init'],
    ):
        subprocess.run(cmd, cwd=root, check=True)


def self_test() -> int:
    sample_block = (
        'int computeValue(int a, int b) {\n  var total = a + b;\n  if (total > 10) {\n'
        '    for (var i = 0; i < total; i++) {\n      total = total + i * 2 - 1;\n'
        '      if (total % 3 == 0) {\n        total = total ~/ 2;\n'
        '      } else {\n        total = total + 7;\n      }\n    }\n  }\n'
        '  return total;\n}\n'
    )
    base_budget = {
        'non_feat_net_lib_max': 5,
        'clone_window_tokens': 60,
        'max_weak_clone_pct': 0.0,
        'max_unused_arb_keys': 0,
        'max_orphan_lib_files': 0,
        'entrypoints': ['lib/main.dart'],
    }
    base_files = {
        'pubspec.yaml': 'name: sample_app\n',
        BUDGET_REL: json.dumps(base_budget, indent=2) + '\n',
        ARB_REL: json.dumps({
            '@@locale': 'en',
            'usedDot': 'Dot',
            '@usedDot': {'description': 'dot'},
            'usedLookup': 'Lookup',
            'usedInterp': 'Interp',
            'usedNestedQuote': 'NestedQuote',
        }) + '\n',
        'lib/main.dart': (
            "import 'package:sample_app/app/app.dart' // ; inline comment\n"
            "    if (dart.library.io) 'package:sample_app/app/app_io.dart';\n"
            'void main() => runApp();\n'
        ),
        'lib/app/app_io.dart': 'void initIo() {}\n',
        'lib/app/app.dart': (
            "import '../core/logic.dart';\nimport '../features/home.dart';\n"
            "part 'app_part.dart';\n"
            'void runApp() { renderHome(); runLogic(); helperPart(); }\n'
        ),
        'lib/app/app_part.dart': "part of 'app.dart';\nvoid helperPart() {}\n",
        'lib/core/logic.dart': (
            sample_block
            + "void runLogic() {\n  var part = 'not_a_directive';\n"
            + "  final triple = '''ok\\'''still_string''';\n"
            + "  final slash = '${part.split('//').join('\\n')}';\n"
            + '  computeValue(triple.length, slash.length);\n}\n'
        ),
        'lib/features/home.dart': (
            "String renderHome() {\n  // l10n.commentedOnly\n  final k = 'usedLookup';\n"
            "  final q = '${l10nLookup(l10n, 'usedNestedQuote')}';\n"
            "  final fake = '''\nimport 'nonexistent.dart';\n''';\n"
            "  return '${l10n.usedInterp} ' + l10n.usedDot + k + q + fake;\n}\n"
        ),
    }

    with tempfile.TemporaryDirectory(prefix='code-budget-selftest-') as td:
        root = Path(td)
        _init_temp_repo(root, base_files)

        # 1. Clean baseline passes (conditional import, part/part of, same-quote interp, triple escapes).
        _, _, w, e = check_repo(root, base_ref='HEAD', event='local', branch='fix/clean')
        assert not e and not w, f'clean baseline failed: {w=} {e=}'

        # 2. Pure lib/ additions report informational totals without hard per-domain ceilings.
        extra_unique = '\n'.join([
            'int f1(int a) => a + 1;', 'bool f2(String s) => s.isEmpty;',
            'double f3(double x) => x * 2.5;', 'List<int> f4() => [1, 2, 3];',
            'Map<String, int> f5() => {"a": 1};', 'Set<int> f6() => {4, 5};',
            'String f7(int n) => n.toString();', 'int? f8(int? v) => v ?? 0;',
            'void f9() { print("hi"); }', 'num f10(num a, num b) => a - b;',
            'bool f11(int x) => x > 0 && x < 9;', 'String f12() => r"raw\\end";',
            'int f13(List<int> xs) => xs.length;', 'bool f14(Object o) => o is int;',
            'int f15() => 1 << 3;', 'String f16(bool b) => b ? "y" : "n";',
            'int f17(int a) { if (a < 0) return -a; return a; }',
            'void f18(void Function() fn) => fn();',
            'void f19(int k) { var library = k + 2; print(library); }',
            'void f20() { final s = #sym; print(s); }',
        ]) + '\n'
        (root / 'lib/features/home.dart').write_text(base_files['lib/features/home.dart'] + extra_unique, encoding='utf-8')
        log, summary, w, e = check_repo(root)
        assert not e and not w, f'informational totals should not block: {w=} {e=}'
        assert any('lib/ code lines' in line for line in log), f'missing total log: {log}'
        assert any('`lib/` code lines (total)' in line for line in summary), f'missing total summary: {summary}'

        # 3. Non-feat net growth advisory across PR, dev_push, local, and event='auto' (never hard-blocks).
        _, _, w, e = check_repo(root, base_ref='HEAD', event='pr', head_ref='fix/bug', pr_title='fix(ui): big patch')
        assert not e and any('net lib/ growth' in warn for warn in w), f'expected PR fix advisory warn: {w=} {e=}'
        _, _, w, e = check_repo(root, base_ref='HEAD', event='pr', head_ref='dev', pr_title='fix: milestone')
        assert not e and not w, f'expected dev->main PR exemption: {w=} {e=}'
        _, _, w, e = check_repo(root, base_ref='HEAD', event='pr', head_ref='feat/new', pr_title='feat: feature')
        assert not e and not w, f'expected feat PR exemption: {w=} {e=}'
        for subj in (
            "Merge branch 'refactor/12-08-a' into dev",
            'Merge perf/12-06-demo into dev',
            'Merge pull request #99 from Lopution/fix/bug',
            'perf: direct commit',
        ):
            _, _, w, e = check_repo(root, base_ref='HEAD', event='dev_push', commit_subject=subj)
            assert not e and any('net lib/ growth' in warn for warn in w), f'expected dev_push advisory warn for {subj!r}: {w=} {e=}'
        for subj in ("Merge branch 'feat/12-08-new' into dev", "Merge branch 'main' into dev"):
            _, _, w, e = check_repo(root, base_ref='HEAD', event='dev_push', commit_subject=subj)
            assert not e and not w, f'expected dev_push exemption for {subj!r}: {w=} {e=}'
        for br in ('chore/demo', 'task/12-08-demo', 'feat/12-08-demo'):
            _, _, w, e = check_repo(root, base_ref='HEAD', event='local', branch=br)
            assert not e and any('net lib/ growth' in warn for warn in w), f'expected advisory warn on {br}: {w=} {e=}'

        # Test event='auto' env dispatch for PR and dev_push.
        saved_env = {k: os.environ.get(k) for k in ('GITHUB_ACTIONS', 'GITHUB_EVENT_NAME', 'GITHUB_REF', 'GITHUB_HEAD_REF', 'PR_HEAD_REF', 'PR_TITLE')}
        try:
            os.environ.update({
                'GITHUB_ACTIONS': 'true', 'GITHUB_EVENT_NAME': 'pull_request',
                'GITHUB_REF': 'refs/pull/1/merge', 'GITHUB_HEAD_REF': 'fix/hotfix',
                'PR_TITLE': 'fix: auto env check',
            })
            os.environ.pop('PR_HEAD_REF', None)
            assert resolve_event(root, event='auto', branch=None, head_ref=None, pr_title=None, commit_subject=None) == (
                'pr', '', 'fix/hotfix', 'fix: auto env check',
            )
            os.environ.update({'GITHUB_EVENT_NAME': 'push', 'GITHUB_REF': 'refs/heads/dev'})
            assert resolve_event(root, event='auto', branch=None, head_ref=None, pr_title=None, commit_subject=None)[0] == 'dev_push'
        finally:
            for k, v in saved_env.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v

        (root / 'lib/features/home.dart').write_text(base_files['lib/features/home.dart'], encoding='utf-8')

        # 4. Weak-clone ratchet catches renamed identifiers & literals.
        renamed = (
            'int otherCalc(int m, int n) {\n  var acc = m + n;\n  if (acc > 99) {\n'
            '    for (var k = 0; k < acc; k++) {\n      acc = acc + k * 5 - 3;\n'
            '      if (acc % 4 == 0) {\n        acc = acc ~/ 3;\n'
            '      } else {\n        acc = acc + 11;\n      }\n    }\n  }\n'
            '  return acc;\n}\n'
        )
        (root / 'lib/app/app.dart').write_text(base_files['lib/app/app.dart'] + renamed, encoding='utf-8')
        _, _, _, e = check_repo(root)
        assert any('weak-clone ratio' in err for err in e), f'expected weak-clone breach: {e}'
        (root / 'lib/app/app.dart').write_text(base_files['lib/app/app.dart'], encoding='utf-8')

        # 5. Zero-reference ARB guard (comment-only mention does not count).
        arb = json.loads(base_files[ARB_REL])
        arb['commentedOnly'] = 'Unused'
        (root / ARB_REL).write_text(json.dumps(arb), encoding='utf-8')
        _, _, _, e = check_repo(root)
        assert any('zero-reference ARB' in err and 'commentedOnly' in err for err in e), f'expected ARB breach: {e}'
        (root / ARB_REL).write_text(base_files[ARB_REL], encoding='utf-8')

        # 6. Orphan lib/ guard catches both single files and unreachable islands.
        (root / 'lib/core/island_a.dart').write_text("import 'island_b.dart';\nint a() => b();\n", encoding='utf-8')
        (root / 'lib/core/island_b.dart').write_text('int b() => 42;\n', encoding='utf-8')
        _, _, _, e = check_repo(root)
        assert any('unreachable lib/ Dart' in err and 'island_a.dart' in err and 'island_b.dart' in err for err in e), (
            f'expected orphan island breach: {e}'
        )
        (root / 'lib/core/island_a.dart').unlink()
        (root / 'lib/core/island_b.dart').unlink()

        # 7. Generated files (incl. script-subtag locales) excluded from counts, clones, net growth, orphans.
        (root / 'lib/l10n/app_localizations_zh_hant.dart').parent.mkdir(parents=True, exist_ok=True)
        (root / 'lib/l10n/app_localizations_zh_hant.dart').write_text(sample_block * 3, encoding='utf-8')
        _, _, w, e = check_repo(root, base_ref='HEAD', event='local', branch='fix/gen')
        assert not e and not w, f'generated file should be ignored: {w=} {e=}'
        assert net_lib_code_lines(root, 'HEAD') == 0, 'generated file should not count in net_lib'

        # 8. Untracked files & `git rm` deletions work even under diff.noprefix=true.
        subprocess.run(['git', 'config', 'diff.noprefix', 'true'], cwd=root, check=True)
        (root / 'lib/core/extra.dart').write_text('\n'.join(f'int g{i}() => {i};' for i in range(6)) + '\n', encoding='utf-8')
        assert net_lib_code_lines(root, 'HEAD') == 6
        subprocess.run(['git', 'rm', '-q', 'lib/app/app_io.dart'], cwd=root, check=True)
        assert net_lib_code_lines(root, 'HEAD') == 5
        (root / 'lib/core/extra.dart').unlink()
        subprocess.run(['git', 'checkout', '-q', 'HEAD', '--', 'lib/app/app_io.dart'], cwd=root, check=True)

        # 9. Format-invariance: multi-line dart-format wrapping & trailing commas produce 0 eqL growth.
        wrapped_home = (
            "String renderHome() {\n"
            "  // l10n.commentedOnly\n"
            "  final k =\n"
            "      'usedLookup';\n"
            "  final q = '${l10nLookup(\n"
            "    l10n,\n"
            "    'usedNestedQuote',\n"
            "  )}';\n"
            "  final fake = '''\nimport 'nonexistent.dart';\n''';\n"
            "  return '${l10n.usedInterp} ' +\n"
            "      l10n.usedDot +\n"
            "      k +\n"
            "      q +\n"
            "      fake;\n"
            "}\n"
        )
        (root / 'lib/features/home.dart').write_text(wrapped_home, encoding='utf-8')
        deltas_fmt = diff_dart_files(root, 'HEAD', 'lib', exclude_fn=is_generated_lib)
        assert sum(d.net_tokens for d in deltas_fmt) == 0, f'formatting changed token count: {deltas_fmt}'
        assert len(dart_code_tokens(b'const a = 1.5;')) == len(dart_code_tokens(b'const a = 15;')), (
            'float literal should count as one token'
        )
        assert len(dart_code_tokens(b'const a = 0xFF_00;')) == len(dart_code_tokens(b'const a = 1e-3;')), (
            'hex and scientific numeric literals should each count as one token'
        )
        _, _, w, e = check_repo(root, base_ref='HEAD', event='local', branch='fix/fmt')
        assert not e and not w, f'pure reformatting should pass cleanly: {w=} {e=}'
        (root / 'lib/features/home.dart').write_text(base_files['lib/features/home.dart'], encoding='utf-8')

        # 10. Advisory warn includes Top-5 per-file breakdown & review-once hint, and never hard-blocks.
        adv_budget = dict(base_budget, non_feat_net_lib_warn=5)
        adv_budget.pop('non_feat_net_lib_max', None)
        (root / BUDGET_REL).write_text(json.dumps(adv_budget, indent=2) + '\n', encoding='utf-8')
        big_add = '\n'.join(f'int b{i}(int x) => x + {i};' for i in range(10)) + '\n'  # 100 tok -> ~17 eqL (> warn 5)
        (root / 'lib/features/home.dart').write_text(base_files['lib/features/home.dart'] + big_add, encoding='utf-8')
        log, _, w, e = check_repo(root, base_ref='HEAD', event='local', branch='fix/advisory')
        assert not e and len(w) == 1 and 'lib/features/home.dart' in w[0] and 'review the top files once' in w[0], (
            f'expected advisory warn with top files & review-once hint: {w=} {e=}'
        )
        assert any('top net lib/ files:' in ln for ln in log), f'missing top files log: {log}'

    print('code_budget.py --self-test: 10/10 checks passed')
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--base', help='git ref to measure net lib/ growth from')
    parser.add_argument('--summary', type=Path, help='append Markdown report to this file')
    parser.add_argument('--event', choices=('auto', 'local', 'pr', 'dev_push', 'other_ci'), default='auto')
    parser.add_argument('--branch', help='override local git branch name')
    parser.add_argument('--head-ref', help='override GitHub PR head_ref')
    parser.add_argument('--pr-title', help='override GitHub PR title')
    parser.add_argument('--commit-subject', help='override HEAD commit subject on dev push')
    parser.add_argument('--self-test', action='store_true', help='run isolated unit tests')
    args = parser.parse_args()
    if args.self_test:
        return self_test()

    log, summary, warnings, errors = check_repo(
        REPO, base_ref=args.base, event=args.event, branch=args.branch,
        head_ref=args.head_ref, pr_title=args.pr_title, commit_subject=args.commit_subject,
    )
    print('\n'.join(log))
    if args.summary:
        with args.summary.open('a', encoding='utf-8') as out:
            out.write('\n'.join(summary) + '\n')
    for w in warnings:
        annotate('warning', w)
    for e in errors:
        annotate('error', e)
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
