import 'package:flutter/widgets.dart';

import '../../theme/replica_theme.dart' show platformFontFamilyFallback;

/// Unified Parfait typography scale preserving OS platform fonts (`THEME-02`)
/// and locale-aware CJK fallback chains on Windows/Linux.
@immutable
class ParfaitTypography {
  const ParfaitTypography({
    required this.displayLarge,
    required this.titleLarge,
    required this.titleMedium,
    required this.titleSmall,
    required this.bodyLarge,
    required this.bodyMedium,
    required this.bodySmall,
    required this.labelLarge,
    required this.labelMedium,
    required this.labelSmall,
    required this.numeric,
    required this.workTitle,
    required this.rankPodium,
    required this.rank,
  });

  factory ParfaitTypography.resolve({
    required Color textPrimary,
    required Color textSecondary,
    required TargetPlatform platform,
    Locale? locale,
    List<String>? fontFamilyFallback,
  }) {
    final fallback =
        fontFamilyFallback ??
        platformFontFamilyFallback(platform, locale: locale);
    final family = switch (platform) {
      TargetPlatform.windows => 'Segoe UI',
      TargetPlatform.iOS => 'CupertinoSystemText',
      TargetPlatform.macOS => '.AppleSystemUIFont',
      TargetPlatform.android ||
      TargetPlatform.fuchsia ||
      TargetPlatform.linux => 'Roboto',
    };

    TextStyle style(
      double size,
      FontWeight weight, {
      required Color color,
      double? height,
      double? letterSpacing,
      bool tabular = false,
    }) => TextStyle(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: letterSpacing ?? 0.0,
      wordSpacing: 0.0,
      color: color,
      decoration: TextDecoration.none,
      fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    );

    return ParfaitTypography(
      displayLarge: style(
        28,
        FontWeight.w700,
        color: textPrimary,
        height: 1.2,
        letterSpacing: -0.4,
      ),
      titleLarge: style(
        22,
        FontWeight.w700,
        color: textPrimary,
        height: 1.25,
        letterSpacing: -0.25,
      ),
      titleMedium: style(17, FontWeight.w600, color: textPrimary, height: 1.3),
      titleSmall: style(14.5, FontWeight.w600, color: textPrimary, height: 1.3),
      bodyLarge: style(15.5, FontWeight.w500, color: textPrimary, height: 1.45),
      bodyMedium: style(14, FontWeight.w400, color: textPrimary, height: 1.45),
      bodySmall: style(
        12.5,
        FontWeight.w400,
        color: textSecondary,
        height: 1.4,
      ),
      labelLarge: style(
        13.5,
        FontWeight.w600,
        color: textPrimary,
        height: 1.25,
      ),
      labelMedium: style(
        12.5,
        FontWeight.w500,
        color: textSecondary,
        height: 1.25,
      ),
      labelSmall: style(11, FontWeight.w500, color: textSecondary, height: 1.2),
      numeric: style(
        13.5,
        FontWeight.w600,
        color: textPrimary,
        height: 1.25,
        tabular: true,
      ),
      workTitle: style(
        23,
        FontWeight.w700,
        color: textPrimary,
        height: 1.24,
        letterSpacing: -0.25,
      ),
      rankPodium: style(
        22,
        FontWeight.w800,
        color: textPrimary,
        height: 1.05,
        letterSpacing: -0.4,
        tabular: true,
      ),
      rank: style(
        16,
        FontWeight.w700,
        color: textSecondary,
        height: 1.1,
        tabular: true,
      ),
    );
  }

  final TextStyle displayLarge;
  final TextStyle titleLarge;
  final TextStyle titleMedium;
  final TextStyle titleSmall;
  final TextStyle bodyLarge;
  final TextStyle bodyMedium;
  final TextStyle bodySmall;
  final TextStyle labelLarge;
  final TextStyle labelMedium;
  final TextStyle labelSmall;
  final TextStyle numeric;
  final TextStyle workTitle;
  final TextStyle rankPodium;
  final TextStyle rank;

  static TextStyle tabular(TextStyle base) =>
      base.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ParfaitTypography &&
        other.displayLarge == displayLarge &&
        other.titleLarge == titleLarge &&
        other.titleMedium == titleMedium &&
        other.titleSmall == titleSmall &&
        other.bodyLarge == bodyLarge &&
        other.bodyMedium == bodyMedium &&
        other.bodySmall == bodySmall &&
        other.labelLarge == labelLarge &&
        other.labelMedium == labelMedium &&
        other.labelSmall == labelSmall &&
        other.numeric == numeric &&
        other.workTitle == workTitle &&
        other.rankPodium == rankPodium &&
        other.rank == rank;
  }

  @override
  int get hashCode => Object.hash(
    displayLarge,
    titleLarge,
    titleMedium,
    titleSmall,
    bodyLarge,
    bodyMedium,
    bodySmall,
    labelLarge,
    labelMedium,
    labelSmall,
    numeric,
    workTitle,
    rankPodium,
    rank,
  );
}

/// Digits of equal width, so a changing number does not shift its
/// neighbours (counts, page numbers, progress).
extension TabularFigures on TextStyle {
  TextStyle get tabular =>
      copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
}
