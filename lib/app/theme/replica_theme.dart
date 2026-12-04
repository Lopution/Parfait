import 'package:material_ui/material_ui.dart';

import '../../core/settings/theme_appearance_settings.dart';
import '../system_ui.dart';
import '../ui/theme/material_host_adapter.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_color_engine.dart';
import 'func_semantic_tokens.dart';
import 'func_tokens.dart';

/// M3's opacities for a disabled control's content and its container.
const _disabledContentAlpha = 0.38;
const _disabledContainerAlpha = 0.12;
const _disabledActionAlpha = 0.48;

/// How high the layers above a page float: menus, dialogs, modal sheets
/// and prompts (THEME-20).
const double _layerElevation = 6;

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
/// Linux without bundling any font assets (THEME-02).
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
/// optional [systemColors] / [systemAccent] / [appearance], falling back to
/// Parfait's default sakura accents.
Color replicaAccentFor(
  Brightness brightness, {
  ColorScheme? systemColors,
  Color? systemAccent,
  bool pureBlack = false,
  ThemeAppearanceSettings appearance = ThemeAppearanceSettings.defaults,
}) {
  final dark = brightness == Brightness.dark;
  final seed = systemAccent ?? systemColors?.primary;
  if (seed == null &&
      appearance.accentPalette == AccentPalette.sakura &&
      appearance.colorStyle == ThemeColorStyle.vivid) {
    return dark ? FuncTokens.darkAccent : FuncTokens.lightAccent;
  }
  if (seed != null &&
      appearance.accentPalette == AccentPalette.sakura &&
      appearance.colorStyle == ThemeColorStyle.vivid) {
    final containerHighest = dark && pureBlack
        ? FuncTokens.darkPureBlackContainerHighest
        : (dark
              ? FuncTokens.darkContainerHighest
              : FuncTokens.lightContainerHighest);
    return _ensureReadableAccent(seed, containerHighest, goLighter: dark);
  }
  return ParfaitThemeData.resolve(
    brightness: brightness,
    pureBlack: pureBlack,
    accentPalette: appearance.accentPalette,
    customAccentArgb: appearance.customAccentArgb,
    colorStyle: appearance.colorStyle,
    systemAccentSeed: seed,
  ).colors.accentText;
}

