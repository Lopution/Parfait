// Tier 1 static performance & platform hygiene ratchets over lib/:
//   - Bare offscreen / saveLayer primitives (use DirectOpacity / DirectFade /
//     LiquidGlassFade; existing owner sites are pinned and shrink-only)
//   - Unsnapped SlideTransition / FractionalTranslation / AnimatedSlide on motion
//     and chrome hot paths (pixel-snap via PixelSnappedOffsetAnimation /
//     snapFractionalAxis / snapOffset)
//   - ParfaitSelectionArea / SelectionArea files with scroll views lacking
//     SelectionContainer.disabled
//   - Non-sticky SystemUiMode.immersive ban (keep SystemUiMode.immersiveSticky)
//   - Direct uncached Image.memory / Image.file / Image.network and
//     parfait_icon.png Image.asset / AssetImage decode-bound ratchet

import 'package:flutter_test/flutter_test.dart';

import '_source_cache.dart';

// ── Allowlists (exact equality: fail on new/increased AND stale entries) ────

/// Bare offscreen/saveLayer hits pinned to approved internal sites.
const _saveLayerAllowList = <String, int>{
  // 2x ColorFiltered + 1x ImageFiltered in hidden 8x8 GPU warmup patch.
  'lib/app/startup_gate.dart': 3,
  // Clip.antiAliasWithSaveLayer predicate inside glassDrawsOffscreen().
  'lib/app/ui/glass/liquid_glass_replay.dart': 1,
  // Static AmbientTone ColorFiltered inside RepaintBoundary.
  'lib/app/widgets/scrollable_form_shell.dart': 1,
};

const _slideHotPaths = <String>[
  'lib/app/motion/',
  'lib/app/ui/chrome/',
  'lib/app/ui/overlays/',
  'lib/app/navigation/',
  'lib/app/widgets/tab_swipe_switcher.dart',
  'lib/app/widgets/feed/desktop_inspectable_gallery.dart',
  'lib/features/illust/detail/widgets/detail_action_bar.dart',
  'lib/features/illust/detail/widgets/detail_overlay_frame.dart',
  'lib/features/profile/profile_header_delegate.dart',
];

/// Every motion/chrome hot-path slide is pixel-snapped (zero allowlist entries).
const _unsnappedSlideAllowList = <String, int>{};

/// Files with `(Parfait)?SelectionArea(` and a scroll view lacking
/// `SelectionContainer.disabled` (shrink-only).
const _selectionAreaScrollAllowList = <String>{
  // Wraps viewer infoList ListView.
  'lib/features/illust/viewer/image_viewer_chrome.dart',
  // Same file contains a separate ListView plus prose Column selection.
  'lib/features/novel/novel_page.dart',
  'lib/features/onboarding/user_agreement_page.dart', // prose agreement ListView
  // Same file contains a separate ListView plus SettingsGroup selection.
  'lib/features/settings/pages/about_licenses_page.dart',
};

/// Direct `Image.memory`/`file`/`network` and `parfait_icon.png`
/// `Image.asset`/`AssetImage` sites lacking `cacheWidth`/`cacheHeight`.
const _uncachedImageAllowList = <String, int>{
  // 2x 1x1 _pixel Image.memory GPU warmup patch.
  'lib/app/startup_gate.dart': 2,
  // Static AssetImage('assets/branding/parfait_icon.png') fed to BlurredImage.
  'lib/app/widgets/scrollable_form_shell.dart': 1,
};

// ── Patterns & helpers ──────────────────────────────────────────────────────

final _saveLayerPattern = RegExp(
  r'(?<![A-Za-z0-9_])(?:'
  r'Opacity|AnimatedOpacity|SliverOpacity|SliverAnimatedOpacity|'
  r'FadeTransition|SliverFadeTransition|ShaderMask|ColorFiltered|'
  r'ImageFiltered|BackdropFilter'
  r')\s*\(|'
  r'\bClip\.antiAliasWithSaveLayer\b',
);

final _slideCall = RegExp(
  r'(?<![A-Za-z0-9_])(?:'
  r'SlideTransition|FractionalTranslation|AnimatedSlide'
  r')\s*\(',
);

