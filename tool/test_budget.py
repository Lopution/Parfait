#!/usr/bin/env python3
"""Advisory check keeping each change's test growth proportionate to lib growth (spec TEST-05).

Per-change growth is measured in format-invariant Dart token-equivalent lines
(`tokens_per_equiv_line` tokens = 1 eqL, stripping comments and ignoring commas
via `tool/code_budget.py`), so `dart format` line wrapping never moves the meter.

With --base, emits a non-blocking advisory review warning when added test eqL exceeds:
  max(ratio * gross_lib_added_eqL + change_tolerance,
      touched_lib_files * per_touched_lib_file + per_touched_lib_base)
(falling back to `change_tolerance` when no hand-written `lib/` files changed).
Never fails CI: review the top growing test files once and trim genuinely
redundant cases without golfing formatting or sacrificing coverage.
The suite's physical test/lib ratio is also reported on every run and warns
above `trend_warning`. Only the user changes budget numbers.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

try:
    from code_budget import (
        DEFAULT_TOKENS_PER_EQUIV_LINE,
        FileDelta,
        STOP_GOLFING_HINT,
        diff_dart_files,
        format_top_file_deltas,
        is_generated_lib,
        tokens_to_equiv_lines,
    )
except ImportError:
    from tool.code_budget import (
        DEFAULT_TOKENS_PER_EQUIV_LINE,
        FileDelta,
        STOP_GOLFING_HINT,
        diff_dart_files,
        format_top_file_deltas,
        is_generated_lib,
        tokens_to_equiv_lines,
    )

REPO = Path(__file__).resolve().parent.parent
BUDGET_REL = 'tool/test_budget.json'
DURATIONS_REL = 'tool/test_durations.json'
UNCOUNTED = ('test/fixtures/',)
UNIT_CASE = re.compile(r'(?<![\w.])test\(')
WIDGET_CASE = re.compile(r'(?<![\w.])(?:testWidgets|testE2e)\(')


@dataclass(frozen=True)
class Count:
    tests: int
    lib: int
    unit_cases: int
    widget_cases: int

    @property
    def cases(self) -> int:
        return self.unit_cases + self.widget_cases

    @property
    def ratio(self) -> float:
        return self.tests / self.lib if self.lib else 0.0

    @property
    def widget_share(self) -> float:
        return (100.0 * self.widget_cases / self.cases) if self.cases else 0.0


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ['git', '-c', 'core.quotepath=false', *args],
        cwd=repo, check=True, capture_output=True, text=True,
    ).stdout


def is_code_line(line: str) -> bool:
    return bool(line.strip()) and not line.lstrip().startswith('//')


def code_lines(text: str) -> int:
    return sum(1 for line in text.splitlines() if is_code_line(line))


def case_counts(text: str) -> tuple[int, int]:
    unit = widget = 0
    for line in text.splitlines():
        if line.lstrip().startswith('//'):
            continue
        unit += len(UNIT_CASE.findall(line))
        widget += len(WIDGET_CASE.findall(line))
    return unit, widget


def dart_sources(root: str, ref: str | None, repo: Path = REPO) -> dict[str, str]:
    """Repo-relative path to text, for the .dart files under [root]."""
    if ref is None:
        listed = git(repo, 'ls-files', '--cached', '--others', '--exclude-standard',
                     '--', root).splitlines()
        return {
            path: (repo / path).read_text(encoding='utf-8', errors='replace')
            for path in listed
            if path.endswith('.dart') and (repo / path).is_file()
        }
    paths = [path for path in
             git(repo, 'ls-tree', '-r', '--name-only', ref, '--', root).splitlines()
             if path.endswith('.dart')]
    if not paths:
        return {}
    out = subprocess.run(
        ['git', '-c', 'core.quotepath=false', 'cat-file', '--batch'], cwd=repo, check=True,
        input=''.join(f'{ref}:{p}\n' for p in paths).encode(),
        capture_output=True,
    ).stdout
    sources = {}
    position = 0
    for path in paths:
        nl = out.index(b'\n', position)
        size = int(out[position:nl].rsplit(b' ', 1)[1])
        body = out[nl + 1 : nl + 1 + size]
        sources[path] = body.decode('utf-8', errors='replace')
        position = nl + 1 + size + 1
    return sources


def count(ref: str | None, repo: Path = REPO) -> Count:
    tests = dart_sources('test', ref, repo)
    lib = dart_sources('lib', ref, repo)
    counted_tests = {p: t for p, t in tests.items() if not p.startswith(UNCOUNTED)}
    unit = widget = 0
    for text in counted_tests.values():
        u, w = case_counts(text)
        unit += u
        widget += w
    return Count(
        tests=sum(code_lines(t) for t in counted_tests.values()),
        lib=sum(code_lines(t) for p, t in lib.items() if not is_generated_lib(p)),
        unit_cases=unit,
        widget_cases=widget,
    )


def unrecorded_duration_files(repo: Path = REPO) -> int:
    """Number of runnable test/*_test.dart files absent from test_durations.json."""
    dur_path = repo / DURATIONS_REL
    durations = json.loads(dur_path.read_text(encoding='utf-8')) if dur_path.is_file() else {}
    recorded = set(durations)
    runnable = {
        p for p in git(repo, 'ls-files', '--cached', '--others', '--exclude-standard',
                       '--', 'test').splitlines()
        if p.endswith('_test.dart') and not p.startswith(UNCOUNTED) and (repo / p).is_file()
    }
    return len(runnable - recorded)


def signed(delta: int) -> str:
    return f'{delta:+,}'


@dataclass(frozen=True)
class Growth:
    tests_equiv: int
    tests_tokens: int
    tests_raw_lines: int
    lib_net_equiv: int
    lib_added_equiv: int
    touched_lib_files: int
    allowance: int
    allowance_formula: str
    top_test_files: tuple[FileDelta, ...] = ()

    @property
    def over(self) -> int:
        return self.tests_equiv - self.allowance


def compute_growth(repo: Path, base_ref: str, budget: dict) -> Growth:
    ratio = float(budget['ratio'])
    tolerance = int(budget['change_tolerance'])
    per_file = int(budget.get('per_touched_lib_file', 0))
    per_file_base = int(budget.get('per_touched_lib_base', tolerance))
    tok_per_eq = int(budget.get('tokens_per_equiv_line', DEFAULT_TOKENS_PER_EQUIV_LINE))

    test_deltas = diff_dart_files(
        repo, base_ref, 'test',
        exclude_fn=lambda p: p.startswith(UNCOUNTED),
        tokens_per_equiv_line=tok_per_eq,
    )
    lib_deltas = diff_dart_files(
        repo, base_ref, 'lib',
        exclude_fn=is_generated_lib,
        tokens_per_equiv_line=tok_per_eq,
    )
    test_net_tok = sum(d.net_tokens for d in test_deltas)
    test_net_eq = tokens_to_equiv_lines(test_net_tok, tok_per_eq)
    test_raw_net = sum(d.raw_net_lines for d in test_deltas)
    lib_net_eq = tokens_to_equiv_lines(sum(d.net_tokens for d in lib_deltas), tok_per_eq)
    lib_added_eq = tokens_to_equiv_lines(sum(d.added_tokens for d in lib_deltas), tok_per_eq)
    touched_lib = len(lib_deltas)

    ratio_allow = int(max(lib_added_eq, 0) * ratio) + tolerance
    file_floor = (touched_lib * per_file + per_file_base) if (touched_lib > 0 and per_file > 0) else tolerance
    if file_floor > ratio_allow:
        allowance = file_floor
        formula = f'{touched_lib} touched lib/ files x {per_file} + {per_file_base:,} floor'
    else:
        allowance = ratio_allow
        formula = f'{ratio} x lib/ added + {tolerance:,}'

    top_tests = tuple(
        sorted((d for d in test_deltas if d.net_tokens > 0), key=lambda d: (-d.net_tokens, d.path))[:5]
    )
    return Growth(
        tests_equiv=test_net_eq,
        tests_tokens=test_net_tok,
        tests_raw_lines=test_raw_net,
        lib_net_equiv=lib_net_eq,
        lib_added_equiv=lib_added_eq,
        touched_lib_files=touched_lib,
        allowance=allowance,
        allowance_formula=formula,
        top_test_files=top_tests,
    )


def report(now: Count, base: Count | None, base_name: str | None,
           budget: dict, grown: Growth | None,
           unrecorded: int) -> tuple[list[str], list[str]]:
    """Plain lines for the log and Markdown lines for the job summary."""
    trend = budget['trend_warning']
    case_change = (f' ({signed(now.cases - base.cases)} against {base_name})'
                   if base else '')
    per_case = now.tests / now.cases if now.cases else 0
    log = [
        f'test/ code lines: {now.tests:,}; lib/ {now.lib:,}; '
        f'test/lib {now.ratio:.3f} (warns above {trend})',
        f'cases: {now.cases:,}{case_change} '
        f'(unit {now.unit_cases:,}, widget {now.widget_cases:,} '
        f'[{now.widget_share:.1f}%]); {per_case:.1f} code lines per case',
        f'unrecorded duration files: {unrecorded}',
    ]
    summary = [
        '### Test budget (TEST-05)',
        '',
        '| | Value |',
        '|---|---:|',
    ]
    if grown is not None:
        log.append(
            f'change from {base_name}: test/ {signed(grown.tests_equiv)} eqL '
            f'({signed(grown.tests_tokens)} tok, {signed(grown.tests_raw_lines)} rawL), '
            f'lib/ net {signed(grown.lib_net_equiv)} eqL '
            f'(gross +{grown.lib_added_equiv:,} eqL across {grown.touched_lib_files} files); '
            f'may add {grown.allowance:,} eqL ({grown.allowance_formula}); '
            f'{"over by " + format(grown.over, ",") if grown.over > 0 else "within"}')
        if grown.top_test_files and grown.over > 0:
            log.append('top net test/ files: ' + format_top_file_deltas(grown.top_test_files))
        summary += [
            f'| test/ change | {signed(grown.tests_equiv)} eqL ({signed(grown.tests_raw_lines)}L) |',
            f'| lib/ change (net / gross added) | {signed(grown.lib_net_equiv)} / +{grown.lib_added_equiv:,} eqL ({grown.touched_lib_files} files) |',
            f'| May add ({grown.allowance_formula}) | {grown.allowance:,} eqL |',
        ]
    summary += [
        f'| test/ (counted) | {now.tests:,} |',
        f'| lib/ (hand-written) | {now.lib:,} |',
        f'| test/lib (warns above {trend}) | {now.ratio:.3f} |',
        f'| Cases{case_change} | {now.cases:,} '
        f'(unit {now.unit_cases:,}, widget {now.widget_cases:,} '
        f'[{now.widget_share:.1f}%], {per_case:.1f} lines each) |',
        f'| Unrecorded duration files | {unrecorded} |',
        '',
    ]
    return log, summary


def annotate(level: str, message: str) -> None:
    if os.environ.get('GITHUB_ACTIONS') == 'true':
        print(f'::{level}::{message}')
    else:
        print(f'{level}: {message}', file=sys.stderr)


def check_repo(repo: Path, *, base_ref: str | None = None) -> tuple[list[str], list[str], list[str], list[str]]:
    budget = json.loads((repo / BUDGET_REL).read_text(encoding='utf-8'))
    now = count(None, repo)
    base = count(base_ref, repo) if base_ref else None
    grown = compute_growth(repo, base_ref, budget) if base_ref else None
    unrecorded = unrecorded_duration_files(repo)
    log, summary = report(now, base, base_ref, budget, grown, unrecorded)
    warnings: list[str] = []
    errors: list[str] = []

    if now.ratio > budget['trend_warning']:
        warnings.append(
            f'TEST-05 test/lib is {now.ratio:.3f}, above '
            f'{budget["trend_warning"]}: the suite is due a slimming '
            'round, which the user schedules. This never fails the build.'
        )
    if grown is not None and grown.over > 0:
        top_str = format_top_file_deltas(grown.top_test_files)
        top_part = f' Top files: {top_str}.' if top_str else ''
        warnings.append(
            f'TEST-05 this change adds {grown.tests_equiv:,} test/ eqL '
            f'({grown.tests_tokens:,} tok, {grown.tests_raw_lines:+,} rawL), '
            f'{grown.over:,} above the advisory target ({grown.allowance:,} eqL via '
            f'{grown.allowance_formula}).{top_part} If worthwhile, trim by sharing '
            'duplicated doubles, table-driving near-copies, dropping styling/copy/'
            f'duplicate-layer tests, or pruning under TEST-13. {STOP_GOLFING_HINT}'
        )
    return log, summary, warnings, errors


def _init_temp_repo(root: Path, files: dict[str, str]) -> None:
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding='utf-8')
    subprocess.run(['git', 'init', '-q'], cwd=root, check=True)
    subprocess.run(['git', 'config', 'user.email', 'test@example.com'], cwd=root, check=True)
    subprocess.run(['git', 'config', 'user.name', 'Test'], cwd=root, check=True)
    subprocess.run(['git', 'add', '.'], cwd=root, check=True)
    subprocess.run(['git', 'commit', '-q', '-m', 'init'], cwd=root, check=True)


def self_test() -> int:
    base_budget = {
        'ratio': 0.5,
        'change_tolerance': 10,
        'per_touched_lib_file': 5,
        'per_touched_lib_base': 8,
        'tokens_per_equiv_line': 6,
        'trend_warning': 2.0,
    }
    base_files = {
        BUDGET_REL: json.dumps(base_budget, indent=2) + '\n',
        'lib/a.dart': 'int a(int x) => x + 1;\n',
        'lib/b.dart': 'int b(int x) => x + 2;\n',
        'lib/c.dart': 'int c(int x) => x + 3;\n',
        'lib/d.dart': 'int d(int x) => x + 4;\n',
        'test/a_test.dart': "void main() { test('a', () { expect(a(1), 2); }); }\n",
    }
    with tempfile.TemporaryDirectory(prefix='test-budget-selftest-') as td:
        root = Path(td)
        _init_temp_repo(root, base_files)

        # 1. Clean baseline passes.
        _, _, w, e = check_repo(root, base_ref='HEAD')
        assert not e and not w, f'clean baseline failed: {w=} {e=}'

        # 2. Pure dart-format multi-line wrapping on test/ produces 0 eqL growth.
        (root / 'test/a_test.dart').write_text(
            "void main() {\n  test(\n    'a',\n    () {\n      expect(\n        a(1),\n        2,\n      );\n    },\n  );\n}\n",
            encoding='utf-8',
        )
        g_fmt = compute_growth(root, 'HEAD', base_budget)
        assert g_fmt.tests_tokens == 0 and g_fmt.tests_equiv == 0, f'format changed tokens: {g_fmt}'
        (root / 'test/a_test.dart').write_text(base_files['test/a_test.dart'], encoding='utf-8')

        # 3. Multi-file concise fixes trigger per-touched-lib-file floor (4 files * 5 + 8 = 28 > ratio 0.5*4 + 10 = 12).
        for name in ('a', 'b', 'c', 'd'):
            (root / f'lib/{name}.dart').write_text(f'int {name}(int x) => x + 99;\n', encoding='utf-8')
        extra_tests = '\n'.join(f"void t{i}() {{ expect({i}, {i}); }}" for i in range(12)) + '\n'  # ~22 eqL
        (root / 'test/a_test.dart').write_text(base_files['test/a_test.dart'] + extra_tests, encoding='utf-8')
        g_multi = compute_growth(root, 'HEAD', base_budget)
        assert g_multi.touched_lib_files == 4 and g_multi.allowance == 28, f'floor mismatch: {g_multi}'
        _, _, _, e = check_repo(root, base_ref='HEAD')
        assert not e, f'multi-file concise fix should pass under floor: {e}'

        # 4. Over-target emits an advisory warning with Top-5 per-file breakdown & review-once hint (never blocks).
        huge_tests = '\n'.join(f"void h{i}() {{ expect({i} + 1, {i + 1}); }}" for i in range(30)) + '\n'
        (root / 'test/b_test.dart').write_text(huge_tests, encoding='utf-8')
        log, _, w, e = check_repo(root, base_ref='HEAD')
        assert not e and any(
            'test/b_test.dart' in msg and 'review the top files once' in msg for msg in w
        ), f'bad advisory warning: {w=} {e=}'
        assert any('top net test/ files:' in ln for ln in log), f'missing top files log: {log}'

        # 5. unrecorded_duration_files reads flat {path: seconds} maps and counts all runnable files when absent.
        assert unrecorded_duration_files(root) == 2, (
            f'missing test_durations.json should count all runnable tests: {unrecorded_duration_files(root)}'
        )
        (root / DURATIONS_REL).write_text(
            json.dumps({'test/a_test.dart': 1.2}) + '\n',
            encoding='utf-8',
        )
        assert unrecorded_duration_files(root) == 1, (
            f'flat duration map should exclude recorded files: {unrecorded_duration_files(root)}'
        )

    print('test_budget.py --self-test: 5/5 checks passed')
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--base', help='git ref to gate the change from')
    parser.add_argument('--summary', type=Path,
                        help='append a Markdown report to this file')
    parser.add_argument('--self-test', action='store_true',
                        help='run internal unit tests in a temp git repo')
    args = parser.parse_args()
    if args.self_test:
        return self_test()

    log, summary, warnings, errors = check_repo(REPO, base_ref=args.base)
    print('\n'.join(log))
    if args.summary:
        with args.summary.open('a', encoding='utf-8') as out:
            out.write('\n'.join(summary) + '\n')
    for msg in warnings:
        annotate('warning', msg)
    for msg in errors:
        annotate('error', msg)
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
