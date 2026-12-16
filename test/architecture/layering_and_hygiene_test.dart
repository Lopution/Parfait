// Layering & test-hygiene static scans:
//   - lib/ import graph & compile-graph decoupling rules R1–R8 (ARCH-01, ARCH-02)
//   - suppression, store, host-identity, Priority.idle, RootCertSource, and
//     per-card subscription scans (QUAL-01, QUAL-04, ARCH-03, STORE-04,
//     RHTTP-07, MOTION-10)
//   - test/ hygiene guards (TEST-04, TEST-05, TEST-07, TEST-09, TEST-10, TEST-11):
//     * file size <= 1500 lines
//     * unique test doubles (by name & body), no app repository doubles
//     * no skipped cases, socket tests tagged, preferences via helpers
//     * no real sleeps, no fixed-round non-zero Future.delayed polling loops
//     * no roadmap-phase test filenames
//     * no raw isolate-backed databaseFactoryFfi in widget tests

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '_source_cache.dart';

// ── Layering rules (ARCH-01 / ARCH-02) ──────────────────────────────────────

const _package = 'parfait';

const _appFeatureFacades = <String>{
  'lib/app/navigation/routes.dart',
  'lib/app/navigation/me_workspace_facade.dart',
};

const _routesAllowedImporters = <String>{
  'lib/app/app.dart',
  'lib/app/external_intent_bridge.dart',
};

const _meWorkspaceAllowedImporters = <String>{
  'lib/features/settings/me_dashboard_page.dart',
};

const _commandBarAllowedImporters = <String>{'lib/app/app.dart'};

final _importOrExportRegExp = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);
final _exportRegExp = RegExp(
  r'''^\s*export\s+['"]([^'"]+)['"]''',
  multiLine: true,
);
final _partRegExp = RegExp(r'''^\s*part\s+['"]([^'"]+)['"]''', multiLine: true);

const _allowListedEdges = <String>{};
const _allowListedDataFiles = <String>{};
const _allowListedWidgetFiles = <String>{};

// ── File / library size & platform-probe ratchets ───────────────────────────

const _maxLibFileLines = 800;
const _maxLibLogicalLibraryLines = 1200;
const _grandfatheredSlackLines = 20;

bool _isGeneratedLibFile(String path) =>
    path.startsWith('lib/l10n/app_localizations') ||
    path == 'lib/l10n/lookup.dart' ||
    path == 'lib/app/icons/app_icons.dart' ||
    path.endsWith('.g.dart') ||
    path.endsWith('.freezed.dart') ||
    path.contains('/rust_generated/');

int _lineCount(String src) {
  if (src.isEmpty) return 0;
  final breaks = '\n'.allMatches(src).length;
  return src.endsWith('\n') ? breaks : breaks + 1;
}

/// Legacy `lib/` files above [_maxLibFileLines] pinned at their current size
/// plus 20-line slack. New files must stay `<= 800` lines; entries must be
/// removed as files are modularized below 800 lines.
const _grandfatheredFileLineCaps = <String, int>{
  'lib/app/motion/app_overlays.dart': 825,
  'lib/app/motion/hero_transition.dart': 1184,
  'lib/app/navigation/func_page.dart': 1443,
  'lib/app/pixiv_image.dart': 1281,
  'lib/app/widgets/bookmark_switch_button.dart': 888,
  'lib/app/widgets/comment_composer.dart': 871,
  'lib/app/widgets/feed/illust_card.dart': 858,
  'lib/app/widgets/home_branch_stack.dart': 877,
  'lib/app/widgets/ranking_category_sheet.dart': 906,
  'lib/core/paging/paged_feed_controller.dart': 911,
  'lib/core/search/search_models.dart': 921,
  'lib/features/illust/detail/illust_detail_pager_page.dart': 1040,
  'lib/features/illust/detail/ugoira_viewer.dart': 940,
  'lib/features/illust/detail/widgets/page_image.dart': 1057,
  'lib/features/illust/viewer/image_viewer_page.dart': 1531,
  'lib/features/novel/novel_layout.dart': 1725,
  'lib/features/novel/novel_reader.dart': 1224,
  'lib/features/novel/novel_reader_stage.dart': 1127,
  'lib/features/profile/profile_header_delegate.dart': 1117,
  'lib/features/profile/user_page.dart': 1082,
  'lib/features/search/search_filter_sheet.dart': 902,
  'lib/features/settings/settings_page.dart': 930,
};

/// Legacy `part`-based logical libraries above [_maxLibLogicalLibraryLines]
/// pinned at their summed line count plus 20-line slack.
const _grandfatheredLibraryLineCaps = <String, int>{
  'lib/app/motion/hero_transition.dart': 1636,
  'lib/features/illust/viewer/image_viewer_page.dart': 2231,
  'lib/features/novel/novel_reader.dart': 1708,
  'lib/features/novel/novel_reader_stage.dart': 1777,
  'lib/features/profile/user_page.dart': 1297,
};

