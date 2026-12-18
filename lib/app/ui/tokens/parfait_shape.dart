import 'package:flutter/widgets.dart';

/// Continuous-curvature superellipse corner radii for Parfait's custom UI
/// foundation (`THEME-12`).
abstract final class ParfaitShape {
  /// Compact novel covers (56×72 rows).
  static const BorderRadius coverCompact = BorderRadius.all(Radius.circular(4));

  /// Corner badges over artwork (R-18, page count, AI) and keyboard keycaps.
  static const BorderRadius badge = BorderRadius.all(Radius.circular(6));

  /// Regular novel and action-sheet covers (68×88 rows).
  static const BorderRadius cover = BorderRadius.all(Radius.circular(6));

  /// Crisp artwork thumbnail framing (cards, hero transitions, skeletons).
  static const BorderRadius artwork = BorderRadius.all(Radius.circular(12));

  static const BorderRadius chip = BorderRadius.all(Radius.circular(12));
  static const BorderRadius control = BorderRadius.all(Radius.circular(14));
  static const BorderRadius card = BorderRadius.all(Radius.circular(16));
  static const BorderRadius menu = BorderRadius.all(Radius.circular(22));
  static const BorderRadius group = BorderRadius.all(Radius.circular(24));
  static const BorderRadius sheetDocked = BorderRadius.vertical(
    top: Radius.circular(28),
  );
  static const BorderRadius dialog = BorderRadius.all(Radius.circular(32));
  static const BorderRadius sheetFloating = BorderRadius.all(
    Radius.circular(34),
  );
  static const BorderRadius pill = BorderRadius.all(Radius.circular(999));

  /// Continuous-curvature superellipse border matching [radius].
  static RoundedSuperellipseBorder superellipse(
    BorderRadiusGeometry radius, {
    BorderSide side = BorderSide.none,
  }) => RoundedSuperellipseBorder(borderRadius: radius, side: side);
}
