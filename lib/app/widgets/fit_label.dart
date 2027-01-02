import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../ui/primitives/parfait_tooltip.dart';

/// One shared text scale for a group of compact labels (bottom bar
/// destinations, segments): the widest label decides, so every label in the
/// group renders at the same size. Computed by the host from the slot width
/// it lays out — [FitLabel] itself never measures, so it works inside
/// widgets that query intrinsic sizes (a `LayoutBuilder` cannot).
@immutable
final class LabelFit {
  const LabelFit({required this.scale, required this.truncates});

  /// The labels fit at their natural size.
  static const none = LabelFit(scale: 1, truncates: false);

  /// Below this the text gets hard to read; past it labels ellipsize.
  static const double minScale = 0.8;

  /// Fits the widest of [labels] in [slotWidth]. An unbounded slot (a
  /// horizontally scrolling row) never scales. [style] and [locale] are the
  /// ones the labels paint in: [paintedStyle] and
  /// `Localizations.maybeLocaleOf`, as for [measureLabel].
  static LabelFit group({
    required Iterable<String> labels,
    required TextStyle style,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required double slotWidth,
    Locale? locale,
  }) {
    if (!slotWidth.isFinite) return none;
    final widest = labels.fold(
      0.0,
      (widest, label) => math.max(
        widest,
        measureLabel(label, style, textScaler, textDirection, locale: locale),
      ),
    );
    if (widest <= slotWidth) return none;
    // Glyph advances at the scaled font size round a hair wider than the
    // linear estimate; the slack keeps the widest label from ellipsizing.
    final room = slotWidth - _scaleSlack;
    final scale = math.max(room / widest, minScale);
    return LabelFit(scale: scale, truncates: widest * minScale > room);
  }

  static const _scaleSlack = 1.0;

  /// The single-line width [FitLabel] draws [label] at before scaling.
  /// Remembered: the bottom bar, the tab bars and every follow button
  /// measure the same few labels in each build. [locale] is the one the
  /// text paints in (`Localizations.maybeLocaleOf`): it picks the glyphs
  /// of characters shared between languages.
  static Object _metricsKey(TextStyle s) => (
    s.fontFamily,
    s.fontSize,
    s.fontWeight,
    s.fontStyle,
    s.letterSpacing,
    s.wordSpacing,
    s.locale,
    s.fontFamilyFallback?.join('\u0000'),
    s.fontFeatures?.map((f) => '${f.feature}=${f.value}').join(','),
    s.fontVariations?.map((v) => '${v.axis}=${v.value}').join(','),
  );

  static double measureLabel(
    String label,
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection, {
    Locale? locale,
  }) {
    final key = (label, _metricsKey(style), textScaler, textDirection, locale);
    final known = _widths[key];
    if (known != null) return known;
    _forgetOnFontChange();
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      maxLines: 1,
    )..layout();
    final width = painter.maxIntrinsicWidth;
    painter.dispose();
    if (_widths.length >= _maxWidths) _widths.remove(_widths.keys.first);
    return _widths[key] = width;
  }

  /// [style] as a [Text] paints it under [context]'s [MediaQuery]: bold
  /// when the system asks for bold text, with the platform's letter and
  /// word spacing overrides. Measuring without them, a label can paint
  /// wider than measured.
  static TextStyle paintedStyle(BuildContext context, TextStyle style) {
    final bold = MediaQuery.boldTextOf(context);
    return style
        .merge(bold ? const TextStyle(fontWeight: FontWeight.bold) : null)
        .merge(
          TextStyle(
            letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
            wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
          ),
        );
  }

  /// Widest painted single-line width among [labels] under [context], rounded
  /// up to a whole logical pixel so multi-state labels hold a steady slot.
  static double maxWidth(
    BuildContext context,
    Iterable<String> labels,
    TextStyle style,
  ) {
    final painted = paintedStyle(context, style);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    var widest = 0.0;
    for (final label in labels) {
      final w = measureLabel(label, painted, scaler, direction, locale: locale);
      if (w > widest) widest = w;
    }
    return widest.ceilToDouble();
  }

  /// Widths [measureLabel] laid out, oldest first.
  static final _widths =
      <(String, Object, TextScaler, TextDirection, Locale?), double>{};
  static const _maxWidths = 256;
  static bool _watchingFonts = false;

  /// A font that loads or changes can change every width.
  static void _forgetOnFontChange() {
    if (_watchingFonts) return;
    _watchingFonts = true;
    PaintingBinding.instance.systemFonts.addListener(_widths.clear);
  }

  final double scale;
  final bool truncates;

  /// [base] times [scale]: what [FitLabel] draws with. Measure through it
  /// for the exact painted width.
  TextScaler scaler(TextScaler base) =>
      scale == 1 ? base : _ScaledTextScaler(base, scale);

  @override
  bool operator ==(Object other) =>
      other is LabelFit && other.scale == scale && other.truncates == truncates;

  @override
  int get hashCode => Object.hash(scale, truncates);
}

/// A single-line label drawn at its group's [LabelFit]: the ambient text
/// scaler times [LabelFit.scale] (keeping Android's non-linear font
/// scaling), ellipsized past the floor with a tooltip carrying the full
/// text. Measure with [LabelFit.group] using the style the label is drawn
/// in: [style] merged over the ambient default text style, or the ambient
/// style alone when [style] is null (a button supplying its own).
class FitLabel extends StatelessWidget {
  const FitLabel(
    this.text, {
    super.key,
    required this.fit,
    this.style,
    this.textAlign = TextAlign.center,
  });

  final String text;
  final LabelFit fit;
  final TextStyle? style;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      text,
      style: style,
      textAlign: textAlign,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textScaler: fit.scaler(MediaQuery.textScalerOf(context)),
    );
    // Screen readers already read the paragraph's full text.
    return fit.truncates
        ? ParfaitTooltip(
            message: text,
            excludeFromSemantics: true,
            child: label,
          )
        : label;
  }
}

@immutable
final class _ScaledTextScaler extends TextScaler {
  const _ScaledTextScaler(this.base, this.factor);

  final TextScaler base;
  final double factor;

  @override
  double scale(double fontSize) => base.scale(fontSize) * factor;

  @override
  // TextScaler still declares this getter; only base's own can forward it.
  // ignore: deprecated_member_use
  double get textScaleFactor => base.textScaleFactor * factor;

  @override
  bool operator ==(Object other) =>
      other is _ScaledTextScaler &&
      other.base == base &&
      other.factor == factor;

  @override
  int get hashCode => Object.hash(base, factor);
}