/// Builds Parfait's sole light or dark [ThemeData] (THEME-01).
///
/// [fontFamilyFallback] overrides the platform fallback chain when provided
/// (for example in the locale layout test harness). When omitted, Windows and
/// Linux receive [platformFontFamilyFallback] for [locale], while Android,
/// iOS, and macOS stay on `null` and keep the engine's system fallback chain
/// behind the platform font (THEME-02).
///
/// [systemColors] is the platform dynamic color scheme (wallpaper / system
/// accent); when provided, it overrides only the accent roles (`primary*`,
/// `brand`, `onBrand`, `inversePrimary`, `surfaceTint`), with WCAG 4.5:1
/// lightness correction on text accents so bright wallpaper hues remain
/// legible. The pure neutral surface/container ladder, ink, hairlines, status
/// colors, and bookmarked heart always stay on Parfait's neutral gallery
/// tokens (THEME-05).
///
/// The default accent is split: `colorScheme.primary` paints text, icons
/// and indicators (a deeper rose on the light page, where the brand pink
/// is too light to read; a lighter pink on the dark), and
/// [FuncSemanticTokens.brand] fills, the brand pink under white in both
/// themes. A system palette paints both (with text accent contrast-guarded).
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
  final resolvedParfait =
      parfaitData ??
      ParfaitThemeData.resolve(
        brightness: brightness,
        platform: resolvedPlatform,
        pureBlack: pureBlack,
        accentPalette: appearance.accentPalette,
        customAccentArgb: appearance.customAccentArgb,
        colorStyle: appearance.colorStyle,
        systemAccentSeed: systemAccent ?? systemColors?.primary,
        locale: locale,
        fontFamilyFallback: effectiveFallback,
      );
  final tintedSurfaces = appearance.colorStyle == ThemeColorStyle.tinted;
  final background = tintedSurfaces
      ? resolvedParfait.colors.surfaces.pageGallery
      : (oled
            ? FuncTokens.darkPureBlackBackground
            : (dark ? FuncTokens.darkBackground : FuncTokens.lightBackground));
  final containerLowest = tintedSurfaces
      ? resolvedParfait.colors.surfaces.group
      : (oled
            ? FuncTokens.darkPureBlackContainerLowest
            : (dark
                  ? FuncTokens.darkContainerLowest
                  : FuncTokens.lightContainerLowest));
  final containerLow = tintedSurfaces
      ? resolvedParfait.colors.surfaces.pageGrouped
      : (oled
            ? FuncTokens.darkPureBlackContainerLow
            : (dark
                  ? FuncTokens.darkContainerLow
                  : FuncTokens.lightContainerLow));
  final container = tintedSurfaces
      ? resolvedParfait.colors.surfaces.inset
      : (oled
            ? FuncTokens.darkPureBlackContainer
            : (dark ? FuncTokens.darkContainer : FuncTokens.lightContainer));
  final containerHigh = tintedSurfaces
      ? resolvedParfait.colors.surfaces.floating
      : (oled
            ? FuncTokens.darkPureBlackContainerHigh
            : (dark
                  ? FuncTokens.darkContainerHigh
                  : FuncTokens.lightContainerHigh));
  final containerHighest = tintedSurfaces
      ? resolvedParfait.colors.surfaces.insetDeep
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

  final effectiveSystemSeed = systemAccent ?? systemColors?.primary;
  final accent = replicaAccentFor(
    brightness,
    systemColors: systemColors,
    systemAccent: systemAccent,
    pureBlack: pureBlack,
    appearance: appearance,
  );
  final brand = customAppearance
      ? resolvedParfait.colors.accentFill
      : (effectiveSystemSeed ?? FuncTokens.primary);
  final onBrand = customAppearance
      ? resolvedParfait.colors.onAccent
      : (systemColors?.onPrimary ??
            (effectiveSystemSeed != null
                ? resolvedParfait.colors.onAccent
                : FuncTokens.white));
  final inversePrimary = customAppearance || effectiveSystemSeed != null
      ? _ensureReadableAccent(
          systemColors?.inversePrimary ?? resolvedParfait.colors.accentGraphic,
          inverseSurface,
          goLighter: !dark,
        )
      : (dark ? FuncTokens.darkInversePrimary : FuncTokens.lightInversePrimary);

  final baseTextTheme = baseTheme.textTheme.apply(
    bodyColor: text,
    displayColor: text,
  );

  final seeded = ColorScheme.fromSeed(
    seedColor: customAppearance
        ? resolvedParfait.colors.accentGraphic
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
    // Borders/dividers keep the faint subdued alpha; only text uses the
    // readable secondary color.
    outline: subdued,
    outlineVariant: subdued,
    error: dark ? FuncTokens.darkError : FuncTokens.lightError,
    onError: dark ? FuncTokens.darkOnError : FuncTokens.white,
    shadow: dark ? FuncTokens.darkShadow : FuncTokens.lightShadow,
  );

  // One type scale feeds both TextTheme roles and the semantic token ramp
  // (FuncSemanticTokens derives its type slots from these roles). Copy from
  // baseTextTheme rather than constructing bare TextStyles so platform font
  // family, baseline, and Typography.localize inheritance stay intact.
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

  final semanticTokens = FuncSemanticTokens.fromBrightness(
    brightness,
    textTheme,
    brand: brand,
    onBrand: onBrand,
    accent: accent,
    canvas: background,
    surface: container,
    surfaceRaised: containerHigh,
    contentPrimary: text,
    contentSecondary: textSecondary,
  );

  final theme = ThemeData(
    brightness: brightness,
    platform: resolvedPlatform,
    // Restrained flat state layers replace M3's expanding ripple circle:
    // every InkWell and ListTile gets an immediate tactile surface tint on
    // press, hover and keyboard focus.
    splashFactory: NoSplash.splashFactory,
    splashColor: FuncTokens.transparent,
    highlightColor: colorScheme.onSurface.withValues(alpha: dark ? 0.10 : 0.08),
    hoverColor: colorScheme.onSurface.withValues(alpha: dark ? 0.07 : 0.05),
    focusColor: colorScheme.onSurface.withValues(alpha: 0.10),
    // No bundled font: the platform family renders everything, with
    // locale-aware system CJK fallbacks on Windows/Linux and engine fallbacks
    // elsewhere (THEME-02).
    fontFamilyFallback: effectiveFallback,
    primaryColor: colorScheme.primary,
    extensions: [semanticTokens, ParfaitThemeExtension(resolvedParfait)],
    // The prompt card (PromptHost) takes its surface, shape, elevation and
    // action color from here; placement and motion are the host's.
    snackBarTheme:
        const SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          elevation: _layerElevation,
        ).copyWith(
          backgroundColor: inverseSurface,
          actionTextColor: colorScheme.inversePrimary,
          shape: const RoundedSuperellipseBorder(borderRadius: FuncShape.card),
        ),
    scaffoldBackgroundColor: background,
    cardColor: colorScheme.surfaceContainer,
    colorScheme: colorScheme,
    textTheme: textTheme,
    // One search field everywhere (THEME-13): flat, one tier above the page.
    searchBarTheme: SearchBarThemeData(
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStatePropertyAll(colorScheme.surfaceContainerHigh),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: FuncSpacing.lg),
      ),
    ),
    appBarTheme: AppBarThemeData(
      // One colour in both states: content scrolled under the bar is marked
      // by AppTopBar's shadow, not by a tint or an elevation shadow (which
      // does not show on the dark page; `topBarShadow` is darker there).
      centerTitle: false,
      backgroundColor: background,
      foregroundColor: text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: FuncTokens.transparent,
      iconTheme: IconThemeData(color: text),
      actionsIconTheme: IconThemeData(color: text),
      // Pinned rather than per-frame estimated: every app bar in the app is
      // opaque on the page surface, so the bar icons always invert the page
      // brightness (§6 — this changes no page, it only makes the source
      // single).
      systemOverlayStyle: funcSystemBarsStyle(brightness),
    ),
    iconTheme: IconThemeData(color: text),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: background,
      selectedItemColor: colorScheme.primary,
      unselectedItemColor: textSecondary,
    ),
    bottomAppBarTheme: BottomAppBarThemeData(
      color: background,
      surfaceTintColor: FuncTokens.transparent,
      elevation: 0,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: colorScheme.primary,
      unselectedLabelColor: textSecondary,
      indicatorColor: colorScheme.primary,
      dividerColor: FuncTokens.transparent,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: background,
      elevation: 0,
      surfaceTintColor: FuncTokens.transparent,
      // No indicator: the selected destination is told by its tint alone.
      iconTheme: _SelectedIconThemeProperty(
        selected: colorScheme.primary,
        unselected: colorScheme.onSurfaceVariant,
      ),
      labelTextStyle: _SelectedLabelStyleProperty(
        selected: colorScheme.primary,
        unselected: colorScheme.onSurfaceVariant,
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: background,
      indicatorColor: colorScheme.primaryContainer,
      selectedIconTheme: IconThemeData(color: colorScheme.onPrimaryContainer),
      unselectedIconTheme: IconThemeData(color: colorScheme.onSurfaceVariant),
    ),
    // One text field look (ST6): outlined, the control radius, label
    // floating into the outline.
    inputDecorationTheme: InputDecorationThemeData(
      border: const OutlineInputBorder(borderRadius: FuncShape.control),
      hintStyle: textTheme.bodyMedium?.copyWith(color: textSecondary),
      labelStyle: textTheme.bodyMedium?.copyWith(color: textSecondary),
    ),
    cardTheme: CardThemeData(
      color: colorScheme.surfaceContainer,
      surfaceTintColor: FuncTokens.transparent,
      elevation: 0,
      shape: const RoundedSuperellipseBorder(borderRadius: FuncShape.card),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: colorScheme.surfaceContainer,
      selectedColor: colorScheme.primaryContainer,
      checkmarkColor: colorScheme.onPrimaryContainer,
      side: WidgetStateBorderSide.resolveWith(
        (states) => BorderSide(
          color: states.contains(WidgetState.selected)
              ? semanticTokens.brandTintStroke
              : semanticTokens.neutralHairline,
        ),
      ),
      shape: const RoundedSuperellipseBorder(borderRadius: FuncShape.control),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dark
          ? colorScheme.surfaceContainerHigh
          : colorScheme.surfaceContainerLowest,
      surfaceTintColor: FuncTokens.transparent,
      elevation: _layerElevation,
      // M3's dialog and sheet defaults cast a transparent shadow.
      shadowColor: colorScheme.shadow,
      shape: RoundedSuperellipseBorder(
        borderRadius: FuncShape.dialog,
        side: BorderSide(color: semanticTokens.neutralHairline),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark
          ? colorScheme.surfaceContainerHigh
          : colorScheme.surfaceContainerLowest,
      modalBackgroundColor: dark
          ? colorScheme.surfaceContainerHigh
          : colorScheme.surfaceContainerLowest,
      surfaceTintColor: FuncTokens.transparent,
      elevation: 0,
      modalElevation: _layerElevation,
      shadowColor: colorScheme.shadow,
      showDragHandle: true,
      dragHandleColor: colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
      shape: RoundedSuperellipseBorder(
        borderRadius: FuncShape.sheetFloating,
        side: BorderSide(color: semanticTokens.neutralHairline),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: semanticTokens.neutralHairline,
      thickness: 1,
    ),
    listTileTheme: const ListTileThemeData(
      contentPadding: EdgeInsets.symmetric(horizontal: FuncSpacing.lg),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        side: WidgetStateProperty.resolveWith(
          (states) => BorderSide(
            color: states.contains(WidgetState.disabled)
                ? colorScheme.onSurface.withValues(
                    alpha: _disabledContainerAlpha,
                  )
                : semanticTokens.neutralHairline,
          ),
        ),
      ),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        elevation: const WidgetStatePropertyAll(_layerElevation),
        side: WidgetStatePropertyAll(
          BorderSide(color: semanticTokens.neutralHairline),
        ),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: dark
          ? colorScheme.surfaceContainerHigh
          : colorScheme.surfaceContainerLowest,
      surfaceTintColor: FuncTokens.transparent,
      elevation: _layerElevation,
      shadowColor: colorScheme.shadow.withValues(alpha: dark ? 0.45 : 0.16),
      menuPadding: const EdgeInsets.symmetric(vertical: FuncSpacing.xs),
      shape: RoundedSuperellipseBorder(
        borderRadius: FuncShape.card,
        side: BorderSide(color: semanticTokens.neutralHairline),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: colorScheme.primary,
      linearTrackColor: semanticTokens.neutralHairline,
      circularTrackColor: semanticTokens.neutralHairline,
      strokeCap: StrokeCap.round,
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: _DisabledColorProperty(
          disabled: colorScheme.onSurface.withValues(
            alpha: _disabledActionAlpha,
          ),
        ),
      ),
    ),
    // A count badge is an indicator in the brand fill, not M3's error red.
    badgeTheme: BadgeThemeData(backgroundColor: brand, textColor: onBrand),
    // Filled buttons are brand fills; disabled, they take M3's disabled
    // colors.
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        backgroundColor: _DisabledColorProperty(
          enabled: brand,
          disabled: colorScheme.onSurface.withValues(
            alpha: _disabledContainerAlpha,
          ),
        ),
        foregroundColor: _DisabledColorProperty(
          enabled: onBrand,
          disabled: colorScheme.onSurface.withValues(
            alpha: _disabledContentAlpha,
          ),
        ),
      ),
    ),
  );

  // Component themes whose widgets swap DefaultTextStyle wholesale (AppBar
  // title, SnackBar, Chip labels, Dialog texts, rail labels, tab labels)
  // derive their styles from the *resolved* textTheme below — a TextStyle
  // written directly into a component theme lacks a family and falls back
  // to the platform font for Latin letters and digits. Sizes/weights keep
  // their previous values; only the family (and a color where needed) is
  // carried over.
  final resolvedTextTheme = theme.textTheme;
  final tabLabelStyle = resolvedTextTheme.titleSmall!;
  final bodyText = resolvedTextTheme.bodyLarge!.copyWith(
    fontWeight: FontWeight.w400,
  );
  return theme.copyWith(
    appBarTheme: theme.appBarTheme.copyWith(
      titleTextStyle: resolvedTextTheme.titleMedium!.copyWith(fontSize: 16),
    ),
    snackBarTheme: theme.snackBarTheme.copyWith(
      contentTextStyle: bodyText.copyWith(color: onInverseSurface),
    ),
    chipTheme: theme.chipTheme.copyWith(
      labelStyle: resolvedTextTheme.labelLarge!,
      secondaryLabelStyle: resolvedTextTheme.labelLarge!.copyWith(
        color: colorScheme.onPrimaryContainer,
      ),
    ),
    dialogTheme: theme.dialogTheme.copyWith(
      titleTextStyle: resolvedTextTheme.titleLarge!.copyWith(
        fontWeight: FontWeight.w600,
      ),
      contentTextStyle: bodyText,
    ),
    navigationRailTheme: theme.navigationRailTheme.copyWith(
      selectedLabelTextStyle: resolvedTextTheme.labelMedium!.copyWith(
        color: colorScheme.primary,
      ),
      unselectedLabelTextStyle: resolvedTextTheme.labelMedium!.copyWith(
        color: colorScheme.onSurfaceVariant,
      ),
    ),
    tabBarTheme: theme.tabBarTheme.copyWith(
      labelStyle: tabLabelStyle,
      unselectedLabelStyle: tabLabelStyle.copyWith(fontWeight: FontWeight.w400),
    ),
  );
}

