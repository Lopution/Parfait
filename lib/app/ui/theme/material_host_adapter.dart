import 'package:material_ui/material_ui.dart';

import '../../../core/settings/theme_appearance_settings.dart';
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
}) {
  ensureParfaitMaterialFallbackRegistered();
  final parfait = ParfaitThemeData.resolve(
    brightness: brightness,
    platform: platform,
    pureBlack: pureBlack,
    accentPalette: appearance.accentPalette,
    customAccentArgb: appearance.customAccentArgb,
    colorStyle: appearance.colorStyle,
    systemAccentSeed: systemAccent?.primary,
    locale: locale,
    fontFamilyFallback: fontFamilyFallback,
  );
  final colors = parfait.colors;
  final dark = brightness == Brightness.dark;
  final base = replicaTheme(
    brightness,
    systemAccent: systemAccent?.primary,
    pureBlack: pureBlack,
    platform: platform,
    locale: locale,
    fontFamilyFallback: fontFamilyFallback,
    appearance: appearance,
    parfaitData: parfait,
  );

  final extensions = Map<Object, ThemeExtension<dynamic>>.of(base.extensions)
    ..[ParfaitThemeExtension] = ParfaitThemeExtension(parfait);

  return base.copyWith(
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
      textStyle: parfait.typography.labelMedium.copyWith(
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
    extensions: extensions.values,
  );
}

/// Synchronously overrides BOTH [ParfaitTheme] and Material [Theme] for local
/// brightness/palette subtrees (`ImageViewerPage`, `NovelReaderStage`,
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
          pureBlack: outer.pureBlack,
          accentPalette: outer.accentPalette,
          colorStyle: outer.colorStyle,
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

  @override
  Widget build(BuildContext context) {
    final extensions = Map<Object, ThemeExtension<dynamic>>.of(
      materialTheme.extensions,
    )..[ParfaitThemeExtension] = ParfaitThemeExtension(parfaitTheme);
    final syncedMaterial = materialTheme.copyWith(
      extensions: extensions.values,
    );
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

/// Resolves [FuncSemanticTokens] synchronized to [ParfaitThemeData] when
/// overriding local palettes (such as Novel Reader Paper/Sepia/Night).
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
    accentPalette: base.accentPalette,
    colorStyle: base.colorStyle,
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
    required ThemeAppearanceSettings appearance,
  }) {
    final seed = systemAccent?.primary;
    if (_lightTheme != null &&
        _lightParfait != null &&
        _lightSeed == seed &&
        _lightLocale == locale &&
        _lightAppearance == appearance) {
      return (material: _lightTheme!, parfait: _lightParfait!);
    }
    _lightSeed = seed;
    _lightLocale = locale;
    _lightAppearance = appearance;
    final material = buildParfaitMaterialHostTheme(
      brightness: Brightness.light,
      systemAccent: systemAccent,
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
