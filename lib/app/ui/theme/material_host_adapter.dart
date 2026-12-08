import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../theme/func_tokens.dart';
import '../../theme/replica_theme.dart';
import '../../theme/system_colors.dart';
import '../chrome/parfait_scaffold.dart';
import '../tokens/parfait_color_engine.dart';
import '../tokens/parfait_typography.dart';
import 'parfait_theme_data.dart';
import 'surface_scope.dart';

/// Bridges [ParfaitThemeData] into Material's [ThemeData.extensions] so bare
/// `MaterialApp(theme: replicaTheme(...))` widget tests resolve the exact
/// ambient [ParfaitThemeData] without needing an explicit ancestor.
class ParfaitThemeExtension extends ThemeExtension<ParfaitThemeExtension> {
  const ParfaitThemeExtension(this.data);

  final ParfaitThemeData data;

  @override
  ParfaitThemeExtension copyWith({ParfaitThemeData? data}) =>
      ParfaitThemeExtension(data ?? this.data);

  @override
  ParfaitThemeExtension lerp(ParfaitThemeExtension? other, double t) =>
      t < 0.5 || other == null ? this : other;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ParfaitThemeExtension && other.data == data);

  @override
  int get hashCode => data.hashCode;
}

bool _fallbackRegistered = false;

/// Registers the [ThemeExtension] lookup fallback used by [ParfaitTheme.maybeOf].
void ensureParfaitMaterialFallbackRegistered() {
  if (_fallbackRegistered) return;
  _fallbackRegistered = true;
  ParfaitScaffold.hostSurfaceBridge = (child) =>
      Material(type: MaterialType.transparency, child: child);
  ParfaitTheme.fallbackLookup = (context) {
    final theme = Theme.of(context);
    final ext = theme.extension<ParfaitThemeExtension>();
    if (ext != null) return ext.data;
    return ParfaitThemeData.resolve(
      brightness: theme.brightness,
      platform: theme.platform,
    );
  };
}

