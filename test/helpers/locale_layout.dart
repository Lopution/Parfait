import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/widgets/fit_label.dart';
import 'package:parfait/l10n/app_localizations.dart';
import 'package:parfait/l10n/app_localizations_delegates.dart';

import 'layout_fonts.dart';

/// Screen and font size each matrix cell runs at.
enum LayoutProfile {
  /// A typical 1080×2340 phone at the default font size.
  regular(Size(360, 780), 1.0),

  /// 320dp wide (a 720p screen, or a larger "display size") with a larger
  /// font: the tightest layout the app supports.
  compact(Size(320, 568), 1.3);

  const LayoutProfile(this.size, this.textScale);

  final Size size;
  final double textScale;
}

/// Registers [name] once per supported locale × [LayoutProfile], named
/// `name [ru/compact]`. Runs only under `test/locale_layout/`, where the
/// real fonts are loaded.
///
/// The tightest cell (`ru/compact`: longest UI copy on a 320dp screen at 1.3×
/// text scale) stays untagged so every PR runs it; the other 7 locale×profile
/// cells carry the `matrix` tag for nightly and l10n/route/theme PR runs.
void localeLayoutMatrix(
  String name,
  Future<void> Function(
    WidgetTester tester,
    Locale locale,
    LayoutProfile profile,
  )
  body,
) {
  for (final locale in AppLocalizations.supportedLocales) {
    for (final profile in LayoutProfile.values) {
      final isPrCore =
          locale.languageCode == 'ru' && profile == LayoutProfile.compact;
      testWidgets('$name [${locale.toLanguageTag()}/${profile.name}]', (
        tester,
      ) async {
        tester.view
          ..physicalSize = profile.size
          ..devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = profile.textScale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await body(tester, locale, profile);
      }, tags: isPrCore ? null : const ['matrix']);
    }
  }
}

/// The app theme with the harness fallback fonts, in [locale]. Providers
/// come from [container] when the test drives state through it, otherwise
/// from a fresh scope with [overrides].
Widget localeLayoutApp({
  required Locale locale,
  required Widget home,
  List<Override> overrides = const [],
  ProviderContainer? container,
}) {
  final app = MaterialApp(
    theme: replicaTheme(
      Brightness.light,
      fontFamily: layoutFontFamily,
      fontFamilyFallback: layoutFontFallback,
    ),
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: appLocalizationsDelegates,
    home: home,
  );
  return container == null
      ? ProviderScope(overrides: overrides, child: app)
      : UncontrolledProviderScope(
          // A scope registers with its container once, at mount: a new
          // container needs a new scope, or its disposals fall back to timers.
          key: ObjectKey(container),
          container: container,
          child: app,
        );
}