final _partOfRegExp = RegExp(r'^\s*part\s+of\b', multiLine: true);
final _platformProbe = RegExp(
  r'\b(?:Platform\.is[A-Z]\w*|defaultTargetPlatform)\b',
);
final _importDirective = RegExp(r'^\s*import\s+[^;]+;', multiLine: true);

const _platformProbeAllowedDirs = <String>[
  'lib/core/platform/',
  'lib/app/window/',
  'lib/app/layout/',
  'lib/app/haptics/',
];

/// Shrinking allow-list of files outside platform-adapter directories that
/// legitimately read `Platform.is*` or `defaultTargetPlatform`.
const _platformProbeAllowList = <String>{'lib/app/scroll_behavior.dart'};

final _featureTargetPlatformBranch = RegExp(
  r'\bTargetPlatform\.(?:android|iOS|macOS|windows|linux|fuchsia)\b',
);

// ── Test hygiene rules ──────────────────────────────────────────────────────

const _maxFileLines = 1500;
const _self = 'test/architecture/layering_and_hygiene_test.dart';

final _doubleClass = RegExp(
  r'^(?:abstract |base |final |sealed |interface )*class _?('
  r'(?:Fake|Stub|Recording|Scripted|Failing|Spy|Counting|Mock|Throwing|'
  r'Unused|Switchable|Memory|InMemory|Static|Blocking|Controlled|Manual|'
  r'Capturing)[A-Z]\w*)',
  multiLine: true,
);

final _repositoryDouble = RegExp(
  r'^(?:abstract |base |final |sealed |interface )*class (\w+)[^{;]*'
  r'\b(?:extends|implements|with)\b[^{;]*?\b(\w*Repository)\b',
  multiLine: true,
);

final _topClass = RegExp(
  r'^(?:abstract |base |final |sealed |interface )*class (\w+)[^{;]*\{',
  multiLine: true,
);
final _widgetClass = RegExp(
  r'extends (?:State<|StatelessWidget|StatefulWidget|ConsumerWidget|'
  r'ConsumerStatefulWidget|ConsumerState<)',
);

const _sameBody = 0.8;
const _minBodyLines = 10;
final _skip = RegExp(r'(?<![\w.])skip:|@Skip\(');
final _sleep = RegExp(r'(?<![\w.])sleep\(');

final _ownPreferences = RegExp(
  r'SharedPreferencesAsyncPlatform\.instance\s*=(?!=)|'
  r'\binstallMemoryPreferences(?:\(\s*\)|(?!\())',
);
const _preferencesHelper = 'test/helpers/test_preferences.dart';
final _socket = RegExp(
  r'\b(?:HttpServer|(?:Raw)?(?:Secure)?ServerSocket|RawDatagramSocket)'
  r'\.bind|\b(?:Raw)?(?:Secure)?Socket\.(?:connect|startConnect)\(',
);
final _socketTag = RegExp(r"^@Tags\(\[[^\]]*'socket'", multiLine: true);

/// Roadmap/audit phase filenames that bundle unrelated features and drift out
/// of module ownership.
final _phaseTestName = RegExp(
  r'(?:^|/)(?:.*(?:phase\d+|matrix_gate|p0_p1)|.*_audit)_test\.dart$',
  caseSensitive: false,
);

/// A `for`/`while` loop body containing a non-zero `Future.delayed(Duration(...))`.
/// Zero-delay yields (`Duration.zero`) drain microtasks and are fine.
final _fixedDelayLoop = RegExp(
  r'\b(?:for|while)\s*\([^)]*\)\s*\{[^{}]{0,400}'
  r'Future(?:<[^>]+>)?\.delayed\(\s*(?:const\s+)?Duration\(',
  dotAll: true,
);

/// Files permitted to loop over non-zero `Future.delayed`: the shared
/// condition-driven `pumpIoUntil` waiter and the E2E/smoke harness IO drainer.
const _delayedLoopAllowList = <String>{
  'test/helpers/waits.dart',
  'test/helpers/review_support.dart',
};

/// Raw isolate-backed `databaseFactoryFfi` (not `databaseFactoryFfiNoIsolate`).
final _rawFfiDb = RegExp(r'\bdatabaseFactoryFfi\b');

/// Widget-containing test files explicitly verifying on-disk SQLite
/// persistence/backup behavior across isolates (now retired — kept empty).
const _widgetFfiDbAllowList = <String>{};

// ── Helpers ─────────────────────────────────────────────────────────────────

const _packagePrefix = 'package:$_package/';

String? _resolveUri(String fromFile, String uri) {
  if (uri.startsWith(_packagePrefix)) {
    final cand = 'lib/${uri.substring(_packagePrefix.length)}';
    return File(cand).existsSync() ? cand : null;
  }
  if (uri.startsWith('package:') || uri.startsWith('dart:')) return null;
  final base = fromFile.substring(0, fromFile.lastIndexOf('/'));
  final resolved = Uri.parse('$base/$uri').normalizePath().toString();
  return File(resolved).existsSync() ? resolved : null;
}

String _layerOf(String path) {
  if (!path.startsWith('lib/')) return 'other';
  final parts = path.split('/');
  if (parts[1] == 'core' || parts[1] == 'features' || parts[1] == 'app') {
    return parts[1];
  }
  return 'lib-root';
}

