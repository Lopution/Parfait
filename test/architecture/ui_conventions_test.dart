// UI convention & single-owner static scans over lib/ (and conflict-marker
// check over lib/, test/, .trellis/spec/):
//   - Feedback channels, overlays, haptics, clipboard, log(), system UI,
//     Hero tag family, hard-coded ms duration census (FB-02/04/10/12/14,
//     ERR-06, SYS-01, TRANS-07/09, MOTION-01)
//   - Icon style & IconButton tooltips (THEME-16, THEME-17)
//   - MotionTokens.resolve / MotionTokens.spring census (MOTION-01, MOTION-03)
//   - Spacing & corner-radius token scan (THEME-12)
//   - Settings ListTile census & retired SettingsSection (SET-01, SET-03)
//   - No segmented buttons (NAV-17)
//   - Page top bars go through AppTopBar (NAV-18)

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '_material_ratchet.dart';
import '_source_cache.dart';

// ── Feedback channels & single-owner guards ─────────────────────────────────

const _promptHostCallSites = <String>{
  'lib/app/widgets/prompt_host.dart',
  'lib/app/widgets/app_snack_bar.dart',
  'lib/app/app.dart',
  'lib/app/widgets/undo_snack_bar.dart',
};

const _hapticsOwnerDir = 'lib/app/haptics/';

final _selectionControlOwners = <RegExp, Set<String>>{
  RegExp(r'(?<![A-Za-z])(?:ChoiceChip|FilterChip)\('): {
    'lib/app/widgets/app_choice_chip.dart',
  },
  RegExp(r'(?<![A-Za-z])(?:Slider|FSlider)(?:\.adaptive)?\('): {
    'lib/app/ui/controls/parfait_slider.dart',
  },
  RegExp(r'(?<![A-Za-z])(?:Switch|SwitchListTile|FSwitch)(?:\.adaptive)?\('): {
    'lib/app/widgets/settings/settings_control.dart',
  },
  RegExp(r'(?<![A-Za-z])(?:RadioListTile|Radio)\s*[<(]'): {
    'lib/app/widgets/settings/settings_choice_tile.dart',
  },
};

const _silentNavigationFiles = <String>{
  'lib/app/ui/chrome/parfait_tab_bar.dart',
  'lib/app/widgets/func_bottom_nav.dart',
  'lib/app/widgets/tab_swipe_switcher.dart',
};

const _clipboardOwner = 'lib/app/clipboard.dart';
const _logOwner = 'lib/core/log.dart';
const _overlaysOwner = 'lib/app/motion/app_overlays.dart';
const _systemUiOwner = 'lib/app/system_ui.dart';
const _overlayAllowList = <String, Set<String>>{};

const _heroFiles = <String>{
  'lib/app/widgets/feed/illust_card.dart',
  'lib/app/widgets/user_preview_row.dart',
  'lib/features/illust/detail/widgets/page_image.dart',
  'lib/features/illust/detail/ugoira_viewer.dart',
  'lib/features/illust/viewer/image_viewer_page.dart',
  'lib/features/settings/me_recent_history.dart',
};

const _durationCensus = <String, int>{
  'lib/app/motion/motion_tokens.dart': 21,
  'lib/app/widgets/prompt_host.dart': 1,
  'lib/app/window/desktop_window.dart': 2,
  'lib/app/navigation/keyboard_back.dart': 1,
  'lib/app/haptics/app_haptics.dart': 3,
  'lib/app/widgets/smooth_wheel_scroll.dart': 2,
  'lib/app/widgets/image_load_progress.dart': 1,
  'lib/app/widgets/feed/feed_states.dart': 1,
  'lib/app/widgets/feed/paged_feed_view.dart': 1,
  'lib/app/widgets/comment_composer.dart': 1,
  'lib/features/illust/detail/illust_detail_pager_page.dart': 1,
  'lib/features/illust/detail/ugoira_viewer.dart': 1,
  'lib/features/novel/novel_search_sheet.dart': 1,
  'lib/features/settings/pages/download_tasks_page.dart': 1,
};

// ── Icon style & tooltips ───────────────────────────────────────────────────

final _icon = RegExp(r'(?<![\w.])Icons\.([a-z0-9_]+)');
final _appIcon = RegExp(r'(?<![\w.])AppIcons\.([a-zA-Z0-9_]+)');
final _rawLucide = RegExp(r'(?<![\w.])FLucideIcons\.([a-zA-Z0-9_]+)');
final _iconButton = RegExp(
  r'(?<![\w.])IconButton(?:\.(?:filled|filledTonal|outlined))?\(',
);

