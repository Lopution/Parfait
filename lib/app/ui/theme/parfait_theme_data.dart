import 'package:flutter/widgets.dart';

import '../../../core/platform/platform_caps.dart';
import '../../../core/settings/theme_appearance_settings.dart';
import '../tokens/parfait_color_engine.dart';
import '../tokens/parfait_typography.dart';

/// Fine-grained subscription aspects for [ParfaitTheme] so color-only or
/// chrome-only changes avoid rebuilding unrelated subtrees.
enum ParfaitThemeAspect { colors, typography, chrome }

/// Complete immutable Parfait design-system theme (zero `material_ui` import).
@immutable
class ParfaitThemeData {
  const ParfaitThemeData({
    required this.brightness,
    required this.platform,
    required this.colors,
    required this.typography,
    required this.accentPalette,
    required this.colorStyle,
    this.customAccentArgb,
    this.systemAccentSeed,
    this.pureBlack = false,
    this.preferPureBlackDark = false,
  });

  factory ParfaitThemeData.resolve({
    required Brightness brightness,
    TargetPlatform? platform,
    bool pureBlack = false,
    AccentPalette accentPalette = AccentPalette.sakura,
    int? customAccentArgb,
    ThemeColorStyle colorStyle = ThemeColorStyle.vivid,
    Color? systemAccentSeed,
    Locale? locale,
    String? fontFamily,
    List<String>? fontFamilyFallback,
  }) {
    final resolvedPlatform = platform ?? PlatformCaps.system().targetPlatform;
    final colors = ParfaitColorEngine.resolve(
      brightness: brightness,
      pureBlack: pureBlack,
      accentPalette: accentPalette,
      customAccentArgb: customAccentArgb,
      colorStyle: colorStyle,
      systemAccentSeed: systemAccentSeed,
    );
    final typography = ParfaitTypography.resolve(
      textPrimary: colors.textPrimary,
      textSecondary: colors.textSecondary,
      platform: resolvedPlatform,
      locale: locale,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
    );
    return ParfaitThemeData(
      brightness: brightness,
      platform: resolvedPlatform,
      colors: colors,
      typography: typography,
      accentPalette: accentPalette,
      colorStyle: colorStyle,
      customAccentArgb: customAccentArgb,
      systemAccentSeed: systemAccentSeed,
      pureBlack: brightness == Brightness.dark && pureBlack,
      preferPureBlackDark: pureBlack,
    );
  }

  final Brightness brightness;
  final TargetPlatform platform;
  final ParfaitColorTokens colors;
  final ParfaitTypography typography;
  final AccentPalette accentPalette;
  final ThemeColorStyle colorStyle;
  final int? customAccentArgb;
  final Color? systemAccentSeed;
  final bool pureBlack;
  final bool preferPureBlackDark;

  bool get isDark => brightness == Brightness.dark;

