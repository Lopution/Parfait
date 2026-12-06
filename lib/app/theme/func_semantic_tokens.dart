import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import '../ui/theme/parfait_theme_data.dart';
import 'func_tokens.dart';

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

/// Semantic theme projection over [ParfaitThemeData] (`0` `material_ui`).
///
/// Widgets read intent-named slots via [FuncSemanticTokens.of] or directly from
/// [ParfaitTheme.of].
@immutable
class FuncSemanticTokens {
  const FuncSemanticTokens({
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceOverlay,
    required this.divider,
    required this.neutralHairline,
    required this.barShadow,
    required this.layerLift,
    required this.cardLift,
    required this.contentPrimary,
    required this.contentSecondary,
    required this.contentTertiary,
    required this.brand,
    required this.onBrand,
    required this.brandTintWeak,
    required this.brandTint,
    required this.brandTintStroke,
    required this.brandHairline,
    required this.brandedHeaderSurface,
    required this.brandedHeaderForeground,
    required this.brandedHeaderTabUnselected,
    required this.danger,
    required this.success,
    required this.warning,
    required this.display,
    required this.title,
    required this.body,
    required this.label,
    required this.caption,
    required this.numeric,
    required this.workTitle,
    required this.rankPodium,
    required this.rank,
  });

  /// Projects [FuncSemanticTokens] directly from [ParfaitThemeData].
  factory FuncSemanticTokens.fromParfait(ParfaitThemeData parfait) {
    final dark = parfait.isDark;
    final colors = parfait.colors;
    final type = parfait.typography;
    final canvas = colors.surfaces.pageGallery;
    final surface = colors.surfaces.inset;
    final surfaceRaised = colors.surfaces.floating;
    final text = colors.textPrimary;
    final textSecondary = colors.textSecondary;
    final brand = colors.accentFill;
    final accent = colors.accentGraphic;
    return FuncSemanticTokens(
      canvas: canvas,
      surface: surface,
      surfaceRaised: surfaceRaised,
      surfaceOverlay: FuncTokens.surfaceOverlay,
      divider: colors.divider,
      neutralHairline: dark
          ? FuncTokens.darkNeutralHairline
          : FuncTokens.lightNeutralHairline,
      barShadow: dark ? FuncTokens.darkBarShadow : FuncTokens.lightBarShadow,
      layerLift: dark ? FuncTokens.darkLayerLift : FuncTokens.lightLayerLift,
      cardLift: dark ? FuncTokens.darkCardLift : FuncTokens.lightCardLift,
      contentPrimary: text,
      contentSecondary: textSecondary,
      contentTertiary: colors.textTertiary,
      brand: brand,
      onBrand: colors.onAccent,
      brandTintWeak: brand.withValues(alpha: dark ? 0.12 : 0.08),
      brandTint: brand.withValues(alpha: dark ? 0.18 : 0.13),
      brandTintStroke: accent.withValues(alpha: dark ? 0.28 : 0.22),
      brandHairline: accent.withValues(alpha: dark ? 0.18 : 0.14),
      brandedHeaderSurface: canvas,
      brandedHeaderForeground: text,
      brandedHeaderTabUnselected: textSecondary,
      danger: colors.danger,
      success: colors.success,
      warning: colors.warning,
      display: type.titleLarge.copyWith(color: text),
      title: type.titleMedium.copyWith(color: text),
      body: type.bodyMedium.copyWith(color: text),
      label: type.labelLarge.copyWith(color: text),
      caption: type.bodySmall.copyWith(color: textSecondary),
      numeric: type.numeric.copyWith(color: text),
      workTitle: type.workTitle.copyWith(color: text),
      rankPodium: type.rankPodium.copyWith(color: text),
      rank: type.rank.copyWith(color: textSecondary),
    );
  }

  // Surface ladder.
  final Color canvas;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceOverlay;
  final Color divider;

  /// Structural neutral hairline for chrome borders, cards, overlays, and tracks.
  final Color neutralHairline;

  /// Cast up by a bar at the screen bottom over the content under it.
  final List<BoxShadow> barShadow;