const _appFilledStates = <String, Set<String>>{
  'lib/app/widgets/bookmark_switch_button.dart': {'heartFilled'},
  'lib/app/widgets/card_actions/illust_card_actions.dart': {
    'eyeOffFilled',
    'userOffFilled',
    'watchLaterFilled',
  },
  'lib/app/widgets/func_bottom_nav.dart': {
    'homeFilled',
    'newWorksFilled',
    'rankingFilled',
    'searchFilled',
    'userFilled',
  },
  'lib/app/widgets/settings/theme_studio_preview.dart': {
    'homeFilled',
    'settingsFilled',
    'heartFilled',
  },
  'lib/app/widgets/shell_rail.dart': {'heartFilled', 'settingsFilled'},
  'lib/app/widgets/tag_chips.dart': {'banFilled'},
  'lib/features/illust/detail/widgets/info_block.dart': {'heartFilled'},
  'lib/features/illust/viewer/image_viewer_actions.dart': {'heartFilled'},
  'lib/features/illust/viewer/image_viewer_page.dart': {'infoFilled'},
  'lib/features/settings/me_dashboard_page.dart': {
    'heartFilled',
    'watchLaterFilled',
  },
  'lib/features/settings/settings_page.dart': {'infoFilled'},
  'lib/features/novel/novel_markers_page.dart': {'watchLaterFilled'},
  'lib/features/novel/novel_reader_stage_widgets.dart': {'watchLaterFilled'},
  'lib/features/profile/profile_wide_header.dart': {'userOffFilled'},
  'lib/features/settings/pages/download_task_presentation.dart': {'banFilled'},
};

const _untitledButtons = <String, int>{};

// ── Motion token census ─────────────────────────────────────────────────────

const _tokensFile = 'lib/app/motion/motion_tokens.dart';
final _durationToken = RegExp(r'static const (\w+) = Duration\(');
final _resolveCall = RegExp(
  r'(?<![\w.])(?:MotionTokens\.)?_?resolve(?:With)?\(',
);
final _springCall = RegExp(r'(?<![\w.])(?:MotionTokens\.)?spring(?:Curve)?\(');

const _rawMotionTokenCensus = <String, int>{
  'lib/app/navigation/func_page.dart': 2,
  'lib/app/widgets/skeleton/func_skeleton.dart': 1,
  'lib/app/widgets/settings/settings_anchor.dart': 1,
};

// ── Spacing, radius, SizedBox & fontSize tokens ─────────────────────────────

final _spacingCall = RegExp(
  r'(?<!\w)(?:EdgeInsets(?:Directional)?\.(?:all|symmetric|only|fromLTRB|fromSTEB)|'
  r'(?:Border)?Radius(?:Directional)?\.(?:circular|only|vertical|horizontal|elliptical))\(',
);
final _sizedBoxCall = RegExp(r'(?<!\w)SizedBox(?:\.square)?\(');
final _sizedBoxDim = RegExp(
  r'\b(?:width|height|dimension)\s*:\s*(\d+\.?\d*)(?![\w.])',
);
final _fontSizeLiteral = RegExp(r'\bfontSize\s*:\s*(\d+\.?\d*)(?![\w.])');
final _numberLiteral = RegExp(r'(?<![\w.])(\d+\.?\d*)(?![\w.])');
const _spacingAllowList = <String, int>{
  'lib/app/ui/controls/parfait_slider.dart': 1, // _trackHeight / 2 capsule cap
};

/// Structural geometry `SizedBox(width:/height:/dimension:)` allowlist (1dp
/// hairlines, fixed icon/cover/toolbar/swatch frames; never layout gaps).
const _sizedBoxAllowList = <String, int>{
  'lib/app/startup_gate.dart': 2, // 8x8 GPU pipeline warmup patch
  'lib/app/ui/chrome/parfait_top_bar.dart': 1, // 40x40 back button hit box
  'lib/app/ui/controls/parfait_calendar.dart': 2, // 40/36dp calendar day cells
  'lib/app/ui/overlays/parfait_menu_overlay.dart': 1, // 18dp checkmark slot
  'lib/app/ui/overlays/parfait_sheet.dart': 1, // 34x4 sheet grab handle
  'lib/app/widgets/master_detail_workspace.dart': 3, // 1dp pane hairlines
  'lib/app/widgets/ranking_category_sheet.dart': 1, // 32x44 hide button slot
  'lib/app/widgets/settings/theme_custom_color_sheet.dart': 3, // swatches/dot
  'lib/app/widgets/settings/theme_preview_cards.dart': 1, // 56x36 mini preview
  'lib/app/widgets/settings/theme_studio_preview.dart': 2, // switch + 8dp dot
  // 96dp skeleton text bone
  'lib/features/illust/detail/comments_preview_section.dart': 1,
  'lib/features/illust/detail/related_illusts_section.dart': 1, // 22x22 spinner
  'lib/features/novel/novel_reader.dart': 2, // 1dp spine & page-break rules
  'lib/features/novel/novel_reader_stage.dart': 3, // 56dp toolbar + 1dp rule
  'lib/features/novel/novel_series_page.dart': 1, // 68x88 novel cover frame
  // 40dp source badge box
  'lib/features/search/reverse_image_html_results_view.dart': 1,
  // 44dp query image thumbnail
  'lib/features/search/reverse_image_search_widgets.dart': 1,
  'lib/features/search/search_filter_sheet.dart': 1, // 48dp range label slot
  // 58dp account avatar box
  'lib/features/settings/pages/account_settings_page.dart': 1,
  // 16x16 spinner container
  'lib/features/settings/pages/recommendation_profile_page.dart': 1,
  'lib/features/settings/pages/theme_settings_page.dart': 1, // mini swatches
  // 24dp spinner slot
  'lib/features/settings/settings_page_scaffold.dart': 1,
};