/// Lets entrances and fades finish, stopping early once no frame is
/// scheduled. Not `pumpAndSettle`: skeleton shimmer loops forever.
Future<void> settleLayout(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 100));
  for (var i = 1; i < 10 && tester.binding.hasScheduledFrame; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// UI text — a paragraph equal to one of [locale]'s l10n messages — must
/// be whole: not cut by `maxLines`, not squeezed shorter than its lines,
/// a single line not wider than its box, and not shrunk below
/// [LabelFit.minScale] by a transform such as `FittedBox`. The one
/// exception is a [FitLabel] in the compact profile, which ellipsizes past
/// its floor with a tooltip. User content (titles, names, tags) may
/// ellipsize and is not checked. Layout errors (overflow) fail too.
void expectLocaleLayoutIntact(
  WidgetTester tester, {
  required Locale locale,
  required LayoutProfile profile,
}) {
  final exception = tester.takeException();
  expect(
    exception,
    isNull,
    reason:
        '[${locale.toLanguageTag()}/${profile.name}] layout error\n  '
        '${_overflowingFlexes().join('\n  ')}',
  );
  final messages = LocaleMessages.of(locale);
  final problems = <String>[];
  for (final element in find.byType(RichText).evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
    final key = messages.keyOf(text);
    if (key == null) continue;
    if (profile == LayoutProfile.compact && _inside<FitLabel>(element)) {
      continue;
    }
    // A text field's floating label shrinks to 0.75 by the Material spec.
    final defect = paragraphDefect(
      paragraph,
      checkScale: !_inside<InputDecorator>(element),
    );
    if (defect == null) continue;
    problems.add(
      '"$text" ($key): $defect\n    in ${_ancestry(element).join(' < ')}',
    );
  }
  expect(
    problems,
    isEmpty,
    reason:
        '[${locale.toLanguageTag()}/${profile.name}] UI text is not '
        'whole:\n  ${problems.join('\n  ')}',
  );
}

/// [expectLocaleLayoutIntact] down the whole page: lazy lists only build
/// what is on screen, so the page's main vertical scrollable (the first in
/// tree order) is stepped by most of a viewport until its end, checking at
/// every stop.
Future<void> expectPageLayoutIntact(
  WidgetTester tester, {
  required Locale locale,
  required LayoutProfile profile,
}) async {
  expectLocaleLayoutIntact(tester, locale: locale, profile: profile);
  final scrollables = find.byWidgetPredicate(
    (widget) =>
        widget is Scrollable && widget.axisDirection == AxisDirection.down,
  );
  if (scrollables.evaluate().isEmpty) return;
  final position = tester.state<ScrollableState>(scrollables.first).position;
  while (position.pixels < position.maxScrollExtent) {
    position.jumpTo(
      math.min(
        position.pixels + position.viewportDimension * 0.8,
        position.maxScrollExtent,
      ),
    );
    await tester.pump();
    if (tester.binding.hasScheduledFrame) {
      await settleLayout(tester);
    }
    expectLocaleLayoutIntact(tester, locale: locale, profile: profile);
  }
}

/// What is wrong with a laid-out UI text paragraph, or null.
String? paragraphDefect(RenderParagraph paragraph, {bool checkScale = true}) {
  const slack = 0.5;
  if (paragraph.didExceedMaxLines) return 'cut by maxLines';
  final size = paragraph.size;
  if (paragraph.getMaxIntrinsicHeight(size.width) > size.height + slack) {
    return 'clipped: needs '
        '${paragraph.getMaxIntrinsicHeight(size.width).toStringAsFixed(1)}'
        'px of height, has ${size.height.toStringAsFixed(1)}px';
  }
  final singleLine = paragraph.maxLines == 1 || !paragraph.softWrap;
  if (singleLine &&
      paragraph.getMaxIntrinsicWidth(double.infinity) > size.width + slack) {
    return 'wider than its box: needs '
        '${paragraph.getMaxIntrinsicWidth(double.infinity).toStringAsFixed(1)}'
        'px, has ${size.width.toStringAsFixed(1)}px';
  }
  if (!checkScale) return null;
  final scale = _scaleToRoot(paragraph);
  if (scale < LabelFit.minScale - 1e-3) {
    return 'shrunk to ${scale.toStringAsFixed(2)} by a transform';
  }
  return null;
}

/// Horizontal scale of [paragraph] in screen space.
double _scaleToRoot(RenderObject paragraph) {
  final matrix = paragraph.getTransformTo(null);
  final dx =
      MatrixUtils.transformPoint(matrix, const Offset(1, 0)) -
      MatrixUtils.transformPoint(matrix, Offset.zero);
  return math.sqrt(dx.dx * dx.dx + dx.dy * dx.dy);
}

/// Rows and columns whose children run past their box: an overflow
/// error names only the size, this names the place.
List<String> _overflowingFlexes() {
  final found = <String>[];
  for (final element in find.byWidgetPredicate((w) => w is Flex).evaluate()) {
    final flex = element.renderObject! as RenderFlex;
    if (!flex.hasSize) continue;
    final horizontal = flex.direction == Axis.horizontal;
    var extent = 0.0;
    flex.visitChildren((child) {
      final size = (child as RenderBox).size;
      extent += horizontal ? size.width : size.height;
    });
    final available = horizontal ? flex.size.width : flex.size.height;
    if (extent <= available + 0.5) continue;
    found.add(
      '${element.widget.runtimeType} needs ${extent.toStringAsFixed(1)}px, '
      'has ${available.toStringAsFixed(1)}px\n    in '
      '${_ancestry(element).join(' < ')}',
    );
  }
  return found;
}

bool _inside<T extends Widget>(Element element) {
  var found = false;
  element.visitAncestorElements((ancestor) {
    found = ancestor.widget is T;
    return !found;
  });
  return found;
}

/// The nearest ancestor widget types, for locating a failure.
List<String> _ancestry(Element element) {
  final types = <String>[];
  element.visitAncestorElements((ancestor) {
    final type = ancestor.widget.runtimeType.toString();
    if (!type.startsWith('_')) types.add(type);
    return types.length < 4;
  });
  return types;
}

/// A locale's l10n messages, read from its ARB file, matched against
/// paragraph text: plain messages by equality, messages with `{name}`
/// placeholders by pattern.
class LocaleMessages {
  LocaleMessages._(this._exact, this._patterns);

  static final _cache = <String, LocaleMessages>{};
  static final _letter = RegExp(r'\p{L}', unicode: true);

  static LocaleMessages of(Locale locale) =>
      _cache[locale.languageCode] ??= _load(locale.languageCode);

  static LocaleMessages _load(String language) {
    final file = File('lib/l10n/app_$language.arb');
    final arb = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    final exact = <String, String>{};
    final patterns = <(RegExp, String, int)>[];
    final placeholder = RegExp(r'\{\w+\}');
    for (final MapEntry(:key, :value) in arb.entries) {
      if (key.startsWith('@') || value is! String) continue;
      if (!value.contains(placeholder)) {
        exact[value] = key;
        continue;
      }
      // A message that is placeholders plus punctuation ("{action}:
      // {reason}") would claim any user text with that punctuation.
      if (!value.replaceAll(placeholder, '').contains(_letter)) continue;
      final pattern = value
          .split(placeholder)
          .map(RegExp.escape)
          .join('(?:.|\\n)+?');
      final literal = value.replaceAll(placeholder, '').length;
      patterns.add((RegExp('^$pattern\$'), key, literal));
    }
    return LocaleMessages._(exact, patterns);
  }

  final Map<String, String> _exact;

  /// Pattern, key, and the length of the message's own text.
  final List<(RegExp, String, int)> _patterns;

  /// Memoizes pattern lookups (including negative hits) so repeated layout
  /// checks across scroll stops and cases skip scanning all regex patterns.
  final _lookupCache = <String, String?>{};

  /// The key whose message [text] is, or null for other text. Of several
  /// matching patterns the one with the most text of its own wins: "共 12
  /// 页" is "共 {count} 页", not "{count} 页" with "共 12" as the count.
  String? keyOf(String text) {
    if (text.isEmpty) return null;
    final exact = _exact[text];
    if (exact != null) return exact;
    if (_lookupCache.containsKey(text)) return _lookupCache[text];
    String? best;
    var bestLiteral = -1;
    for (final (pattern, key, literal) in _patterns) {
      if (literal > bestLiteral && pattern.hasMatch(text)) {
        best = key;
        bestLiteral = literal;
      }
    }
    return _lookupCache[text] = best;
  }
}