  /// [barShadow] mirrored: cast down by a bar at the screen top.
  List<BoxShadow> get topBarShadow => [
    for (final shadow in barShadow)
      BoxShadow(
        color: shadow.color,
        offset: Offset(shadow.offset.dx, -shadow.offset.dy),
        blurRadius: shadow.blurRadius,
        spreadRadius: shadow.spreadRadius,
      ),
  ];

  /// Cast by a layer resting above the page (the detail capsule).
  final List<BoxShadow> layerLift;

  /// Cast by a card that is an object of its own on the page.
  final List<BoxShadow> cardLift;

  // Content ladder.
  final Color contentPrimary;
  final Color contentSecondary;
  final Color contentTertiary;

  // Brand and status.
  final Color brand;
  final Color onBrand;
  final Color brandTintWeak;
  final Color brandTint;
  final Color brandTintStroke;
  final Color brandHairline;

  /// Compact phone branded header slots calibrated for >= 4.5:1 AA contrast.
  final Color brandedHeaderSurface;
  final Color brandedHeaderForeground;
  final Color brandedHeaderTabUnselected;

  final Color danger;
  final Color success;
  final Color warning;

  // Type ramp.
  final TextStyle display;
  final TextStyle title;
  final TextStyle body;
  final TextStyle label;
  final TextStyle caption;
  final TextStyle numeric;

  /// A work's title on its detail page.
  final TextStyle workTitle;

  /// A ranking position, 1 to 3 ([rankPodium]) and below ([rank]).
  final TextStyle rankPodium;
  final TextStyle rank;

  static final Expando<FuncSemanticTokens> _cache =
      Expando<FuncSemanticTokens>();

  /// Reads the ambient [ParfaitTheme] and returns its cached semantic tokens.
  static FuncSemanticTokens of(BuildContext context) {
    final parfait = ParfaitTheme.of(context);
    return _cache[parfait] ??= FuncSemanticTokens.fromParfait(parfait);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FuncSemanticTokens &&
        other.canvas == canvas &&
        other.surface == surface &&
        other.surfaceRaised == surfaceRaised &&
        other.surfaceOverlay == surfaceOverlay &&
        other.divider == divider &&
        other.neutralHairline == neutralHairline &&
        listEquals(other.barShadow, barShadow) &&
        listEquals(other.layerLift, layerLift) &&
        listEquals(other.cardLift, cardLift) &&
        other.contentPrimary == contentPrimary &&
        other.contentSecondary == contentSecondary &&
        other.contentTertiary == contentTertiary &&
        other.brand == brand &&
        other.onBrand == onBrand &&
        other.brandTintWeak == brandTintWeak &&
        other.brandTint == brandTint &&
        other.brandTintStroke == brandTintStroke &&
        other.brandHairline == brandHairline &&
        other.brandedHeaderSurface == brandedHeaderSurface &&
        other.brandedHeaderForeground == brandedHeaderForeground &&
        other.brandedHeaderTabUnselected == brandedHeaderTabUnselected &&
        other.danger == danger &&
        other.success == success &&
        other.warning == warning &&
        other.display == display &&
        other.title == title &&
        other.body == body &&
        other.label == label &&
        other.caption == caption &&
        other.numeric == numeric &&
        other.workTitle == workTitle &&
        other.rankPodium == rankPodium &&
        other.rank == rank;
  }

  @override
  int get hashCode => Object.hashAll([
    canvas,
    surface,
    surfaceRaised,
    surfaceOverlay,
    divider,
    neutralHairline,
    Object.hashAll(barShadow),
    Object.hashAll(layerLift),
    Object.hashAll(cardLift),
    contentPrimary,
    contentSecondary,
    contentTertiary,
    brand,
    onBrand,
    brandTintWeak,
    brandTint,
    brandTintStroke,
    brandHairline,
    brandedHeaderSurface,
    brandedHeaderForeground,
    brandedHeaderTabUnselected,
    danger,
    success,
    warning,
    display,
    title,
    body,
    label,
    caption,
    numeric,
    workTitle,
    rankPodium,
    rank,
  ]);
}

/// Digits of equal width, so a changing number does not shift its
/// neighbours (counts, page numbers, progress).
extension TabularFigures on TextStyle {
  TextStyle get tabular =>
      copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
}