/// Builds the minimal neutered Material host [ThemeData] backed by
/// [ParfaitThemeData] (`#2` of the 5 allowed `material_ui` terminal host files).
///
/// Material ripples and stock chrome decorations are silenced; [ParfaitTheme]
/// is the visual authority across the app.
ThemeData replicaTheme(
  Brightness brightness, {
  ColorScheme? systemColors,
  Color? systemAccent,
  bool pureBlack = false,
  List<String>? fontFamilyFallback,
  Locale? locale,
  TargetPlatform? platform,
  ThemeAppearanceSettings appearance = ThemeAppearanceSettings.defaults,
  ParfaitThemeData? parfaitData,
}) {
  ensureParfaitMaterialFallbackRegistered();
  final baseTheme = ThemeData(brightness: brightness, platform: platform);
  final resolvedPlatform = baseTheme.platform;
  final effectiveFallback =
      fontFamilyFallback ??
      platformFontFamilyFallback(resolvedPlatform, locale: locale);
  final dark = brightness == Brightness.dark;
  final oled = dark && pureBlack;
  final customAppearance =
      appearance.accentPalette != AccentPalette.sakura ||
      appearance.colorStyle != ThemeColorStyle.vivid;
  final effectiveSystemSeed = systemAccent ?? systemColors?.primary;
  final resolvedParfait =
      parfaitData ??
      ParfaitThemeData.resolve(
        brightness: brightness,
        platform: resolvedPlatform,
        pureBlack: pureBlack,
        accentPalette: appearance.accentPalette,
        customAccentArgb: appearance.customAccentArgb,
        colorStyle: appearance.colorStyle,
        systemAccentSeed: effectiveSystemSeed,
        locale: locale,
        fontFamilyFallback: effectiveFallback,
      );
  final colors = resolvedParfait.colors;
  final (
    background,
    containerLowest,
    containerLow,
    container,
    containerHigh,
    containerHighest,
  ) = appearance.colorStyle == ThemeColorStyle.tinted
      ? (
          colors.surfaces.pageGallery,
          colors.surfaces.group,
          colors.surfaces.pageGrouped,
          colors.surfaces.inset,
          colors.surfaces.floating,
          colors.surfaces.insetDeep,
        )
      : oled
      ? (
          FuncTokens.darkPureBlackBackground,
          FuncTokens.darkPureBlackContainerLowest,
          FuncTokens.darkPureBlackContainerLow,
          FuncTokens.darkPureBlackContainer,
          FuncTokens.darkPureBlackContainerHigh,
          FuncTokens.darkPureBlackContainerHighest,
        )
      : dark
      ? (
          FuncTokens.darkBackground,
          FuncTokens.darkContainerLowest,
          FuncTokens.darkContainerLow,
          FuncTokens.darkContainer,
          FuncTokens.darkContainerHigh,
          FuncTokens.darkContainerHighest,
        )
      : (
          FuncTokens.lightBackground,
          FuncTokens.lightContainerLowest,
          FuncTokens.lightContainerLow,
          FuncTokens.lightContainer,
          FuncTokens.lightContainerHigh,
          FuncTokens.lightContainerHighest,
        );

  final inverseSurface = dark
      ? FuncTokens.darkInverseSurface
      : FuncTokens.lightInverseSurface;
  final onInverseSurface = dark
      ? FuncTokens.darkOnInverseSurface
      : FuncTokens.lightOnInverseSurface;
  final text = dark ? FuncTokens.darkText : FuncTokens.lightText;
  final subdued = dark ? FuncTokens.darkSubdued : FuncTokens.lightSubdued;
  final textSecondary = dark
      ? FuncTokens.darkTextSecondary
      : FuncTokens.lightTextSecondary;

  final accent = replicaAccentFor(
    brightness,
    systemAccent: effectiveSystemSeed,
    pureBlack: pureBlack,
    appearance: appearance,
  );
  final onBrand = customAppearance
      ? colors.onAccent
      : (systemColors?.onPrimary ??
            (effectiveSystemSeed != null ? colors.onAccent : FuncTokens.white));
  final inversePrimary = customAppearance || effectiveSystemSeed != null
      ? ensureReadableAccent(
          systemColors?.inversePrimary ?? colors.accentGraphic,
          inverseSurface,
          goLighter: !dark,
        )
      : (dark ? FuncTokens.darkInversePrimary : FuncTokens.lightInversePrimary);

  final seeded = ColorScheme.fromSeed(
    seedColor: customAppearance
        ? colors.accentGraphic
        : (effectiveSystemSeed ?? FuncTokens.primary),
    brightness: brightness,
  );
  final colorScheme = seeded.copyWith(
    primary: accent,
    primaryContainer:
        systemColors?.primaryContainer ??
        (dark
            ? FuncTokens.darkPrimaryContainer
            : FuncTokens.lightPrimaryContainer),
    onPrimaryContainer:
        systemColors?.onPrimaryContainer ??
        (dark
            ? FuncTokens.darkOnPrimaryContainer
            : FuncTokens.lightOnPrimaryContainer),
    inversePrimary: inversePrimary,
    surfaceTint: systemColors?.surfaceTint ?? seeded.surfaceTint,
    secondary: textSecondary,
    surface: background,
    surfaceContainerLowest: containerLowest,
    surfaceContainerLow: containerLow,
    surfaceContainer: container,
    surfaceContainerHigh: containerHigh,
    surfaceContainerHighest: containerHighest,
    onPrimary: onBrand,
    secondaryContainer: containerHighest,
    onSecondary: background,
    onSecondaryContainer: text,
    onSurface: text,
    onSurfaceVariant: textSecondary,
    inverseSurface: inverseSurface,
    onInverseSurface: onInverseSurface,
    outline: subdued,
    outlineVariant: subdued,
    error: dark ? FuncTokens.darkError : FuncTokens.lightError,
    onError: dark ? FuncTokens.darkOnError : FuncTokens.white,
    shadow: dark ? FuncTokens.darkShadow : FuncTokens.lightShadow,
  );

  final baseText = baseTheme.textTheme.apply(
    bodyColor: text,
    displayColor: text,
  );
  TextStyle? role(
    TextStyle? base,
    double size,
    FontWeight weight,
    double height, {
    double? letterSpacing,
  }) => base?.copyWith(
    fontSize: size,
    fontWeight: weight,
    height: height,
    letterSpacing: letterSpacing,
    color: text,
  );
  final textTheme = baseText
      .copyWith(
        headlineSmall: role(
          baseText.headlineSmall,
          22,
          FontWeight.w700,
          1.28,
          letterSpacing: -0.25,
        ),
        titleLarge: role(baseText.titleLarge, 20, FontWeight.w600, 1.30),
        titleMedium: role(baseText.titleMedium, 16, FontWeight.w600, 1.35),
        titleSmall: role(baseText.titleSmall, 14, FontWeight.w600, 1.35),
        bodyLarge: role(baseText.bodyLarge, 15, FontWeight.w500, 1.45),
        bodyMedium: role(baseText.bodyMedium, 14, FontWeight.w400, 1.48),
        bodySmall: role(baseText.bodySmall, 12, FontWeight.w400, 1.42),
        labelLarge: role(baseText.labelLarge, 13.5, FontWeight.w500, 1.30),
        labelSmall: role(baseText.labelSmall, 11, FontWeight.w500, 1.25),
      )
      .apply(fontFamilyFallback: effectiveFallback);

  return ThemeData(
    brightness: brightness,
    platform: resolvedPlatform,
    splashFactory: NoSplash.splashFactory,
    splashColor: FuncTokens.transparent,
    highlightColor: colors.pressOverlay,
    hoverColor: colors.hoverOverlay,
    focusColor: colors.pressOverlay,
    fontFamilyFallback: effectiveFallback,
    primaryColor: colorScheme.primary,
    scaffoldBackgroundColor: background,
    cardColor: container,
    colorScheme: colorScheme,
    textTheme: textTheme,
    iconTheme: IconThemeData(color: text),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: colors.accentGraphic,
      selectionColor: colors.accentGraphic.withValues(
        alpha: dark ? 0.32 : 0.22,
      ),
      selectionHandleColor: colors.accentFill,
    ),
    extensions: [ParfaitThemeExtension(resolvedParfait)],
  );
}