/// Returns a dark [ThemeData] preserving [context]'s ambient font fallback and
/// platform, or `Theme.of(context)` directly when already dark.
ThemeData darkReplicaThemeOf(BuildContext context) {
  final current = Theme.of(context);
  if (current.brightness == Brightness.dark) return current;
  return replicaTheme(
    Brightness.dark,
    fontFamilyFallback: current.textTheme.bodyMedium?.fontFamilyFallback,
    platform: current.platform,
  );
}

/// Adjusts [foreground] HSL lightness toward darker (light theme) or lighter
/// (dark theme) until WCAG contrast against [background] reaches [minRatio],
/// preserving colors that already pass untouched.
Color _ensureReadableAccent(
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

@immutable
final class _SelectedIconThemeProperty
    implements WidgetStateProperty<IconThemeData?> {
  const _SelectedIconThemeProperty({
    required this.selected,
    required this.unselected,
  });

  final Color selected;
  final Color unselected;

  @override
  IconThemeData resolve(Set<WidgetState> states) => IconThemeData(
    color: states.contains(WidgetState.selected) ? selected : unselected,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SelectedIconThemeProperty &&
          other.selected == selected &&
          other.unselected == unselected;

  @override
  int get hashCode => Object.hash(selected, unselected);
}

@immutable
final class _SelectedLabelStyleProperty
    implements WidgetStateProperty<TextStyle?> {
  const _SelectedLabelStyleProperty({
    required this.selected,
    required this.unselected,
  });

  final Color selected;
  final Color unselected;

  @override
  TextStyle resolve(Set<WidgetState> states) {
    final isSelected = states.contains(WidgetState.selected);
    return TextStyle(
      color: isSelected ? selected : unselected,
      fontSize: 12,
      fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SelectedLabelStyleProperty &&
          other.selected == selected &&
          other.unselected == unselected;

  @override
  int get hashCode => Object.hash(selected, unselected);
}

@immutable
final class _DisabledColorProperty implements WidgetStateProperty<Color?> {
  const _DisabledColorProperty({this.enabled, required this.disabled});

  final Color? enabled;
  final Color disabled;

  @override
  Color? resolve(Set<WidgetState> states) =>
      states.contains(WidgetState.disabled) ? disabled : enabled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _DisabledColorProperty &&
          other.enabled == enabled &&
          other.disabled == disabled;

  @override
  int get hashCode => Object.hash(enabled, disabled);
}