String _featureOf(String path) {
  final parts = path.split('/');
  if (parts.length >= 3 && parts[0] == 'lib' && parts[1] == 'features') {
    return parts[2];
  }
  return '';
}

Iterable<({String path, String name, List<String> lines})> _classBodies(
  Map<String, String> sources,
) sync* {
  for (final MapEntry(key: path, value: source) in sources.entries) {
    for (final match in _topClass.allMatches(source)) {
      if (_widgetClass.hasMatch(match[0]!)) continue;
      final name = match[1]!;
      final end = source.indexOf('\n}', match.start);
      if (end < 0) continue;
      final lines = [
        for (final line in source.substring(match.start, end).split('\n'))
          if (line.trim().replaceAll(name, 'X') case final text
              when text.length > 3 && !text.startsWith('//'))
            text,
      ];
      if (lines.length >= _minBodyLines) {
        yield (path: path, name: name, lines: lines);
      }
    }
  }
}

double _overlap(List<String> a, List<String> b) {
  final counts = <String, int>{};
  for (final line in a) {
    counts[line] = (counts[line] ?? 0) + 1;
  }
  var common = 0;
  for (final line in b) {
    if ((counts[line] ?? 0) > 0) {
      counts[line] = counts[line]! - 1;
      common++;
    }
  }
  return common / (a.length < b.length ? a.length : b.length);
}

/// Tarjan SCC over a directed file graph, returning components with > 1 node
/// sorted largest-first.
List<List<String>> _findSccs(
  Iterable<String> nodes,
  Map<String, Set<String>> adj,
) {
  var nextIndex = 0;
  final index = <String, int>{};
  final low = <String, int>{};
  final stack = <String>[];
  final onStack = <String>{};
  final sccs = <List<String>>[];

  void visit(String v) {
    index[v] = low[v] = nextIndex++;
    stack.add(v);
    onStack.add(v);
    for (final w in adj[v] ?? const <String>{}) {
      if (!index.containsKey(w)) {
        visit(w);
        if (low[w]! < low[v]!) low[v] = low[w]!;
      } else if (onStack.contains(w)) {
        if (index[w]! < low[v]!) low[v] = index[w]!;
      }
    }
    if (low[v] == index[v]) {
      final comp = <String>[];
      while (true) {
        final w = stack.removeLast();
        onStack.remove(w);
        comp.add(w);
        if (w == v) break;
      }
      if (comp.length > 1) sccs.add(comp..sort());
    }
  }

  for (final node in nodes) {
    if (!index.containsKey(node)) visit(node);
  }
  sccs.sort((a, b) => b.length.compareTo(a.length));
  return sccs;
}