/// Structural `fontSize:` literal allowlist outside token definitions.
const _fontSizeAllowList = <String, int>{
  'lib/app/ui/chrome/parfait_top_bar.dart': 2, // compact & inline large-title
};

/// Terminal `lib/app/ui/` host/input allowlist for raw Material widgets
/// (mirrors `_material_ratchet.dart`; zero blanket `lib/app/ui/` exemption).
const _retiredMaterialUiAllowList = <String, Set<String>>{
  'lib/app/ui/controls/parfait_text_field.dart': {
    'InputDecoration(',
    'Material(',
  },
  'lib/app/ui/theme/material_host_adapter.dart': {'Material('},
};

// ── Settings rows, segmented buttons, top bar ───────────────────────────────

const _listTileAllowList = <String, int>{};

/// Retired Material widgets forbidden across `lib/` outside
/// `_retiredMaterialUiAllowList`.
final _retiredMaterialWidgets = RegExp(
  r'(?<![A-Za-z0-9_])(?:'
  r'Material|IconButton|TextButton|FilledButton|ElevatedButton|OutlinedButton|'
  r'InkWell|InkResponse|AlertDialog|DialogRoute|CircularProgressIndicator|'
  r'ListTile|Card|ChoiceChip|FilterChip|ActionChip|InputChip|'
  r'Chip|RawChip|Badge|CircleAvatar|VerticalDivider|Divider|InputDecoration|'
  r'SelectableText|SliderTheme|SliderThemeData|Tooltip|Scrollbar|'
  r'MaterialBanner|Switch|SwitchListTile|Slider|LinearProgressIndicator|'
  r'Scaffold|AppBar|SliverAppBar|TabBar|DefaultTabController|TabBarView|'
  r'SearchBar|BackButton|BackButtonIcon|ClipRRect|'
  r'MenuAnchor|MenuItemButton|PopupMenuButton|PopupMenuItem|showMenu|'
  r'ReorderableListView|MaterialPageRoute'
  r')(?:\.[A-Za-z0-9_]+)?\s*\(',
);

// Raw Material SegmentedButton and legacy tab-replacing switches stay banned;
// compact borderless ParfaitSegmented (2-4 option selectors) is explicitly
// permitted under NAV-17.
final _segmented = RegExp(
  r'(?<![A-Za-z])(?:SegmentedButton|AppSegmentedButton|AppSegment|'
  r'AppTypeSwitch|SliverAppTypeSwitch|ProfileWorkTypeSwitch|'
  r'segmentedButtonTheme)(?![A-Za-z])',
);

const _topBarOwner = 'lib/app/widgets/app_top_bar.dart';
final _rawBar = RegExp(r'(?<![A-Za-z_])(?:Sliver)?AppBar\(');

// ── Helpers ─────────────────────────────────────────────────────────────────

Map<String, Set<String>> _matches(
  Map<String, String> sources,
  List<String> roots,
  RegExp pattern,
) {
  final hits = <String, Set<String>>{};
  for (final MapEntry(key: file, value: src) in ArchSourceCache.under(
    sources,
    roots,
  )) {
    for (final match in pattern.allMatches(src)) {
      hits
          .putIfAbsent(file, () => {})
          .add(match.groupCount >= 1 ? match.group(1)! : match.group(0)!);
    }
  }
  return hits;
}

bool _usesDeveloperLog(String source) {
  final imports = RegExp(r"import 'dart:developer'([^;]*);");
  for (final import in imports.allMatches(source)) {
    final clause = import.group(1)!;
    final shown = RegExp(r'\bshow\b(.*)').firstMatch(clause)?.group(1);
    if (shown != null) {
      if (RegExp(r'\blog\b').hasMatch(shown)) return true;
      continue;
    }
    if (RegExp(r'\bhide\b.*\blog\b').hasMatch(clause)) continue;
    final prefix = RegExp(r'\bas\s+(\w+)').firstMatch(clause)?.group(1);
    final call = prefix == null ? 'log' : '$prefix\\.log';
    if (RegExp('(?<![\\w.])$call\\(').hasMatch(source)) return true;
  }
  return false;
}

String _topLevelArguments(String src, int start) {
  final out = StringBuffer();
  var depth = 0;
  for (var i = start; i < src.length; i++) {
    final char = src[i];
    if (')]}'.contains(char)) {
      if (depth == 0) break;
      depth--;
    } else if ('([{'.contains(char)) {
      depth++;
    } else if (depth == 0) {
      out.write(char);
    }
  }
  return out.toString();
}

String _stripArguments(String src, RegExp call) {
  final out = StringBuffer();
  var cursor = 0;
  for (final m in call.allMatches(src)) {
    if (m.start < cursor) continue;
    out.write('${src.substring(cursor, m.end)})');
    cursor = m.end - 1 + _balancedBlock(src, m.end - 1).length;
  }
  out.write(src.substring(cursor));
  return out.toString();
}