({
  TargetPlatform platform,
  List<String>? fallback,
  bool pureBlack,
  AccentPalette accentPalette,
  int? customAccentArgb,
  ThemeColorStyle colorStyle,
  Color? systemAccentSeed,
  ThemeData theme,
})?
_cachedDarkReplica;

final List<({ParfaitThemeData parfait, VisualDensity density, ThemeData theme})>
_customSurfaceThemeCache = [];

ThemeData _darkReplicaThemeOf(BuildContext context) {
  final current = Theme.of(context);
  if (current.brightness == Brightness.dark) return current;
  final outer = ParfaitTheme.maybeOf(context);
  final fallback = current.textTheme.bodyMedium?.fontFamilyFallback;
  final pureBlack = outer?.preferPureBlackDark ?? false;
  final accentPalette = outer?.accentPalette ?? AccentPalette.sakura;
  final customAccentArgb = outer?.customAccentArgb;
  final colorStyle = outer?.colorStyle ?? ThemeColorStyle.vivid;
  final systemAccentSeed = outer?.systemAccentSeed;
  final cached = _cachedDarkReplica;
  if (cached != null &&
      cached.platform == current.platform &&
      cached.pureBlack == pureBlack &&
      cached.accentPalette == accentPalette &&
      cached.customAccentArgb == customAccentArgb &&
      cached.colorStyle == colorStyle &&
      cached.systemAccentSeed == systemAccentSeed &&
      listEquals(cached.fallback, fallback)) {
    return cached.theme;
  }
  final built = replicaTheme(
    Brightness.dark,
    pureBlack: pureBlack,
    systemAccent: systemAccentSeed,
    fontFamilyFallback: fallback,
    platform: current.platform,
    appearance: ThemeAppearanceSettings(
      accentPalette: accentPalette,
      customAccentArgb: customAccentArgb,
      colorStyle: colorStyle,
    ),
  );
  _cachedDarkReplica = (
    platform: current.platform,
    fallback: fallback == null ? null : List<String>.of(fallback),
    pureBlack: pureBlack,
    accentPalette: accentPalette,
    customAccentArgb: customAccentArgb,
    colorStyle: colorStyle,
    systemAccentSeed: systemAccentSeed,
    theme: built,
  );
  return built;
}

