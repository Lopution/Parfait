import 'package:flutter/widgets.dart';

/// Parfait's spacing and rhythm scale (`THEME-12`).
///
/// Mirrors and extends `FuncSpacing` so `lib/app/ui/` widgets never hard-code
/// non-zero padding or margin literals.
abstract final class ParfaitSpacing {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
  static const double touchMin = 48;

  static const EdgeInsets zero = EdgeInsets.zero;
  static const EdgeInsets allXs = EdgeInsets.all(xs);
  static const EdgeInsets allSm = EdgeInsets.all(sm);
  static const EdgeInsets allMd = EdgeInsets.all(md);
  static const EdgeInsets allLg = EdgeInsets.all(lg);
  static const EdgeInsets allXl = EdgeInsets.all(xl);
  static const EdgeInsets allXxl = EdgeInsets.all(xxl);

  static const EdgeInsets dialogPadding = EdgeInsets.all(xxl);
  static const EdgeInsets rowPadding = EdgeInsets.symmetric(
    horizontal: lg,
    vertical: md,
  );
  static const EdgeInsets pillPadding = EdgeInsets.symmetric(
    horizontal: md,
    vertical: sm,
  );
}