  ParfaitThemeData copyWith({
    Brightness? brightness,
    TargetPlatform? platform,
    ParfaitColorTokens? colors,
    ParfaitTypography? typography,
    AccentPalette? accentPalette,
    ThemeColorStyle? colorStyle,
    int? customAccentArgb,
    Color? systemAccentSeed,
    bool? pureBlack,
    bool? preferPureBlackDark,
  }) {
    return ParfaitThemeData(
      brightness: brightness ?? this.brightness,
      platform: platform ?? this.platform,
      colors: colors ?? this.colors,
      typography: typography ?? this.typography,
      accentPalette: accentPalette ?? this.accentPalette,
      colorStyle: colorStyle ?? this.colorStyle,
      customAccentArgb: customAccentArgb ?? this.customAccentArgb,
      systemAccentSeed: systemAccentSeed ?? this.systemAccentSeed,
      pureBlack: pureBlack ?? this.pureBlack,
      preferPureBlackDark: preferPureBlackDark ?? this.preferPureBlackDark,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ParfaitThemeData &&
        other.brightness == brightness &&
        other.platform == platform &&
        other.colors == colors &&
        other.typography == typography &&
        other.accentPalette == accentPalette &&
        other.colorStyle == colorStyle &&
        other.customAccentArgb == customAccentArgb &&
        other.systemAccentSeed == systemAccentSeed &&
        other.pureBlack == pureBlack &&
        other.preferPureBlackDark == preferPureBlackDark;
  }

  @override
  int get hashCode => Object.hash(
    brightness,
    platform,
    colors,
    typography,
    accentPalette,
    colorStyle,
    customAccentArgb,
    systemAccentSeed,
    pureBlack,
    preferPureBlackDark,
  );
}

typedef ParfaitThemeFallbackLookup = ParfaitThemeData? Function(
  BuildContext context,
);

/// Root & scoped [InheritedModel] & [InheritedTheme] exposing [ParfaitThemeData]
/// with zero per-frame lerp overhead (discrete switches cross-fade via `ThemeCrossFade`).
class ParfaitTheme extends InheritedModel<ParfaitThemeAspect>
    implements InheritedTheme {
  const ParfaitTheme({super.key, required this.data, required super.child});

  final ParfaitThemeData data;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      ParfaitTheme(data: data, child: child);

  /// Optional adapter registered by `material_host_adapter.dart` so legacy
  /// bare `MaterialApp(theme: replicaTheme(...))` widget tests resolve the
  /// exact brightness/palette without importing `material_ui` here.
  static ParfaitThemeFallbackLookup? fallbackLookup;

  static ParfaitThemeData? maybeOf(
    BuildContext context, {
    ParfaitThemeAspect? aspect,
  }) {
    final model = InheritedModel.inheritFrom<ParfaitTheme>(
      context,
      aspect: aspect,
    );
    if (model != null) return model.data;
    return fallbackLookup?.call(context);
  }

  static ParfaitThemeData of(
    BuildContext context, {
    ParfaitThemeAspect? aspect,
  }) {
    final resolved = maybeOf(context, aspect: aspect);
    if (resolved != null) return resolved;
    final brightness =
        MediaQuery.maybePlatformBrightnessOf(context) ?? Brightness.light;
    return ParfaitThemeData.resolve(brightness: brightness);
  }

  static ParfaitColorTokens colorsOf(BuildContext context) =>
      of(context, aspect: ParfaitThemeAspect.colors).colors;

  static ParfaitTypography typographyOf(BuildContext context) =>
      of(context, aspect: ParfaitThemeAspect.typography).typography;

  static TargetPlatform platformOf(BuildContext context) =>
      of(context, aspect: ParfaitThemeAspect.chrome).platform;

  @override
  bool updateShouldNotify(ParfaitTheme oldWidget) => oldWidget.data != data;

  @override
  bool updateShouldNotifyDependent(
    ParfaitTheme oldWidget,
    Set<ParfaitThemeAspect> dependencies,
  ) {
    final prev = oldWidget.data;
    if (dependencies.contains(ParfaitThemeAspect.colors) &&
        prev.colors != data.colors) {
      return true;
    }
    if (dependencies.contains(ParfaitThemeAspect.typography) &&
        prev.typography != data.typography) {
      return true;
    }
    if (!dependencies.contains(ParfaitThemeAspect.chrome)) return false;
    return prev.platform != data.platform ||
        prev.brightness != data.brightness ||
        prev.pureBlack != data.pureBlack ||
        prev.preferPureBlackDark != data.preferPureBlackDark ||
        prev.accentPalette != data.accentPalette ||
        prev.customAccentArgb != data.customAccentArgb ||
        prev.systemAccentSeed != data.systemAccentSeed ||
        prev.colorStyle != data.colorStyle;
  }
}

/// Resolves [ParfaitThemeData] overridden with a custom reader palette
/// (such as Novel Reader Paper/Sepia/Night).
ParfaitThemeData parfaitThemeForCustomSurface({
  required ParfaitThemeData base,
  required Brightness brightness,
  required Color background,
  required Color foreground,
  required Color secondary,
}) {
  final baseBody = base.typography.bodyMedium;
  final resolved = ParfaitThemeData.resolve(
    brightness: brightness,
    platform: base.platform,
    pureBlack: base.preferPureBlackDark,
    accentPalette: base.accentPalette,
    customAccentArgb: base.customAccentArgb,
    colorStyle: base.colorStyle,
    systemAccentSeed: base.systemAccentSeed,
    fontFamily: baseBody.fontFamily,
    fontFamilyFallback: baseBody.fontFamilyFallback,
  );
  final c = resolved.colors;
  return resolved.copyWith(
    typography: ParfaitTypography.resolve(
      textPrimary: foreground,
      textSecondary: secondary,
      platform: base.platform,
      fontFamily: baseBody.fontFamily,
      fontFamilyFallback: baseBody.fontFamilyFallback,
    ),
    colors: ParfaitColorTokens(
      brightness: brightness,
      pureBlack: c.pureBlack,
      surfaces: ParfaitSurfaceSet(
        pageGallery: background,
        pageGrouped: background,
        group: c.surfaces.group,
        inset: c.surfaces.inset,
        insetDeep: c.surfaces.insetDeep,
        floating: c.surfaces.floating,
      ),
      elevatedSurfaces: c.elevatedSurfaces,
      textPrimary: foreground,
      textSecondary: secondary,
      textTertiary: foreground.withValues(
        alpha: brightness == Brightness.dark ? 0.58 : 0.62,
      ),
      accentFill: c.accentFill,
      onAccent: c.onAccent,
      accentGraphic: c.accentGraphic,
      accentText: c.accentText,
      accentSoft: c.accentSoft,
      accentSoftBorder: c.accentSoftBorder,
      bookmarked: c.bookmarked,
      success: c.success,
      onSuccess: c.onSuccess,
      successSoft: c.successSoft,
      warning: c.warning,
      onWarning: c.onWarning,
      warningSoft: c.warningSoft,
      danger: c.danger,
      onDanger: c.onDanger,
      dangerSoft: c.dangerSoft,
      info: c.info,
      onInfo: c.onInfo,
      infoSoft: c.infoSoft,
      hoverOverlay: c.hoverOverlay,
      pressOverlay: c.pressOverlay,
      focusRing: c.focusRing,
      divider: foreground.withValues(alpha: 0.12),
      specularBorder: c.specularBorder,
      scrim: c.scrim,
    ),
  );
}