/// Synchronously overrides BOTH [ParfaitTheme] and Material [Theme] for local
/// brightness/palette/platform subtrees (`ImageViewerPage`, `NovelReaderStage`,
/// `UgoiraViewer`) so controls inside them never inherit an
/// opposite-brightness outer theme.
class ParfaitThemeScope extends StatelessWidget {
  const ParfaitThemeScope({
    super.key,
    required this.materialTheme,
    required this.parfaitTheme,
    this.canvas,
    this.elevated,
    required this.child,
  });

  final ThemeData materialTheme;
  final ParfaitThemeData parfaitTheme;
  final SurfaceCanvas? canvas;
  final bool? elevated;
  final Widget child;

  /// Convenience constructor forcing a dark overlay theme synchronized to the
  /// current palette & platform.
  factory ParfaitThemeScope.dark({
    Key? key,
    required BuildContext context,
    SurfaceCanvas canvas = SurfaceCanvas.gallery,
    bool elevated = false,
    required Widget child,
  }) {
    final outer = ParfaitTheme.of(context);
    final material = _darkReplicaThemeOf(context);
    final parfait =
        material.extension<ParfaitThemeExtension>()?.data ??
        ParfaitThemeData.resolve(
          brightness: Brightness.dark,
          platform: outer.platform,
          pureBlack: outer.preferPureBlackDark,
          accentPalette: outer.accentPalette,
          customAccentArgb: outer.customAccentArgb,
          colorStyle: outer.colorStyle,
          systemAccentSeed: outer.systemAccentSeed,
        );
    return ParfaitThemeScope(
      key: key,
      materialTheme: material,
      parfaitTheme: parfait,
      canvas: canvas,
      elevated: elevated,
      child: child,
    );
  }

