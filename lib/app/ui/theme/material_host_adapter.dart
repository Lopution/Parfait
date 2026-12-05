import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../system_ui.dart';
import '../../theme/func_semantic_tokens.dart';
import '../../theme/func_tokens.dart';
import '../../theme/replica_theme.dart';
import '../../theme/system_colors.dart';
import '../chrome/parfait_scaffold.dart';
import '../tokens/parfait_color_engine.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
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

/// Builds the invisible neutered Material host [ThemeData] backed by
/// [ParfaitThemeData] (`#2` of the 5 allowed `material_ui` terminal host files).
///
/// Material ripples, surface tints, and stock chrome decorations are silenced;
/// [ParfaitTheme] is the visual authority across the app.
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
  final tintedSurfaces = appearance.colorStyle == ThemeColorStyle.tinted;
  final background = tintedSurfaces
      ? colors.surfaces.pageGallery
      : (oled
            ? FuncTokens.darkPureBlackBackground
            : (dark ? FuncTokens.darkBackground : FuncTokens.lightBackground));
  final containerLowest = tintedSurfaces
      ? colors.surfaces.group
      : (oled
            ? FuncTokens.darkPureBlackContainerLowest
            : (dark
                  ? FuncTokens.darkContainerLowest
                  : FuncTokens.lightContainerLowest));
  final containerLow = tintedSurfaces
      ? colors.surfaces.pageGrouped
      : (oled
            ? FuncTokens.darkPureBlackContainerLow
            : (dark
                  ? FuncTokens.darkContainerLow
                  : FuncTokens.lightContainerLow));
  final container = tintedSurfaces
      ? colors.surfaces.inset
      : (oled
            ? FuncTokens.darkPureBlackContainer
            : (dark ? FuncTokens.darkContainer : FuncTokens.lightContainer));
  final containerHigh = tintedSurfaces
      ? colors.surfaces.floating
      : (oled
            ? FuncTokens.darkPureBlackContainerHigh
            : (dark
                  ? FuncTokens.darkContainerHigh
                  : FuncTokens.lightContainerHigh));
  final containerHighest = tintedSurfaces
      ? colors.surfaces.insetDeep
      : (oled
            ? FuncTokens.darkPureBlackContainerHighest
            : (dark
                  ? FuncTokens.darkContainerHighest
                  : FuncTokens.lightContainerHighest));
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

  final baseTextTheme = baseTheme.textTheme.apply(
    bodyColor: text,
    displayColor: text,
  );
  final textTheme = baseTextTheme
      .copyWith(
        headlineSmall: baseTextTheme.headlineSmall?.copyWith(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.25,
          height: 1.28,
          color: text,
        ),
        titleLarge: baseTextTheme.titleLarge?.copyWith(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          height: 1.30,
          color: text,
        ),
        titleMedium: baseTextTheme.titleMedium?.copyWith(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          height: 1.35,
          color: text,
        ),
        titleSmall: baseTextTheme.titleSmall?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          height: 1.35,
          color: text,
        ),
        bodyLarge: baseTextTheme.bodyLarge?.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          height: 1.45,
          color: text,
        ),
        bodyMedium: baseTextTheme.bodyMedium?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          height: 1.48,
          color: text,
        ),
        bodySmall: baseTextTheme.bodySmall?.copyWith(
          fontSize: 12,
          fontWeight: FontWeight.w400,
          height: 1.42,
          color: text,
        ),
        labelLarge: baseTextTheme.labelLarge?.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
          height: 1.30,
          color: text,
        ),
        labelSmall: baseTextTheme.labelSmall?.copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          height: 1.25,
          color: text,
        ),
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
    appBarTheme: AppBarThemeData(
      centerTitle: false,
      backgroundColor: background,
      foregroundColor: text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: FuncTokens.transparent,
      systemOverlayStyle: funcSystemBarsStyle(brightness),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      border: const OutlineInputBorder(borderRadius: FuncShape.control),
      hintStyle: textTheme.bodyMedium?.copyWith(color: textSecondary),
      labelStyle: textTheme.bodyMedium?.copyWith(color: textSecondary),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: ShapeDecoration(
        color: colors.surfaces.floating,
        shape: ParfaitShape.superellipse(
          ParfaitShape.chip,
          side: BorderSide(color: colors.specularBorder),
        ),
        shadows: dark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.groupLight,
      ),
      textStyle: resolvedParfait.typography.labelMedium.copyWith(
        color: colors.textPrimary,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.md,
        vertical: ParfaitSpacing.sm,
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      radius: ParfaitShape.pill.topLeft,
      thickness: const WidgetStatePropertyAll<double>(5),
      thumbColor: WidgetStateProperty.resolveWith((states) {
        final active =
            states.contains(WidgetState.dragged) ||
            states.contains(WidgetState.hovered);
        return colors.textPrimary.withValues(
          alpha: active ? (dark ? 0.42 : 0.36) : (dark ? 0.22 : 0.18),
        );
      }),
      trackVisibility: const WidgetStatePropertyAll<bool>(false),
    ),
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

/// Returns a dark [ThemeData] preserving [context]'s ambient font fallback,
/// palette, custom/system accent, pureBlack preference, and platform, or
/// `Theme.of(context)` directly when already dark.
ThemeData darkReplicaThemeOf(BuildContext context) {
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

/// Applies Parfait's non-Material visual defaults onto the invisible Material
/// host [ThemeData] (syncing [ParfaitThemeExtension], `tooltipTheme`,
/// `scrollbarTheme`, and `textSelectionTheme`).
ThemeData buildParfaitMaterialHostTheme({
  required Brightness brightness,
  SystemAccentSeed? systemAccent,
  bool pureBlack = false,
  TargetPlatform? platform,
  Locale? locale,
  List<String>? fontFamilyFallback,
  ThemeAppearanceSettings appearance = ThemeAppearanceSettings.defaults,
}) => replicaTheme(
  brightness,
  systemAccent: systemAccent?.primary,
  pureBlack: pureBlack,
  platform: platform,
  locale: locale,
  fontFamilyFallback: fontFamilyFallback,
  appearance: appearance,
);

/// Synchronously overrides BOTH [ParfaitTheme] and Material [Theme] for local
/// brightness/palette/platform subtrees (`ImageViewerPage`, `NovelReaderStage`,
/// `UgoiraViewer`, `DevShell`) so controls inside them never inherit an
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
  /// current palette & platform (replacing standalone `darkReplicaThemeOf`).
  factory ParfaitThemeScope.dark({
    Key? key,
    required BuildContext context,
    SurfaceCanvas canvas = SurfaceCanvas.gallery,
    bool elevated = false,
    required Widget child,
  }) {
    final outer = ParfaitTheme.of(context);
    final material = darkReplicaThemeOf(context);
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

  /// Synchronously overrides [TargetPlatform] in both [ParfaitTheme] and the
  /// Material host [Theme] without callers importing `material_ui`.
  factory ParfaitThemeScope.withPlatform({
    Key? key,
    required BuildContext context,
    required TargetPlatform platform,
    required Widget child,
  }) => ParfaitThemeScope(
    key: key,
    materialTheme: Theme.of(context).copyWith(platform: platform),
    parfaitTheme: ParfaitTheme.of(context).copyWith(platform: platform),
    child: child,
  );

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
    for (var i = 0; i < _customSurfaceThemeCache.length; i++) {
      final entry = _customSurfaceThemeCache[i];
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
      final scheme = matched.colorScheme.copyWith(
        surface: colors.surfaces.pageGallery,
        onSurface: colors.textPrimary,
        onSurfaceVariant: colors.textSecondary,
      );
      final textTheme = matched.textTheme.apply(
        bodyColor: colors.textPrimary,
        displayColor: colors.textPrimary,
      );
      materialTheme = matched.copyWith(
        visualDensity: density,
        colorScheme: scheme,
        scaffoldBackgroundColor: colors.surfaces.pageGallery,
        textTheme: textTheme,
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
  final customSurfaces = ParfaitSurfaceSet(
    pageGallery: background,
    pageGrouped: background,
    group: c.surfaces.group,
    inset: c.surfaces.inset,
    insetDeep: c.surfaces.insetDeep,
    floating: c.surfaces.floating,
  );
  return resolved.copyWith(
    colors: ParfaitColorTokens(
      brightness: brightness,
      pureBlack: c.pureBlack,
      surfaces: customSurfaces,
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

/// Caches resolved light and dark [ThemeData] + [ParfaitThemeData] bundles so
/// root app rebuilds avoid recomputing theme tables when inputs are unchanged.
class ParfaitAppThemeCache {
  Color? _lightSeed;
  Locale? _lightLocale;
  bool? _lightPureBlack;
  ThemeAppearanceSettings? _lightAppearance;
  ThemeData? _lightTheme;
  ParfaitThemeData? _lightParfait;

  Color? _darkSeed;
  Locale? _darkLocale;
  bool? _darkPureBlack;
  ThemeAppearanceSettings? _darkAppearance;
  ThemeData? _darkTheme;
  ParfaitThemeData? _darkParfait;

  ({ThemeData material, ParfaitThemeData parfait}) resolveLight({
    SystemAccentSeed? systemAccent,
    required Locale locale,
    bool pureBlack = false,
    required ThemeAppearanceSettings appearance,
  }) {
    final seed = systemAccent?.primary;
    if (_lightTheme != null &&
        _lightParfait != null &&
        _lightSeed == seed &&
        _lightLocale == locale &&
        _lightPureBlack == pureBlack &&
        _lightAppearance == appearance) {
      return (material: _lightTheme!, parfait: _lightParfait!);
    }
    _lightSeed = seed;
    _lightLocale = locale;
    _lightPureBlack = pureBlack;
    _lightAppearance = appearance;
    final material = buildParfaitMaterialHostTheme(
      brightness: Brightness.light,
      systemAccent: systemAccent,
      pureBlack: pureBlack,
      locale: locale,
      appearance: appearance,
    );
    final parfait = material.extension<ParfaitThemeExtension>()!.data;
    _lightTheme = material;
    _lightParfait = parfait;
    return (material: material, parfait: parfait);
  }

  ({ThemeData material, ParfaitThemeData parfait}) resolveDark({
    SystemAccentSeed? systemAccent,
    required Locale locale,
    required bool pureBlack,
    required ThemeAppearanceSettings appearance,
  }) {
    final seed = systemAccent?.primary;
    if (_darkTheme != null &&
        _darkParfait != null &&
        _darkSeed == seed &&
        _darkLocale == locale &&
        _darkPureBlack == pureBlack &&
        _darkAppearance == appearance) {
      return (material: _darkTheme!, parfait: _darkParfait!);
    }
    _darkSeed = seed;
    _darkLocale = locale;
    _darkPureBlack = pureBlack;
    _darkAppearance = appearance;
    final material = buildParfaitMaterialHostTheme(
      brightness: Brightness.dark,
      systemAccent: systemAccent,
      pureBlack: pureBlack,
      locale: locale,
      appearance: appearance,
    );
    final parfait = material.extension<ParfaitThemeExtension>()!.data;
    _darkTheme = material;
    _darkParfait = parfait;
    return (material: material, parfait: parfait);
  }
}