final _slideArgKey = RegExp(r'^(?:position|translation|offset)\s*:');
final _privateIdent = RegExp(r'\b_[A-Za-z0-9_]+\b');

final _snapMarker = RegExp(
  r'\b(?:PixelSnappedOffsetAnimation|snapFractionalAxis|snapOffset)\b',
);

final _selectionAreaCall = RegExp(
  r'(?<![A-Za-z0-9_])(?:Parfait)?SelectionArea\s*\(',
);
final _scrollListPattern = RegExp(
  r'\b(?:ListView|CustomScrollView|GridView|NestedScrollView|'
  r'DeferredCacheListView|DeferredCacheScrollView|'
  r'SliverList|SliverGrid)\b',
);
final _selectionDisabledPattern = RegExp(r'\bSelectionContainer\.disabled\b');

final _nonStickyImmersive = RegExp(r'\bSystemUiMode\.immersive\b');

final _directImageCall = RegExp(
  r'(?<![A-Za-z0-9_])Image\.(?:memory|file|network)\s*\(',
);
final _assetImageCall = RegExp(
  r'(?<![A-Za-z0-9_])(?:Image\.asset|AssetImage)\s*\(',
);
final _cacheBoundParam = RegExp(r'\bcache(?:Width|Height)\s*:');

int _skipString(String src, int start) {
  final c = src[start];
  final quote = src.startsWith(c * 3, start) ? c * 3 : c;
  final raw = start > 0 && src[start - 1] == 'r';
  var i = start + quote.length;
  while (i < src.length && !src.startsWith(quote, i)) {
    i += !raw && src[i] == r'\' ? 2 : 1;
  }
  return i < src.length ? i + quote.length : src.length;
}

/// Returns the balanced slice enclosed by the delimiter opened before [start].
String _delimBody(String src, int start, String open, String close) {
  var depth = 0;
  var i = start;
  while (i < src.length) {
    final c = src[i];
    if (c == "'" || c == '"') {
      i = _skipString(src, i);
      continue;
    }
    if (c == open) {
      depth++;
    } else if (c == close) {
      if (depth == 0) return src.substring(start, i);
      depth--;
    }
    i++;
  }
  return src.substring(start);
}

/// Extracts only the top-level `position:`/`translation:`/`offset:` argument
/// expression (never descending into `child:` or nested calls).
String _slideArgExpr(String args) {
  var depth = 0;
  var segStart = 0;
  for (var i = 0; i <= args.length; i++) {
    final atEnd = i == args.length;
    final c = atEnd ? ',' : args[i];
    if (!atEnd && '([{'.contains(c)) {
      depth++;
    } else if (!atEnd && ')]}'.contains(c)) {
      depth--;
    } else if (c == ',' && depth == 0) {
      final seg = args.substring(segStart, i).trimLeft();
      final m = _slideArgKey.firstMatch(seg);
      if (m != null) return seg.substring(m.end);
      segStart = i + 1;
    }
  }
  return '';
}

/// True when the slide offset arg itself uses a snap helper, or references a
/// private helper class / field assignment in [src] that uses one.
bool _isSlideSnapped(String src, String expr) {
  if (_snapMarker.hasMatch(expr)) return true;
  for (final m in _privateIdent.allMatches(expr)) {
    final name = RegExp.escape(m.group(0)!);
    for (final cls in RegExp('class\\s+$name\\b[^{]*\\{').allMatches(src)) {
      if (_snapMarker.hasMatch(_delimBody(src, cls.end, '{', '}'))) return true;
    }
    for (final assign in RegExp('\\b$name\\s*=[^;]*;').allMatches(src)) {
      if (_snapMarker.hasMatch(assign.group(0)!)) return true;
    }
  }
  return false;
}

Map<String, int> _countMatches(
  Iterable<MapEntry<String, String>> entries,
  int Function(String src) count,
) {
  final counts = <String, int>{};
  for (final MapEntry(key: file, value: src) in entries) {
    final n = count(src);
    if (n > 0) counts[file] = n;
  }
  return counts;
}

