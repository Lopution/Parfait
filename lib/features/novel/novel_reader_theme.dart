import 'package:flutter/widgets.dart';

import '../../app/theme/func_tokens.dart';
import '../../app/ui/theme/material_host_adapter.dart';
import '../../app/ui/theme/parfait_theme_data.dart';
import '../../core/novel/reader_settings.dart';

(ParfaitThemeData, NovelReaderPalette, double, ParfaitThemeData)? _themeCache;

/// Builds a palette-matched [ParfaitThemeData] for the novel reader stage so
/// reader surfaces (`paper`, `sepia`, `night`) never inherit
/// opposite-brightness foregrounds, buttons, links, or semantic tokens from the
/// outer app theme (`0` `material_ui`).
ParfaitThemeData novelReaderParfaitTheme(
  ParfaitThemeData base,
  NovelReaderPalette palette, {
  required double hintAlpha,
}) {
  final brightness = palette.brightness;
  if (brightness == null) return base;
  final cached = _themeCache;
  if (cached != null &&
      cached.$1 == base &&
      cached.$2 == palette &&
      cached.$3 == hintAlpha) {
    return cached.$4;
  }
  final dark = brightness == Brightness.dark;
  final background =
      palette.background ??
      (dark ? FuncTokens.darkBackground : FuncTokens.lightBackground);
  final foreground =
      palette.foreground ?? (dark ? FuncTokens.darkText : FuncTokens.lightText);
  final secondary = foreground.withValues(alpha: hintAlpha);
  final resolved = parfaitThemeForCustomSurface(
    base: base,
    brightness: brightness,
    background: background,
    foreground: foreground,
    secondary: secondary,
  );
  _themeCache = (base, palette, hintAlpha, resolved);
  return resolved;
}