void main() {
  final libSources = ArchSourceCache.libRaw();
  final libNoComments = ArchSourceCache.libNoComments();
  final testSources = {
    for (final MapEntry(key: path, value: src)
        in ArchSourceCache.testRaw().entries)
      if (path != _self) path: src,
  };

  test(
    'lib import graph respects layering rules (allow-list must shrink to empty)',
    () {
      final edges = <String>{};
      final exportEdges = <String>{};
      final dataLayerFiles = <String>{};
      final widgetFiles = <String>{};

      final sharedWidgetPattern = RegExp(
        r'^\s*class\s+_(?:\w*)(?:Tail|Error|Empty|Card|Status|Placeholder)\b',
        multiLine: true,
      );

      for (final MapEntry(key: f, value: src) in libSources.entries) {
        for (final m in _importOrExportRegExp.allMatches(src)) {
          final to = _resolveUri(f, m.group(1)!);
          if (to != null && to.startsWith('lib/')) edges.add('$f -> $to');
        }
        for (final m in _exportRegExp.allMatches(src)) {
          final to = _resolveUri(f, m.group(1)!);
          if (to != null && to.startsWith('lib/')) {
            exportEdges.add('$f -> $to');
          }
        }
        for (final m in _partRegExp.allMatches(src)) {
          final to = _resolveUri(f, m.group(1)!);
          if (to != null && to.startsWith('lib/')) edges.add('$f -> $to');
        }
        if (f.startsWith('lib/features/')) {
          if (RegExp(
            r'(?:repository|_controller|_models)\.dart$',
          ).hasMatch(f)) {
            dataLayerFiles.add(f);
          }
          if (sharedWidgetPattern.hasMatch(src)) {
            widgetFiles.add(f);
          }
        }
      }

      final violations = <String>{};
      final compileCouplingViolations = <String>{};
      for (final e in edges) {
        final parts = e.split(' -> ');
        final from = parts[0];
        final to = parts[1];
        final fromLayer = _layerOf(from);
        final toLayer = _layerOf(to);
        if (fromLayer == 'core' &&
            (toLayer == 'features' || toLayer == 'app')) {
          violations.add(e);
        } else if (fromLayer == 'features' && toLayer == 'features') {
          if (_featureOf(from) != _featureOf(to)) violations.add(e);
        } else if (fromLayer == 'app' && toLayer == 'features') {
          if (!_appFeatureFacades.contains(from)) violations.add(e);
        }

        if (to == 'lib/app/navigation/routes.dart' &&
            !_routesAllowedImporters.contains(from)) {
          compileCouplingViolations.add('R6 $e');
        }
        if (to == 'lib/app/navigation/me_workspace_facade.dart' &&
            !_meWorkspaceAllowedImporters.contains(from)) {
          compileCouplingViolations.add('R3-scope $e');
        }
        if (to == 'lib/app/window/desktop_command_bar.dart' &&
            !_commandBarAllowedImporters.contains(from)) {
          compileCouplingViolations.add('R8 $e');
        }
      }

      for (final e in exportEdges) {
        final parts = e.split(' -> ');
        if (parts[0] == 'lib/app/navigation/routes.dart' &&
            _layerOf(parts[1]) == 'features') {
          compileCouplingViolations.add('R7 $e');
        }
      }

      final unlisted = violations.difference(_allowListedEdges);
      final unlistedData = dataLayerFiles.difference(_allowListedDataFiles);
      final unlistedWidgets = widgetFiles.difference(_allowListedWidgetFiles);

      expect(
        unlisted,
        isEmpty,
        reason:
            'ARCH-01 layering violations — navigate through '
            'lib/app/navigation/route_facade.dart, keep core free of '
            'app/features:\n${unlisted.join('\n')}',
      );
      expect(
        compileCouplingViolations,
        isEmpty,
        reason:
            'ARCH-01 compile-graph decoupling violations (R6/R7/R8) — import '
            'narrow facade/scope libraries instead of routes.dart or '
            'desktop_command_bar.dart:\n'
            '${compileCouplingViolations.join('\n')}',
      );
      expect(
        unlistedData,
        isEmpty,
        reason:
            'ARCH-02 data-layer files under features/ — move them to '
            'lib/core/<domain>/:\n${unlistedData.join('\n')}',
      );
      expect(
        unlistedWidgets,
        isEmpty,
        reason:
            'ARCH-02 shared-component widgets in features/ — use or extend '
            'the lib/app/widgets/ component:\n${unlistedWidgets.join('\n')}',
      );
    },
  );

  test('test files stay under $_maxFileLines lines', () {
    final long = [
      for (final MapEntry(key: path, value: source) in testSources.entries)
        if ('\n'.allMatches(source).length case final lines
            when lines > _maxFileLines)
          '$path ($lines lines)',
    ];
    expect(
      long,
      isEmpty,
      reason:
          'TEST-05 split these by feature, with shared fakes in '
          'test/helpers/',
    );
  });

  test('each test double is defined once', () {
    final definitions = <String, List<String>>{};
    for (final MapEntry(key: path, value: source) in testSources.entries) {
      for (final match in _doubleClass.allMatches(source)) {
        (definitions[match.group(1)!] ??= []).add(path);
      }
    }
    expect(
      {
        for (final MapEntry(key: name, value: paths) in definitions.entries)
          if (paths.length > 1) name: paths,
      },
      isEmpty,
      reason:
          'TEST-10 keep one copy in test/helpers/ and import it, or name a '
          'double that behaves differently after how it differs',
    );
  });

  test('no test double is copied into a second file', () {
    final bodies = _classBodies(testSources).toList();
    final copies = [
      for (final (i, a) in bodies.indexed)
        for (final b in bodies.skip(i + 1))
          if (a.path != b.path && _overlap(a.lines, b.lines) >= _sameBody)
            '${a.path} ${a.name} ~ ${b.path} ${b.name}',
    ];
    expect(
      copies,
      isEmpty,
      reason:
          'TEST-10 share one double from test/helpers/ (a parameter covers '
          'a small difference) instead of a near-copy',
    );
  });

  test('no test double stands in for an app repository', () {
    expect(
      [
        for (final MapEntry(key: path, value: source) in testSources.entries)
          for (final match in _repositoryDouble.allMatches(source))
            '$path ${match[1]} (${match[2]})',
      ],
      isEmpty,
      reason:
          'TEST-10 run the app\'s repository over a fake boundary: PixivApi '
          'routes for the App API, in-memory preferences or databases for '
          'stored data',
    );
  });

  void expectNoTestFiles(
    bool Function(String path, String source) bad,
    String reason,
  ) {
    expect(
      [
        for (final MapEntry(key: path, value: source) in testSources.entries)
          if (bad(path, source)) path,
      ],
      isEmpty,
      reason: reason,
    );
  }

  test('no skipped cases', () {
    expectNoTestFiles(
      (_, source) => _skip.hasMatch(source),
      'TEST-04 fix or delete the case instead of skipping it',
    );
  });

  test('socket tests carry the socket tag', () {
    expectNoTestFiles(
      (path, source) =>
          _socket.hasMatch(source) &&
          !(path.endsWith('_test.dart') && _socketTag.hasMatch(source)),
      'TEST-07 open real sockets in the test file and tag it '
      "@Tags(['socket']) above `library;`",
    );
  });

  test('no file sets empty preferences of its own', () {
    expectNoTestFiles(
      (path, source) =>
          path != _preferencesHelper &&
          !path.endsWith('/flutter_test_config.dart') &&
          _ownPreferences.hasMatch(source),
      'TEST-09 install values with installMemoryPreferences(data), a '
      'failing or gated platform with installPreferencesForTest',
    );
  });

  test('no real sleeps', () {
    expectNoTestFiles(
      (_, source) => _sleep.hasMatch(source),
      'TEST-11 sleep blocks the isolate; advance fake time with '
      'fakeAsync or tester.pump(duration)',
    );
  });

  test('no roadmap-phase test filenames', () {
    expectNoTestFiles(
      (path, _) => _phaseTestName.hasMatch(path),
      'TEST-05 name test files after the module or feature they verify, '
      'not roadmap phases or audit passes',
    );
  });

  test('no fixed-round Future.delayed polling loops', () {
    expectNoTestFiles(
      (path, source) =>
          !_delayedLoopAllowList.contains(path) &&
          _fixedDelayLoop.hasMatch(source),
      'TEST-11 wait on a condition with pumpIoUntil or yield with '
      'Duration.zero instead of looping fixed Future.delayed durations',
    );
  });

  test('no raw databaseFactoryFfi in widget tests', () {
    expectNoTestFiles(
      (path, source) =>
          path != 'test/flutter_test_config.dart' &&
          !_widgetFfiDbAllowList.contains(path) &&
          source.contains('testWidgets(') &&
          _rawFfiDb.hasMatch(source),
      'TEST-07 widget tests must use default in-memory no-isolate SQLite '
      '(databaseFactoryFfiNoIsolate); keep on-disk isolate FFI databases '
      'in dedicated persistence unit tests',
    );
  });

  test('lib file and logical-library size ratchet (800L / 1200L)', () {
    void checkCaps({
      required Map<String, int> totals,
      required Map<String, int> caps,
      required int maxLines,
      required String unitLabel,
      required String capMapName,
      required String overCapReason,
    }) {
      final violations = [
        for (final MapEntry(key: path, value: lines) in totals.entries)
          if (lines > (caps[path] ?? maxLines))
            '  $path$unitLabel: $lines lines (cap ${caps[path] ?? maxLines})',
      ];
      final stale = [
        for (final MapEntry(key: path, value: cap) in caps.entries)
          if ((totals[path] ?? 0) <= maxLines)
            '  $path (${totals[path] ?? 0} lines <= $maxLines; remove entry)'
          else if (totals[path]! + _grandfatheredSlackLines < cap)
            '  $path (${totals[path]} lines; lower cap from $cap to ${totals[path]! + _grandfatheredSlackLines})',
      ];
      expect(
        violations,
        isEmpty,
        reason: '$overCapReason:\n${violations.join('\n')}',
      );
      expect(
        stale,
        isEmpty,
        reason:
            'Remove shrunk/deleted entries from $capMapName so the '
            'ratchet tightens:\n${stale.join('\n')}',
      );
    }

    final counts = <String, int>{
      for (final MapEntry(key: path, value: src) in libSources.entries)
        if (!_isGeneratedLibFile(path)) path: _lineCount(src),
    };
    final libraryTotals = <String, int>{};
    for (final MapEntry(key: path, value: src) in libSources.entries) {
      if (_isGeneratedLibFile(path) || _partOfRegExp.hasMatch(src)) continue;
      final parts = _partRegExp.allMatches(src).toList();
      if (parts.isEmpty) continue;
      var total = counts[path] ?? 0;
      for (final m in parts) {
        final target = _resolveUri(path, m.group(1)!);
        if (target != null && counts.containsKey(target)) {
          total += counts[target]!;
        }
      }
      libraryTotals[path] = total;
    }

    checkCaps(
      totals: counts,
      caps: _grandfatheredFileLineCaps,
      maxLines: _maxLibFileLines,
      unitLabel: '',
      capMapName: '_grandfatheredFileLineCaps',
      overCapReason:
          'lib/ files must stay <= $_maxLibFileLines lines (extract real '
          'modules, not part files)',
    );
    checkCaps(
      totals: libraryTotals,
      caps: _grandfatheredLibraryLineCaps,
      maxLines: _maxLibLogicalLibraryLines,
      unitLabel: ' (+ parts)',
      capMapName: '_grandfatheredLibraryLineCaps',
      overCapReason:
          'Logical part libraries must stay <= $_maxLibLogicalLibraryLines lines',
    );
  });

  test('platform probes stay inside platform adapter directories', () {
    final hits = <String>{};
    for (final MapEntry(key: path, value: src) in libNoComments.entries) {
      if (_isGeneratedLibFile(path)) continue;
      if (_platformProbeAllowedDirs.any(path.startsWith)) continue;
      final body = src.replaceAll(_importDirective, '');
      if (_platformProbe.hasMatch(body)) hits.add(path);
    }
    final unapproved = hits.difference(_platformProbeAllowList);
    final stale = _platformProbeAllowList.difference(hits);
    expect(
      unapproved,
      isEmpty,
      reason:
          'Use PlatformCaps / ParfaitTheme.platformOf(context) instead of raw '
          'Platform.is* or defaultTargetPlatform outside adapter dirs:\n'
          '${unapproved.join('\n')}',
    );
    expect(
      stale,
      isEmpty,
      reason:
          'Remove cleaned files from _platformProbeAllowList so the ratchet '
          'tightens:\n${stale.join('\n')}',
    );

    final featureTargetPlatformHits = <String>[
      for (final MapEntry(key: path, value: src) in libNoComments.entries)
        if (path.startsWith('lib/features/') &&
            !_isGeneratedLibFile(path) &&
            _featureTargetPlatformBranch.hasMatch(src))
          path,
    ]..sort();
    expect(
      featureTargetPlatformHits,
      isEmpty,
      reason:
          'Use PlatformCaps instead of raw TargetPlatform.<os> branches in '
          'lib/features/:\n${featureTargetPlatformHits.join('\n')}',
    );
  });

  test('QUAL-01 ignore suppressions carry a reason', () {
    final ignoreLine = RegExp(r'^\s*//\s*ignore(?:_for_file)?:\s*(.+)$');
    final ruleListOnly = RegExp(r'^[a-z0-9_]+(?:\s*,\s*[a-z0-9_]+)*$');
    final missing = <String>[];
    for (final MapEntry(key: path, value: src) in libSources.entries) {
      if (_isGeneratedLibFile(path)) continue;
      final lines = src.split('\n');
      for (var i = 0; i < lines.length; i++) {
        final match = ignoreLine.firstMatch(lines[i]);
        if (match == null) continue;
        final payload = match.group(1)!.trim();
        if (!ruleListOnly.hasMatch(payload)) continue;
        var hasAboveComment = false;
        for (var j = i - 1; j >= 0; j--) {
          final prev = lines[j].trim();
          if (prev.startsWith('@')) continue;
          if (prev.startsWith('//') && !ignoreLine.hasMatch(lines[j])) {
            hasAboveComment = true;
          }
          break;
        }
        if (!hasAboveComment) {
          missing.add('  $path:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          'QUAL-01 every // ignore: in lib/ must state its reason on the same '
          'line or in the comment directly above it:\n${missing.join('\n')}',
    );
  });

  test('STORE-04 mutation stores never read or import entity stores', () {
    const mutationStoreFiles = <String>{
      'lib/core/bookmark/bookmark_store.dart',
      'lib/core/user/follow_store.dart',
    };
    const entityStoreFiles = <String>{
      'lib/core/entity/illust_store.dart',
      'lib/core/novel/novel_store.dart',
      'lib/core/user/user_store.dart',
    };
    final entityProviderRef = RegExp(
      r'\b(?:illustStoreProvider|novelStoreProvider|userStoreProvider)\b',
    );
    final violations = <String>[];
    for (final MapEntry(key: path, value: src) in libNoComments.entries) {
      final isMutationStore =
          mutationStoreFiles.contains(path) ||
          path.startsWith('lib/core/mutation/');
      if (!isMutationStore) continue;
      for (final match in _importOrExportRegExp.allMatches(src)) {
        final resolved = _resolveUri(path, match.group(1)!);
        if (resolved != null && entityStoreFiles.contains(resolved)) {
          violations.add('  $path imports entity store $resolved');
        }
      }
      if (entityProviderRef.hasMatch(src)) {
        violations.add('  $path references an entity store provider');
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          'STORE-04 mutation stores must push updates via onConfirmed, never '
          'import or read entity stores:\n${violations.join('\n')}',
    );
  });

  void expectNoLibMatch(
    RegExp pattern,
    String reason, {
    Set<String> exclude = const {},
    Set<String>? only,
  }) {
    final hits = [
      for (final MapEntry(key: path, value: src) in libNoComments.entries)
        if (!exclude.contains(path) &&
            (only == null || only.contains(path)) &&
            pattern.hasMatch(src))
          path,
    ];
    expect(hits, isEmpty, reason: '$reason:\n${hits.join('\n')}');
  }

  test(
    'QUAL-04 no Priority.idle tasks in lib/',
    () => expectNoLibMatch(
      RegExp(r'\bPriority\.idle\b'),
      'QUAL-04 re-check animations via bounded post-frame callbacks',
    ),
  );

  test(
    'ARCH-03 pixiv API/OAuth host literals live only in pixiv_client_identity.dart',
    () => expectNoLibMatch(
      RegExp(r'\b(?:app-api\.pixiv\.net|oauth\.secure\.pixiv\.net)\b'),
      'ARCH-03 derive Pixiv API/OAuth hosts from PixivClientIdentity',
      exclude: const {'lib/core/network/pixiv_client_identity.dart'},
    ),
  );

  test('RHTTP-07 lib never uses RootCertSource.platform', () {
    expectNoLibMatch(
      RegExp(r'\bRootCertSource\.platform\b'),
      'RHTTP-07 verify with bundled webpki roots only',
    );
    final forbiddenRust = RegExp(
      r'\b(?:rustls_platform_verifier|rustls-platform-verifier)\b|\.dangerous\s*\(',
    );
    final rustHits = <String>[];
    for (final dir in const [
      'rust/crates/parfait-net/src',
      'rust/crates/parfait-ffi/src',
    ]) {
      for (final entity in Directory(dir).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.rs')) continue;
        final src = entity
            .readAsStringSync()
            .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
            .replaceAll(RegExp(r'//[^\n]*'), '');
        if (forbiddenRust.hasMatch(src)) {
          rustHits.add(entity.path);
        }
      }
    }
    expect(
      rustHits,
      isEmpty,
      reason:
          'RHTTP-07 parfait-net/parfait-ffi must verify strictly against '
          'bundled webpki roots with zero dangerous() or platform-verifier '
          'escapes:\n${rustHits.join('\n')}',
    );
  });

  test(
    'MOTION-10 per-card hot widgets avoid broad MediaQuery/TickerMode/ModalRoute subscriptions',
    () => expectNoLibMatch(
      RegExp(r'\b(?:MediaQuery\.of|TickerMode\.valuesOf|ModalRoute\.of)\('),
      'MOTION-10 use aspect getters, TickerModeWatch, RouteAnimationScope.of',
      only: const {
        'lib/app/widgets/feed/illust_card.dart',
        'lib/app/widgets/pixiv_image_surface.dart',
        'lib/app/pixiv_image.dart',
        'lib/app/motion/press_scale.dart',
        'lib/app/motion/motion_tokens.dart',
      },
    ),
  );

  test(
    'ARCH-01 lib/core and lib/app file-level cycles stay within ratchets',
    () {
      List<List<String>> layerSccs(String prefix) {
        final nodes = {
          for (final path in libNoComments.keys)
            if (path.startsWith(prefix)) path,
        };
        final adj = <String, Set<String>>{};
        for (final f in nodes) {
          final src = libNoComments[f]!;
          final targets = adj[f] = <String>{};
          for (final m in _importOrExportRegExp.allMatches(src)) {
            final to = _resolveUri(f, m.group(1)!);
            if (to != null && to != f && nodes.contains(to)) targets.add(to);
          }
        }
        return _findSccs(nodes, adj);
      }

      final coreSccs = layerSccs('lib/core/');
      final coreViolations = <String>[
        for (final comp in coreSccs)
          if (comp.length > 3 ||
              {for (final f in comp) f.split('/')[2]}.length > 1)
            '[${comp.length}] ${comp.join(', ')}',
      ];
      expect(
        coreViolations,
        isEmpty,
        reason:
            'ARCH-01 lib/core must keep zero cross-subpackage file cycles and '
            'intra-subpackage SCCs <= 3:\n${coreViolations.join('\n')}',
      );

      final appSccs = layerSccs('lib/app/');
      final appViolations = <String>[
        for (final comp in appSccs)
          if (comp.length > 4) '[${comp.length}] ${comp.join(', ')}',
      ];
      expect(
        appViolations,
        isEmpty,
        reason:
            'ARCH-01 lib/app file cycles must stay <= 4 files per SCC:\n'
            '${appViolations.join('\n')}',
      );
    },
  );

  test(
    'PREF-09 SharedPreferencesAsync is constructed only in shared_preferences.dart',
    () => expectNoLibMatch(
      RegExp(
        r'\b(?:SharedPreferencesAsync|SharedPreferencesWithCache)\s*\('
        r'|\bSharedPreferences\.getInstance\s*\(',
      ),
      'PREF-09 obtain SharedPreferencesAsync from sharedPreferencesProvider '
      'or createSharedPreferences() in lib/core/settings/shared_preferences.dart',
      exclude: const {'lib/core/settings/shared_preferences.dart'},
    ),
  );

  test('PREF-09 SharedPreferences keys come only from PreferenceKeys', () {
    const typedMethod =
        r'\.(?:get|set)(?:String|Int|Double|Bool|StringList)\s*\(\s*';
    final directTypedLiteral = RegExp('$typedMethod(?:r?[\'"])');
    final typedKeyArg = RegExp('$typedMethod([A-Za-z_][A-Za-z0-9_]*)');
    final prefsVarDecl = RegExp(
      r'\bSharedPreferencesAsync\??\s+([A-Za-z_][A-Za-z0-9_]*)\b'
      r'|\b(?:final|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*[^;]*\b'
      r'(?:sharedPreferencesProvider|createSharedPreferences\s*\()',
    );
    final storageKeyLiteral = RegExp(
      r'''\b(?:storageKey|persistenceKey)\s*:\s*r?['"]'''
      r'''|\bconst\s+(?:String\s+)?\w*StorageKey\s*=\s*r?['"]''',
    );
    final literalKeyDecl = RegExp(
      r'''\b(?:static\s+)?const\s+(?:String\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*r?['"]'''
      r'''|\bString\s+([A-Za-z_][A-Za-z0-9_]*)\s*\([^)]*\)\s*=>\s*r?['"]''',
    );
    final setConstDecl = RegExp(
      r'\b(?:static\s+)?const\s+(?:<[^>]+>\s*)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:<[^>]+>\s*)?\{([^}]*)\}',
      dotAll: true,
    );
    final quotePattern = RegExp(r'''r?['"]''');
    final identPattern = RegExp(r'\b[A-Za-z_][A-Za-z0-9_]*\b');

    final violations = <String>[];
    for (final MapEntry(key: path, value: src) in libNoComments.entries) {
      if (path == 'lib/core/settings/preference_keys.dart' ||
          _isGeneratedLibFile(path)) {
        continue;
      }
      if (storageKeyLiteral.hasMatch(src)) {
        violations.add(
          '  $path: raw string literal used as storageKey/persistenceKey',
        );
      }

      final receivers = <String>[
        r'(?:read|watch)\(\s*sharedPreferencesProvider\s*\)',
        r'createSharedPreferences\s*\(\s*\)',
        for (final m in prefsVarDecl.allMatches(src))
          RegExp.escape((m.group(1) ?? m.group(2))!),
      ];
      final receiverExpr = '(?:${receivers.join('|')})';
      final directRemoveLiteral = RegExp(
        '$receiverExpr\\s*\\.(?:remove|containsKey)\\s*\\(\\s*r?[\'"]'
        '|$receiverExpr\\s*\\.(?:getAll|getKeys|clear)\\s*\\([^)]*allowList\\s*:'
        '\\s*(?:const\\s+)?(?:<[^>]+>\\s*)?\\{[^}]*r?[\'"]',
        dotAll: true,
      );
      if (directTypedLiteral.hasMatch(src) ||
          directRemoveLiteral.hasMatch(src)) {
        violations.add(
          '  $path: raw string literal passed to SharedPreferencesAsync',
        );
      }

      final keyIdents = <String>{
        for (final m in typedKeyArg.allMatches(src)) m.group(1)!,
      };
      final removeArg = RegExp(
        '$receiverExpr\\s*\\.(?:remove|containsKey)\\s*\\(\\s*([A-Za-z_][A-Za-z0-9_]*)',
      );
      for (final m in removeArg.allMatches(src)) {
        keyIdents.add(m.group(1)!);
      }
      final allowListArg = RegExp(
        '$receiverExpr\\s*\\.(?:getAll|getKeys|clear)\\s*\\([^)]*allowList\\s*:\\s*([A-Za-z_][A-Za-z0-9_]*)',
        dotAll: true,
      );
      final allowListIdents = <String>{
        for (final m in allowListArg.allMatches(src)) m.group(1)!,
      };
      if (keyIdents.isEmpty && allowListIdents.isEmpty) continue;

      if (!src.contains('PreferenceKeys.')) {
        violations.add(
          '  $path: calls SharedPreferencesAsync without referencing PreferenceKeys',
        );
      }

      final literalConsts = <String>{
        for (final m in literalKeyDecl.allMatches(src))
          (m.group(1) ?? m.group(2))!,
      };
      for (final ident in keyIdents) {
        if (literalConsts.contains(ident)) {
          violations.add(
            '  $path: SharedPreferences key `$ident` is a raw string literal',
          );
        }
      }
      if (allowListIdents.isNotEmpty) {
        for (final m in setConstDecl.allMatches(src)) {
          if (!allowListIdents.contains(m.group(1))) continue;
          final body = m.group(2)!;
          if (quotePattern.hasMatch(body)) {
            violations.add(
              '  $path: allowList `${m.group(1)}` contains a raw string literal',
            );
          }
          for (final tok in identPattern.allMatches(body)) {
            if (literalConsts.contains(tok.group(0))) {
              violations.add(
                '  $path: allowList `${m.group(1)}` includes literal key `${tok.group(0)}`',
              );
            }
          }
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason:
          'PREF-09 define every SharedPreferences key in '
          'lib/core/settings/preference_keys.dart (PreferenceKeys.*):\n'
          '${violations.join('\n')}',
    );
  });

  test(
    'ARCH-01 lib/core foundation imports and PixivHttpClient stay decoupled',
    () {
      const maxCoreFoundationImports = 14;
      final foundationImports = <String>[
        for (final MapEntry(key: path, value: src) in libNoComments.entries)
          if (path.startsWith('lib/core/') &&
              src.contains('package:flutter/foundation.dart'))
            path,
      ]..sort();
      expect(
        foundationImports.length,
        lessThanOrEqualTo(maxCoreFoundationImports),
        reason:
            'ARCH-01 use package:meta/meta.dart for @immutable/'
            '@visibleForTesting/@protected in lib/core/ instead of '
            'package:flutter/foundation.dart (${foundationImports.length} > '
            '$maxCoreFoundationImports):\n${foundationImports.join('\n')}',
      );

      final httpClientSrc =
          libNoComments['lib/core/network/pixiv_http_client.dart']!;
      expect(
        httpClientSrc,
        isNot(contains('account_store.dart')),
        reason:
            'ARCH-01 pixiv_http_client.dart must depend on PixivAuthSession, '
            'never AccountStore directly',
      );
      expect(
        httpClientSrc,
        isNot(contains('package:flutter_riverpod/')),
        reason:
            'ARCH-01 pixiv_http_client.dart must stay free of flutter_riverpod '
            '(wire providers in http_client_providers.dart)',
      );
    },
  );
}