void main() {
  final libNoComments = ArchSourceCache.libNoComments();
  final libCodeOnly = <String, String>{
    for (final MapEntry(key: file, value: src)
        in ArchSourceCache.libRaw().entries)
      file: stripDartComments(src, blankStrings: true),
  };

  test('offscreen saveLayer primitives stay pinned to approved sites', () {
    final counts = _countMatches(
      libCodeOnly.entries,
      (src) => _saveLayerPattern.allMatches(src).length,
    );
    expect(
      counts,
      _saveLayerAllowList,
      reason:
          'Avoid bare Opacity/AnimatedOpacity/SliverOpacity/FadeTransition/'
          'ShaderMask/ColorFiltered/ImageFiltered/BackdropFilter/'
          'Clip.antiAliasWithSaveLayer — use DirectOpacity / '
          'DirectFadeTransition / LiquidGlassFade or shrink '
          '_saveLayerAllowList when an existing site is removed',
    );
  });

  test('motion and chrome slides snap to physical pixels', () {
    final counts = _countMatches(
      ArchSourceCache.under(libCodeOnly, _slideHotPaths),
      (src) => _slideCall
          .allMatches(src)
          .where(
            (m) => !_isSlideSnapped(
              src,
              _slideArgExpr(_delimBody(src, m.end, '(', ')')),
            ),
          )
          .length,
    );
    expect(
      counts,
      _unsnappedSlideAllowList,
      reason:
          'Unsnapped SlideTransition/FractionalTranslation/AnimatedSlide on a '
          'motion/chrome hot path — snap offsets via '
          'PixelSnappedOffsetAnimation / snapFractionalAxis / snapOffset '
          '(or shrink _unsnappedSlideAllowList when fixed)',
    );
  });

  test('SelectionArea files with scroll lists isolate non-prose subtrees', () {
    final hits = <String>{
      for (final MapEntry(key: file, value: src) in libCodeOnly.entries)
        if (_selectionAreaCall.hasMatch(src) &&
            _scrollListPattern.hasMatch(src) &&
            !_selectionDisabledPattern.hasMatch(src))
          file,
    };
    expect(
      hits,
      _selectionAreaScrollAllowList,
      reason:
          'Files combining (Parfait)?SelectionArea with ListView/'
          'CustomScrollView/GridView/NestedScrollView/SliverList/SliverGrid '
          'must guard non-prose subtrees with SelectionContainer.disabled '
          '(shrink allowlist on fix)',
    );
  });

  test('SystemUiMode.immersive stays forbidden (use immersiveSticky)', () {
    final hits = [
      for (final MapEntry(key: file, value: src) in libCodeOnly.entries)
        if (_nonStickyImmersive.hasMatch(src)) file,
    ];
    expect(
      hits,
      isEmpty,
      reason:
          'Use SystemUiMode.immersiveSticky (intercepted by '
          'lib/app/system_ui.dart for ColorOS/Realme/OxygenOS), never '
          'non-sticky SystemUiMode.immersive:\n${hits.join('\n')}',
    );
  });

  test('direct Image.* calls specify decode bounds', () {
    final counts = <String, int>{};
    for (final MapEntry(key: file, value: src) in libNoComments.entries) {
      final blanked = libCodeOnly[file]!;
      var n = 0;
      for (final m in _directImageCall.allMatches(blanked)) {
        if (!_cacheBoundParam.hasMatch(_delimBody(blanked, m.end, '(', ')'))) {
          n++;
        }
      }
      for (final m in _assetImageCall.allMatches(src)) {
        final args = _delimBody(src, m.end, '(', ')');
        if (!args.contains('parfait_icon.png')) continue;
        if (_cacheBoundParam.hasMatch(args)) continue;
        final prefix = src.substring(m.start > 64 ? m.start - 64 : 0, m.start);
        if (m.group(0)!.startsWith('AssetImage') &&
            RegExp(r'\bResizeImage(?:\.resizeIfNeeded)?\s*\([^)]*$')
                .hasMatch(prefix)) {
          continue;
        }
        n++;
      }
      if (n > 0) counts[file] = n;
    }
    expect(
      counts,
      _uncachedImageAllowList,
      reason:
          'Direct Image.memory/file/network and parfait_icon.png '
          'Image.asset/AssetImage calls must set cacheWidth or cacheHeight '
          '(shrink _uncachedImageAllowList when sites are bounded)',
    );
  });
}
