import 'package:flutter/widgets.dart';

import '../../core/settings/theme_appearance_settings.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_color_engine.dart';
import 'func_tokens.dart';

const _windowsZhFallback = <String>[
  'Segoe UI Variable',
  'Segoe UI',
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'Yu Gothic UI',
];

const _windowsJaFallback = <String>[
  'Segoe UI Variable',
  'Segoe UI',
  'Yu Gothic UI',
  'Meiryo',
  'Microsoft YaHei UI',
];

const _windowsOtherFallback = <String>[
  'Segoe UI Variable',
  'Segoe UI',
  'Microsoft YaHei UI',
  'Yu Gothic UI',
];

const _linuxZhFallback = <String>[
  'Noto Sans',
  'Ubuntu',
  'Cantarell',
  'Noto Sans CJK SC',
  'Source Han Sans SC',
  'WenQuanYi Micro Hei',
  'Noto Sans CJK JP',
];

const _linuxJaFallback = <String>[
  'Noto Sans',
  'Ubuntu',
  'Cantarell',
  'Noto Sans CJK JP',
  'Source Han Sans JP',
  'Noto Sans CJK SC',
];

const _linuxOtherFallback = <String>[
  'Noto Sans',
  'Ubuntu',
  'Cantarell',
  'Noto Sans CJK SC',
  'Noto Sans CJK JP',
];

/// Returns the locale-aware system CJK font fallback chain for Windows and
/// Linux without bundling any font assets (THEME-02, `0` `material_ui`).
///
/// Android, iOS, and macOS return `null` to preserve their ROM / PingFang /
/// SF Pro platform typography and engine fallback chain.
List<String>? platformFontFamilyFallback(
  TargetPlatform platform, {
  Locale? locale,
}) {
  final language = locale?.languageCode.toLowerCase();
  return switch (platform) {
    TargetPlatform.windows => switch (language) {
      'zh' => _windowsZhFallback,
      'ja' => _windowsJaFallback,
      _ => _windowsOtherFallback,
    },
    TargetPlatform.linux => switch (language) {
      'zh' => _linuxZhFallback,
      'ja' => _linuxJaFallback,
      _ => _linuxOtherFallback,
    },
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.macOS ||
    TargetPlatform.fuchsia => null,
  };
}

/// Resolves the contrast-guarded text/indicator accent for [brightness] and
/// optional [systemAccent] / [appearance], falling back to Parfait's default
/// sakura accents (`0` `material_ui`).
Color replicaAccentFor(
  Brightness brightness, {
  Color? systemAccent,
  bool pureBlack = false,
  ThemeAppearanceSettings appearance = ThemeAppearanceSettings.defaults,
}) {
  final dark = brightness == Brightness.dark;
  if (systemAccent == null &&
      appearance.accentPalette == AccentPalette.sakura &&
      appearance.colorStyle == ThemeColorStyle.vivid) {
    return dark ? FuncTokens.darkAccent : FuncTokens.lightAccent;
  }
  if (systemAccent != null &&
      appearance.accentPalette == AccentPalette.sakura &&
      appearance.colorStyle == ThemeColorStyle.vivid) {
    final containerHighest = dark && pureBlack
        ? FuncTokens.darkPureBlackContainerHighest
        : (dark
              ? FuncTokens.darkContainerHighest
              : FuncTokens.lightContainerHighest);
    return ensureReadableAccent(
      systemAccent,
      containerHighest,
      goLighter: dark,
    );
  }
  return ParfaitThemeData.resolve(
    brightness: brightness,
    pureBlack: pureBlack,
    accentPalette: appearance.accentPalette,
    customAccentArgb: appearance.customAccentArgb,
    colorStyle: appearance.colorStyle,
    systemAccentSeed: systemAccent,
  ).colors.accentText;
}

/// Adjusts [foreground] HSL lightness toward darker (light theme) or lighter
/// (dark theme) until WCAG contrast against [background] reaches [minRatio],
/// preserving colors that already pass untouched.
Color ensureReadableAccent(
  Color foreground,
  Color background, {
  required bool goLighter,
  double minRatio = 4.5,
}) {
  if (ParfaitColorEngine.contrastRatio(foreground, background) >= minRatio) {
    return foreground;
  }
  final hsl = HSLColor.fromColor(foreground);
  var lightness = hsl.lightness;
  var adjusted = foreground;
  for (var i = 0; i < 45; i++) {
    lightness = (lightness + (goLighter ? 0.02 : -0.02)).clamp(0.0, 1.0);
    adjusted = hsl.withLightness(lightness).toColor();
    if (ParfaitColorEngine.contrastRatio(adjusted, background) >= minRatio) {
      return adjusted;
    }
    if (lightness <= 0.0 || lightness >= 1.0) break;
  }
  return adjusted;
}