  /// Synchronously applies a custom surface [parfaitTheme] (e.g. Novel Reader
  /// Paper / Sepia / Night) to both [ParfaitTheme] and the Material host
  /// [Theme] without callers importing `material_ui`.
  factory ParfaitThemeScope.customSurface({
    Key? key,
    required BuildContext context,
    required ParfaitThemeData parfaitTheme,
    SurfaceCanvas? canvas,
    bool? elevated,
    required Widget child,
  }) {
    final density = Theme.of(context).visualDensity;
    ThemeData? materialTheme;
    for (final entry in _customSurfaceThemeCache) {
      if (entry.parfait == parfaitTheme && entry.density == density) {
        materialTheme = entry.theme;
        break;
      }
    }
    if (materialTheme == null) {
      final colors = parfaitTheme.colors;
      final matched = replicaTheme(
        parfaitTheme.brightness,
        platform: parfaitTheme.platform,
        pureBlack: parfaitTheme.preferPureBlackDark,
        systemAccent: parfaitTheme.systemAccentSeed,
        fontFamilyFallback:
            parfaitTheme.typography.bodyMedium.fontFamilyFallback,
        appearance: ThemeAppearanceSettings(
          accentPalette: parfaitTheme.accentPalette,
          customAccentArgb: parfaitTheme.customAccentArgb,
          colorStyle: parfaitTheme.colorStyle,
        ),
        parfaitData: parfaitTheme,
      );
      materialTheme = matched.copyWith(
        visualDensity: density,
        colorScheme: matched.colorScheme.copyWith(
          surface: colors.surfaces.pageGallery,
          onSurface: colors.textPrimary,
          onSurfaceVariant: colors.textSecondary,
        ),
        scaffoldBackgroundColor: colors.surfaces.pageGallery,
        textTheme: matched.textTheme.apply(
          bodyColor: colors.textPrimary,
          displayColor: colors.textPrimary,
        ),
        iconTheme: matched.iconTheme.copyWith(color: colors.textPrimary),
      );
      _customSurfaceThemeCache.add((
        parfait: parfaitTheme,
        density: density,
        theme: materialTheme,
      ));
      if (_customSurfaceThemeCache.length > 6) {
        _customSurfaceThemeCache.removeAt(0);
      }
    }
    return ParfaitThemeScope(
      key: key,
      materialTheme: materialTheme,
      parfaitTheme: parfaitTheme,
      canvas: canvas,
      elevated: elevated,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final existingExt = materialTheme.extension<ParfaitThemeExtension>();
    final ThemeData syncedMaterial;
    if (existingExt != null && existingExt.data == parfaitTheme) {
      syncedMaterial = materialTheme;
    } else {
      final extensions = Map<Object, ThemeExtension<dynamic>>.of(
        materialTheme.extensions,
      )..[ParfaitThemeExtension] = ParfaitThemeExtension(parfaitTheme);
      syncedMaterial = materialTheme.copyWith(extensions: extensions.values);
    }
    Widget scoped = Theme(
      data: syncedMaterial,
      child: ParfaitTheme(data: parfaitTheme, child: child),
    );
    if (canvas != null || elevated != null) {
      scoped = SurfaceScope(
        canvas: canvas ?? SurfaceScope.canvasOf(context),
        level: SurfaceScope.levelOf(context),
        elevated: elevated ?? SurfaceScope.isElevatedOf(context),
        child: scoped,
      );
    }
    return scoped;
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
  final resolved = ParfaitThemeData.resolve(
    brightness: brightness,
    platform: base.platform,
    pureBlack: base.preferPureBlackDark,
    accentPalette: base.accentPalette,
    customAccentArgb: base.customAccentArgb,
    colorStyle: base.colorStyle,
    systemAccentSeed: base.systemAccentSeed,
    fontFamilyFallback: base.typography.bodyMedium.fontFamilyFallback,
  );
  final c = resolved.colors;
  return resolved.copyWith(
    typography: ParfaitTypography.resolve(
      textPrimary: foreground,
      textSecondary: secondary,
      platform: base.platform,
      fontFamilyFallback: base.typography.bodyMedium.fontFamilyFallback,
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
      textTertiary: foreground.withValues(alpha: 0.36),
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

class _ThemeCacheSlot {
  Color? _seed;
  Locale? _locale;
  bool? _pureBlack;
  ThemeAppearanceSettings? _appearance;
  ({ThemeData material, ParfaitThemeData parfait})? _bundle;

  ({ThemeData material, ParfaitThemeData parfait}) resolve({
    required Brightness brightness,
    required SystemAccentSeed? systemAccent,
    required Locale locale,
    required bool pureBlack,
    required ThemeAppearanceSettings appearance,
  }) {
    final seed = systemAccent?.primary;
    final cached = _bundle;
    if (cached != null &&
        _seed == seed &&
        _locale == locale &&
        _pureBlack == pureBlack &&
        _appearance == appearance) {
      return cached;
    }
    _seed = seed;
    _locale = locale;
    _pureBlack = pureBlack;
    _appearance = appearance;
    final material = replicaTheme(
      brightness,
      systemAccent: seed,
      pureBlack: pureBlack,
      locale: locale,
      appearance: appearance,
    );
    return _bundle = (
      material: material,
      parfait: material.extension<ParfaitThemeExtension>()!.data,
    );
  }
}

/// Caches resolved light and dark [ThemeData] + [ParfaitThemeData] bundles so
/// root app rebuilds avoid recomputing theme tables when inputs are unchanged.
class ParfaitAppThemeCache {
  final _light = _ThemeCacheSlot();
  final _dark = _ThemeCacheSlot();

  ({ThemeData material, ParfaitThemeData parfait}) resolveLight({
    SystemAccentSeed? systemAccent,
    required Locale locale,
    bool pureBlack = false,
    required ThemeAppearanceSettings appearance,
  }) => _light.resolve(
    brightness: Brightness.light,
    systemAccent: systemAccent,
    locale: locale,
    pureBlack: pureBlack,
    appearance: appearance,
  );

  ({ThemeData material, ParfaitThemeData parfait}) resolveDark({
    SystemAccentSeed? systemAccent,
    required Locale locale,
    required bool pureBlack,
    required ThemeAppearanceSettings appearance,
  }) => _dark.resolve(
    brightness: Brightness.dark,
    systemAccent: systemAccent,
    locale: locale,
    pureBlack: pureBlack,
    appearance: appearance,
  );
}