Map<String, int> _rawMotionReads(
  Map<String, String> noComments,
  RegExp token,
  RegExp call,
) {
  final counts = <String, int>{};
  for (final MapEntry(key: file, value: rawSrc) in ArchSourceCache.under(
    noComments,
    ['lib/app', 'lib/features'],
  )) {
    if (file == _tokensFile) continue;
    final src = _stripArguments(rawSrc, call);
    final n = token.allMatches(src).length;
    if (n > 0) counts[file] = n;
  }
  return counts;
}

String _balancedBlock(String src, int open) {
  final openChar = src[open];
  final closeChar = openChar == '{' ? '}' : ')';
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == openChar) depth++;
    if (src[i] == closeChar && --depth == 0) return src.substring(open, i + 1);
  }
  return src.substring(open);
}

bool _violatesSpacing(String src, int openParen) => _numberLiteral
    .allMatches(_balancedBlock(src, openParen - 1))
    .any((m) => double.parse(m[0]!) != 0);

void main() {
  final libRaw = ArchSourceCache.libRaw();
  final libNoComments = ArchSourceCache.libNoComments();

  test('prompts have exactly one host', () {
    final material = _matches(
      libRaw,
      ['lib'],
      RegExp(
        r'(?<![A-Za-z])(SnackBar\(|SnackBarAction\(|showSnackBar\(|'
        r'ScaffoldMessenger)',
      ),
    );
    expect(
      material,
      isEmpty,
      reason:
          'FB-04 material SnackBar path in lib — use showAppSnackBar:\n'
          '${material.entries.map((e) => '${e.key}: ${e.value.join(', ')}').join('\n')}',
    );

    final direct = _matches(libRaw, [
      'lib',
    ], RegExp(r'PromptHost\.of\(|PromptHostState')).keys.toSet();
    expect(
      direct.difference(_promptHostCallSites),
      isEmpty,
      reason:
          'FB-04 unapproved direct prompt host access — '
          'prefer showAppSnackBar(context, ...)',
    );
  });

  test('haptics have exactly one owner', () {
    final files = _matches(
      libRaw,
      ['lib'],
      RegExp(
        r"(?<![A-Za-z0-9_])HapticFeedback\.|FHapticFeedback\.(?!none\b)|MethodChannel\('parfait/haptics'\)",
      ),
    ).keys.where((f) => !f.startsWith(_hapticsOwnerDir));
    expect(
      files,
      isEmpty,
      reason:
          'FB-10 raw haptics outside $_hapticsOwnerDir — '
          'use an AppHaptics role',
    );
  });

  test('selection controls live only in their haptic wrappers', () {
    final violations = <String>[];
    _selectionControlOwners.forEach((pattern, owners) {
      final files = _matches(libRaw, ['lib'], pattern).keys.toSet();
      for (final file in files.difference(owners)) {
        violations.add('$file: ${pattern.pattern}');
      }
    });
    expect(
      violations,
      isEmpty,
      reason:
          'FB-12 raw selection controls outside their wrappers (use '
          'AppChoiceChip / ParfaitSlider / SettingsControl / '
          'SettingsChoiceTile):\n${violations.join('\n')}',
    );
  });

  test('navigation chrome stays silent', () {
    final noisy = [
      for (final file in _silentNavigationFiles)
        if ((libRaw[file] ?? '').contains('AppHaptics')) file,
    ];
    expect(
      noisy,
      isEmpty,
      reason: 'FB-10 navigation must not play haptics — remove AppHaptics',
    );
  });

  test('UI clipboard writes go through copyToClipboard', () {
    final files = _matches(libRaw, [
      'lib/app',
      'lib/features',
    ], RegExp(r'Clipboard\.setData')).keys.toSet();
    expect(
      files.difference({_clipboardOwner}),
      isEmpty,
      reason:
          'FB-14 Clipboard.setData outside $_clipboardOwner — '
          'use copyToClipboard',
    );
  });

  test('diagnostics go through log()', () {
    final files = _matches(libRaw, [
      'lib',
    ], RegExp(r'(?<![\w.])(?:print|debugPrint)\(')).keys.toSet();
    expect(
      files.difference({_logOwner}),
      isEmpty,
      reason:
          'ERR-06 print/debugPrint outside $_logOwner — call log() from '
          'lib/core/log.dart',
    );
    final developer = [
      for (final MapEntry(key: file, value: src) in libRaw.entries)
        if (_usesDeveloperLog(src)) file,
    ];
    expect(
      developer,
      isEmpty,
      reason: 'ERR-06 dart:developer log — call log() from lib/core/log.dart',
    );
  });

  test('app modal overlays funnel through app_overlays.dart', () {
    final hits = _matches(
      libRaw,
      ['lib'],
      RegExp(
        '(?<![A-Za-z])'
        '(showDialog|showModalBottomSheet|showCupertinoDialog|'
        'showCupertinoModalPopup|showGeneralDialog|showMenu|'
        'showLicensePage|showDatePicker|showTimePicker|showSearch|'
        'ModalSheetRoute|ModalSheetPage|CupertinoModalSheetRoute)'
        r'\s*[<(]',
      ),
    );
    final violations = <String>[];
    hits.forEach((file, symbols) {
      if (file == _overlaysOwner) return;
      final allowed = _overlayAllowList[file] ?? const <String>{};
      final extra = symbols.difference(allowed);
      if (extra.isNotEmpty) violations.add('$file: ${extra.join(', ')}');
    });
    expect(
      violations,
      isEmpty,
      reason:
          'FB-02 raw overlay entries outside $_overlaysOwner — use '
          'showAppDialog / showAppBottomSheet / AppMenuButton:\n'
          '${violations.join('\n')}',
    );
  });

  test('system UI has exactly one owner', () {
    final hits = _matches(
      libRaw,
      ['lib'],
      RegExp(
        r'SystemChrome\.|SystemUiOverlayStyle\(|'
        r'AnnotatedRegion\s*<SystemUiOverlayStyle>',
      ),
    );
    expect(
      hits.keys.toSet().difference({_systemUiOwner}),
      isEmpty,
      reason:
          'SYS-01 raw system UI calls outside $_systemUiOwner: '
          '${hits.keys.toSet().difference({_systemUiOwner}).join(', ')} — '
          'use funcSystemBarsStyle / FuncSystemBars / setSystemUiMode',
    );
  });

  test('Hero uses only the shared illustHeroTag family', () {
    final files = _matches(libRaw, [
      'lib',
    ], RegExp(r'(?<![A-Za-z])Hero\(')).keys.toSet();
    expect(
      files,
      _heroFiles,
      reason:
          'TRANS-07 Hero callsites must stay in the shared illustHeroTag '
          'family — tag new Heroes with illustHeroTag or update the census',
    );
    final plain = RegExp(
      r'Hero\(\s*tag: [^,]+,\s*curve: MotionTokens\.spatialCurve,',
    );
    final turning = RegExp(
      r'Hero\(\s*tag: [^,]+,\s*curve: (\w+),\s*reverseCurve: \1,',
    );
    for (final file in files) {
      final src = libRaw[file]!;
      final turns = turning.allMatches(src).length;
      expect(
        plain.allMatches(src).length + turns,
        RegExp(r'(?<![A-Za-z])Hero\(').allMatches(src).length,
        reason: 'TRANS-09 every artwork Hero flies on the spatial curve: $file',
      );
      if (turns > 0) {
        expect(src, contains(' = illustHeroCurve(context);'), reason: file);
      }
    }
  });

  test('motion durations live only in MotionTokens (pinned census)', () {
    final counts = <String, int>{};
    final pattern = RegExp(r'Duration\s*\(\s*milliseconds', multiLine: true);
    for (final MapEntry(key: file, value: src) in ArchSourceCache.under(
      libNoComments,
      ['lib/app', 'lib/features'],
    )) {
      final n = pattern.allMatches(src).length;
      if (n > 0) counts[file] = n;
    }
    expect(
      counts,
      _durationCensus,
      reason:
          'MOTION-01 hard-coded ms durations outside the census — route '
          'animation durations through MotionTokens or pin the non-motion '
          'use here',
    );
  });

  test('no merge-conflict markers in lib/, test/ or .trellis/spec/', () {
    final marker = RegExp(r'^(<{7}|>{7})', multiLine: true);
    final violations = <String>[
      for (final MapEntry(key: path, value: src) in {
        ...libRaw,
        ...ArchSourceCache.testRaw(),
        ...ArchSourceCache.specRaw(),
      }.entries)
        if (marker.hasMatch(src)) path,
    ];
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('a filled icon with an outlined twin marks a state', () {
    final iconSources = {
      for (final MapEntry(key: file, value: src) in libNoComments.entries)
        if (file != 'lib/app/icons/app_icons.dart' &&
            file != 'lib/app/icons/ui_icons.dart')
          file: src,
    };
    final rawIcons = <String, Set<String>>{};
    iconSources.forEach((file, src) {
      for (final match in _icon.allMatches(src)) {
        (rawIcons[file] ??= {}).add('Icons.${match[1]}');
      }
      for (final match in _rawLucide.allMatches(src)) {
        (rawIcons[file] ??= {}).add('FLucideIcons.${match[1]}');
      }
    });
    expect(
      rawIcons,
      isEmpty,
      reason:
          'THEME-16 app UI uses AppIcons or UiIcons (no raw Material Icons.* '
          'or unbridged FLucideIcons.* outside lib/app/icons/)',
    );

    final usedApp = {
      for (final src in iconSources.values)
        for (final match in _appIcon.allMatches(src)) match[1]!,
    };
    final filledApp = <String, Set<String>>{};
    iconSources.forEach((file, src) {
      for (final match in _appIcon.allMatches(src)) {
        final name = match[1]!;
        if (name.endsWith('Filled') &&
            usedApp.contains(name.substring(0, name.length - 6))) {
          (filledApp[file] ??= {}).add(name);
        }
      }
    });
    expect(
      filledApp,
      _appFilledStates,
      reason:
          'THEME-16 a custom AppIcon uses the outlined twin at rest — '
          'the *Filled twin marks a state or selected destination',
    );
  });

  test('every icon button has a tooltip', () {
    final untitled = <String, int>{};
    libNoComments.forEach((file, src) {
      if (file == 'lib/app/icons/app_icons.dart' ||
          file == 'lib/app/icons/ui_icons.dart') {
        return;
      }
      for (final match in _iconButton.allMatches(src)) {
        if (!_topLevelArguments(src, match.end).contains('tooltip:')) {
          untitled[file] = (untitled[file] ?? 0) + 1;
        }
      }
    });
    expect(
      untitled,
      _untitledButtons,
      reason:
          'THEME-17 an icon button names its action in a localized '
          'tooltip; pin one that labels itself through Semantics',
    );
  });

  test('duration tokens are read through MotionTokens.resolve', () {
    final tokens = _durationToken
        .allMatches(libRaw[_tokensFile]!)
        .map((m) => m[1]!)
        .toList();
    expect(tokens, isNotEmpty, reason: 'token scan found nothing');
    final raw = RegExp('MotionTokens\\.(?:${tokens.join('|')})(?!\\w)');

    final counts = _rawMotionReads(libNoComments, raw, _resolveCall);
    expect(
      counts,
      _rawMotionTokenCensus,
      reason:
          'MOTION-01 a duration token is read without MotionTokens.resolve '
          '— wrap it, or pin the file in the census with a reason',
    );
  });

  test('spring tokens are read through MotionTokens.spring', () {
    expect(
      _rawMotionReads(libNoComments, RegExp(r'MotionSpring\.\w+'), _springCall),
      isEmpty,
      reason:
          'MOTION-03 a MotionSpring is read directly — go through '
          'MotionTokens.spring or springCurve so the speed and the motion gate '
          'apply',
    );
  });

  test('spacing and radius literals use ParfaitSpacing/ParfaitShape', () {
    final spacingCounts = <String, int>{};
    final sizedBoxCounts = <String, int>{};
    final fontSizeCounts = <String, int>{};
    for (final MapEntry(key: file, value: src) in ArchSourceCache.under(
      libNoComments,
      ['lib/app', 'lib/features'],
    )) {
      if (file.startsWith('lib/app/theme/') ||
          file.startsWith('lib/app/ui/tokens/')) {
        continue;
      }
      final hits = _spacingCall
          .allMatches(src)
          .where((m) => _violatesSpacing(src, m.end))
          .length;
      if (hits > 0) spacingCounts[file] = hits;
      var sbHits = 0;
      for (final m in _sizedBoxCall.allMatches(src)) {
        final args = _topLevelArguments(src, m.end);
        if (_sizedBoxDim
            .allMatches(args)
            .any((d) => double.parse(d[1]!) != 0)) {
          sbHits++;
        }
      }
      if (sbHits > 0) sizedBoxCounts[file] = sbHits;
      final fsHits = _fontSizeLiteral.allMatches(src).length;
      if (fsHits > 0) fontSizeCounts[file] = fsHits;
    }
    expect(
      spacingCounts,
      _spacingAllowList,
      reason:
          'THEME-12 spacing/radius literals must resolve to '
          'ParfaitSpacing/ParfaitShape; file-specific exceptions go in '
          '_spacingAllowList with a reason',
    );
    expect(
      sizedBoxCounts,
      _sizedBoxAllowList,
      reason:
          'THEME-12 SizedBox(width:/height:/dimension:) gaps must use '
          'ParfaitSpacing; structural geometry exceptions go in '
          '_sizedBoxAllowList',
    );
    expect(
      fontSizeCounts,
      _fontSizeAllowList,
      reason:
          'THEME-12 fontSize literals must come from ParfaitTypography; '
          'structural exceptions go in _fontSizeAllowList',
    );
  });

  test('hand-written ListTile rows match the design whitelist', () {
    final counts = <String, int>{};
    for (final MapEntry(key: file, value: src) in ArchSourceCache.under(
      libRaw,
      ['lib/features/settings'],
    )) {
      final n = RegExp(r'ListTile\(').allMatches(src).length;
      if (n > 0) counts[file] = n;
    }
    expect(
      counts,
      _listTileAllowList,
      reason:
          'SET-03 hand-written ListTile( outside the whitelist — use the shared '
          'settings row components, or pin the new row here with a reason',
    );
  });

  void expectNoFiles(
    Map<String, String> sources,
    Pattern pattern,
    String reason, {
    bool Function(String file)? where,
  }) {
    final hits = [
      for (final MapEntry(key: file, value: src) in sources.entries)
        if ((where == null || where(file)) &&
            pattern.allMatches(src).isNotEmpty)
          file,
    ];
    expect(hits, isEmpty, reason: '$reason:\n${hits.join('\n')}');
  }

  test('SettingsSection is gone from lib/', () {
    expectNoFiles(
      libRaw,
      'SettingsSection',
      'SET-01 SettingsSection was removed — use SettingsGroup',
    );
  });

  test('no segmented buttons', () {
    expectNoFiles(
      libRaw,
      _segmented,
      'NAV-17 segmented button in lib — use tabs, SettingsMenuTile, a '
      'switch or buttons instead',
    );
  });

  test('page top bars are AppTopBar', () {
    expectNoFiles(
      libRaw,
      _rawBar,
      'NAV-18 raw AppBar in a page — use AppTopBar instead',
      where: (f) => f != _topBarOwner,
    );
  });

  test('spinners go through ParfaitSpinner', () {
    expectNoFiles(
      libNoComments,
      RegExp(r'(?<![A-Za-z_])CircularProgressIndicator\('),
      'Use ParfaitSpinner instead of raw CircularProgressIndicator',
      where: (f) => f != 'lib/app/ui/controls/parfait_spinner.dart',
    );
  });

  test('package:forui is completely removed from lib/, test/, and pubspec', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(
      RegExp(r'^\s*forui:', multiLine: true).hasMatch(pubspec),
      isFalse,
      reason: 'Remove forui from pubspec.yaml — UI lives in lib/app/ui/',
    );
    expectNoFiles(
      {...libNoComments, ...ArchSourceCache.testRaw()},
      RegExp(r'''import\s+['"]package:forui/'''),
      'package:forui/ has been removed — use lib/app/ui/ primitives',
      where: (f) => f != 'test/architecture/ui_conventions_test.dart',
    );
  });

  test('lib/core, lib/app/icons, system_colors, and context menu bar stay free of Material', () {
    expectNoFiles(
      libNoComments,
      RegExp(r'''import\s+['"]package:(?:material_ui|flutter/material)'''),
      'Keep core, icons, system_colors, and parfait_context_menu_bar free of Material imports',
      where: (f) =>
          f.startsWith('lib/core/') ||
          f.startsWith('lib/app/icons/') ||
          f == 'lib/app/theme/system_colors.dart' ||
          f == 'lib/app/ui/overlays/parfait_context_menu_bar.dart',
    );
  });

  test(
    'superellipse clipping uses ClipRSuperellipse, not ShapeBorderClipper',
    () {
      expectNoFiles(
        libNoComments,
        RegExp(r'ShapeBorderClipper\([\s\S]{0,160}RoundedSuperellipseBorder'),
        'Use hardware ClipRSuperellipse instead of ClipPath(ShapeBorderClipper('
        'RoundedSuperellipseBorder))',
      );
    },
  );

  test('material_ui imports stay strictly inside the shrinking ratchet', () {
    final pattern = RegExp(
      r'''import\s+['"]package:(?:material_ui|flutter/material)''',
    );
    final actual = {
      for (final MapEntry(key: file, value: src) in libNoComments.entries)
        // Flutter 3.50's gen-l10n emits `package:material_ui` in the generated
        // AppLocalizations.localizationsDelegates helper; keep the 5-file
        // ratchet scoped to hand-written lib/ files.
        if (file != 'lib/l10n/app_localizations.dart' && pattern.hasMatch(src))
          file,
    };
    expect(
      materialImportAllowList.length,
      5,
      reason:
          'Level-2 de-Materialization is closed at exactly 5 terminal '
          'host/input files in lib/',
    );
    expect(
      actual.where(
        (f) => f.startsWith('lib/features/') || f.startsWith('lib/core/'),
      ),
      isEmpty,
      reason: 'lib/features/ and lib/core/ must have 0 Material imports',
    );
    final added = actual.difference(materialImportAllowList);
    final stale = materialImportAllowList.difference(actual);
    expect(
      added,
      isEmpty,
      reason:
          'New material_ui import outside the shrinking ratchet — use '
          'lib/app/ui/ primitives instead:\n${added.join('\n')}',
    );
    expect(
      stale,
      isEmpty,
      reason:
          'Shrink _material_ratchet.dart — these files no longer import '
          'material_ui:\n${stale.join('\n')}',
    );
  });

  test('uses-material-design is removed from pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(
      pubspec.contains('uses-material-design'),
      isFalse,
      reason:
          'Remove uses-material-design from pubspec.yaml — all icons come '
          'from assets/icon.ttf (AppIcons / UiIcons)',
    );
  });

  test(
    'retired Material widgets stay banned outside terminal UI allowlist',
    () {
      final violations = <String>[];
      for (final MapEntry(key: file, value: src) in libNoComments.entries) {
        final allowed = _retiredMaterialUiAllowList[file] ?? const <String>{};
        final matches = _retiredMaterialWidgets
            .allMatches(src)
            .map((m) => m.group(0)!.trim())
            .toSet();
        final extra = matches.difference(allowed);
        if (extra.isNotEmpty) violations.add('$file: ${extra.join(', ')}');
        final unused = allowed.difference(matches);
        if (unused.isNotEmpty) {
          violations.add('$file: stale allowlist ${unused.join(', ')}');
        }
        if (RegExp(r'(?<![A-Za-z0-9_])Colors\.').hasMatch(src)) {
          violations.add('$file: Colors.');
        }
        if (!file.startsWith('lib/l10n/app_localizations') &&
            src.contains('MaterialLocalizations')) {
          violations.add('$file: MaterialLocalizations');
        }
        if (RegExp(r'(?<![A-Za-z0-9_])TabController\b').hasMatch(src)) {
          violations.add('$file: TabController');
        }
        if (src.contains('package:smooth_sheets')) {
          violations.add('$file: package:smooth_sheets');
        }
      }
      expect(
        violations,
        isEmpty,
        reason:
            'Retired Material widgets must stay inside '
            '_retiredMaterialUiAllowList (and shrink unused entries):\n'
            '${violations.join('\n')}',
      );
    },
  );

  test('retired tokens, host boundaries, and overlay theme capture hold', () {
    expectNoFiles(
      libRaw,
      RegExp(r'\b(?:FuncShape|FuncSpacing|FuncTokens|DangerFilledButton)\b'),
      'THEME-01/12 retired Func*/DangerFilledButton symbols — use Parfait*',
    );
    expectNoFiles(
      libNoComments,
      'material_host_adapter.dart',
      'THEME-01 lib/features/** must not import material_host_adapter.dart',
      where: (f) => f.startsWith('lib/features/'),
    );
    expectNoFiles(
      libNoComments,
      RegExp(r'\bTheme\.(?:maybe)?[Oo]f\s*\('),
      'THEME-01 Theme.of(context) is locked to app.dart and '
      'material_host_adapter.dart — read ParfaitTheme.of(context)',
      where: (f) =>
          f != 'lib/app/app.dart' &&
          f != 'lib/app/ui/theme/material_host_adapter.dart',
    );
    final hostRe = RegExp(
      r'\b(RawDialogRoute|OverlayEntry)\s*(?:<[^>]*>)?\s*\(',
    );
    final popupRe = RegExp(r'\bextends\s+(?:PopupRoute|RawDialogRoute)\b');
    final themesRe = RegExp(r'\bCapturedThemes\s+\w+');
    final pushRe = RegExp(
      r'(?:Navigator(?:\.(?:maybe)?of\([^)]*\))?\??|\b\w*[Nn]avigator\w*)'
      r'\.push\s*(?:<[^>]*>)?\s*\(',
    );
    final captureRe = RegExp(r'\bInheritedTheme\.capture\s*\(');
    final missingCapture = <String>[];
    for (final MapEntry(key: file, value: raw) in libNoComments.entries) {
      if (!hostRe.hasMatch(raw) && !popupRe.hasMatch(raw)) continue;
      final src = stripDartComments(raw, blankStrings: true);
      for (final m in popupRe.allMatches(src)) {
        final brace = src.indexOf('{', m.end);
        final body = brace < 0 ? '' : _balancedBlock(src, brace);
        if (!themesRe.hasMatch(body) || !body.contains('.wrap(')) {
          missingCapture.add('$file (PopupRoute class body)');
        }
      }
      final hosts = hostRe.allMatches(src).toList();
      for (final m in hosts) {
        if (!_balancedBlock(src, m.end - 1).contains('.wrap(')) {
          missingCapture.add('$file (${m[1]})');
        }
      }
      final overlays = hosts.where((m) => m[1] == 'OverlayEntry').length;
      final dialogs = hosts.length - overlays;
      final pushes = pushRe.allMatches(src).length;
      final needed = overlays + (pushes > dialogs ? pushes : dialogs);
      final captures = captureRe.allMatches(src).length;
      if (captures < needed) {
        missingCapture.add('$file ($captures/$needed captures)');
      }
    }
    expect(
      missingCapture,
      isEmpty,
      reason:
          'THEME-01 overlay/popup routes must capture and wrap '
          'InheritedThemes via InheritedTheme.capture:\n'
          '${missingCapture.join('\n')}',
    );
  });

  test('SettingsPaperScope is retired in favor of SurfaceScope', () {
    expectNoFiles(
      libNoComments,
      'SettingsPaperScope',
      'SettingsPaperScope has been retired — use SurfaceScope',
    );
  });

  test('ParfaitButton.iconCircle calls supply a non-empty tooltip', () {
    final pattern = RegExp(r'ParfaitButton\.iconCircle\(');
    final emptyTooltip = RegExp(r'''tooltip:\s*(?:''|"")''');
    final violations = <String>[];
    for (final MapEntry(key: file, value: src) in libNoComments.entries) {
      for (final match in pattern.allMatches(src)) {
        final args = _topLevelArguments(src, match.end);
        if (!args.contains('tooltip:') || emptyTooltip.hasMatch(args)) {
          violations.add(file);
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          'THEME-17 ParfaitButton.iconCircle requires a localized non-empty '
          'tooltip:\n${violations.join('\n')}',
    );
  });

  test('build() never constructs FutureBuilder(future: PackageInfo.fromPlatform())', () {
    expectNoFiles(
      libNoComments,
      RegExp(r'FutureBuilder[\s\S]{0,200}PackageInfo\.fromPlatform\s*\('),
      'Use packageInfoProvider in widget builds instead of constructing '
      'FutureBuilder(future: PackageInfo.fromPlatform())',
    );
  });
}
