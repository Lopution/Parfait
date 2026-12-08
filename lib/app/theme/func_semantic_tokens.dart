import 'package:flutter/widgets.dart';

/// Fixed spacing scale. Pages must pick from this ladder instead of
/// inventing one-off paddings.
abstract final class FuncSpacing {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;
}

/// Named corner radii so cards, controls, tags and sheets stay clearly tiered.
abstract final class FuncShape {
  static const BorderRadius card = BorderRadius.all(Radius.circular(12));
  static const BorderRadius panel = BorderRadius.all(Radius.circular(16));

  /// Corner badges over artwork (R-18, page count, AI).
  static const BorderRadius badge = BorderRadius.all(Radius.circular(6));

  /// Novel list covers (regular 68×88 and compact 56×72 rows).
  static const BorderRadius cover = BorderRadius.all(Radius.circular(6));
  static const BorderRadius coverCompact = BorderRadius.all(Radius.circular(4));

  static const BorderRadius control = BorderRadius.all(Radius.circular(10));
  static const BorderRadius pill = BorderRadius.all(Radius.circular(999));
  static const BorderRadius dialog = BorderRadius.all(Radius.circular(18));
  static const BorderRadius sheet = BorderRadius.vertical(
    top: Radius.circular(22),
  );

  /// All-corner radius for floating modal sheets (continuous superellipse).
  static const BorderRadius sheetFloating = BorderRadius.all(
    Radius.circular(26),
  );

  /// Continuous-curvature superellipse shape for cards, overlays, and menus.
  static RoundedSuperellipseBorder superellipse(
    BorderRadius radius, {
    BorderSide side = BorderSide.none,
  }) => RoundedSuperellipseBorder(borderRadius: radius, side: side);
}

/// Digits of equal width, so a changing number does not shift its
/// neighbours (counts, page numbers, progress).
extension TabularFigures on TextStyle {
  TextStyle get tabular =>
      copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
}
