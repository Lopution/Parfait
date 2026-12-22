import 'dart:math' as math;
import 'dart:ui' show Brightness, Color;

import 'package:flutter/foundation.dart' show immutable;
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import '../../../core/settings/theme_appearance_settings.dart';
import 'parfait_palette.dart';

/// Hard chroma ceiling for `ThemeColorStyle.tinted` surfaces so ambient tint
/// never contaminates Pixiv artwork color perception.
const double kParfaitTintedSurfaceMaxChroma = 8.0;

/// Four-tier luminance surface set (plus separate gallery vs grouped page canvas).
@immutable
class ParfaitSurfaceSet {
  const ParfaitSurfaceSet({
    required this.pageGallery,
    required this.pageGrouped,
    required this.group,
    required this.inset,
    required this.insetDeep,
    required this.floating,
  });

  /// Pure near-white light gallery canvas (`#FAFAFA`) so white-background art
  /// has zero gray halo; dark `#0E1013` / OLED `#000000`.
  final Color pageGallery;

  /// Cool-neutral paper canvas (`#F2F3F6` light) behind grouped white cards.
  final Color pageGrouped;

  /// `Level 1` elevated card / settings group container.
  final Color group;

  /// `Level 2` nested input / chip / well inside a group.
  final Color inset;

  /// Deep inset well / pressed container inside `Level 2`.
  final Color insetDeep;

  /// `Level 3` floating bar, pill, dialog, sheet, or menu container.
  final Color floating;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ParfaitSurfaceSet &&
        other.pageGallery == pageGallery &&
        other.pageGrouped == pageGrouped &&
        other.group == group &&
        other.inset == inset &&
        other.insetDeep == insetDeep &&
        other.floating == floating;
  }

  @override
  int get hashCode =>
      Object.hash(pageGallery, pageGrouped, group, inset, insetDeep, floating);
}

/// Complete resolved non-Material color palette produced by [ParfaitColorEngine].
@immutable
class ParfaitColorTokens {
  const ParfaitColorTokens({
    required this.brightness,
    required this.pureBlack,
    required this.surfaces,
    required this.elevatedSurfaces,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.accentFill,
    required this.onAccent,
    required this.accentGraphic,
    required this.accentText,
    required this.accentSoft,
    required this.accentSoftBorder,
    required this.bookmarked,
    required this.success,
    required this.onSuccess,
    required this.successSoft,
    required this.warning,
    required this.onWarning,
    required this.warningSoft,
    required this.danger,
    required this.onDanger,
    required this.dangerSoft,
    required this.info,
    required this.onInfo,
    required this.infoSoft,
    required this.hoverOverlay,
    required this.pressOverlay,
    required this.focusRing,
    required this.divider,
    required this.specularBorder,
    required this.scrim,
  });

  final Brightness brightness;
  final bool pureBlack;

  /// Base 4-tier surface hierarchy.
  final ParfaitSurfaceSet surfaces;

  /// `+1` elevated surface set applied automatically inside dark/OLED modals
  /// (`SurfaceScope(elevated: true)`) so nested controls never flatten.
  final ParfaitSurfaceSet elevatedSurfaces;

  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;

  /// Solid filled button accent (`contrast(onAccent, accentFill) >= 4.6:1`).
  final Color accentFill;
  final Color onAccent;

  /// Luminous non-text accent for switches, sliders, active tabs (`>= 3.1:1`).
  final Color accentGraphic;

  /// High-chroma same-hue text accent (`>= 4.6:1` on `page*` and `group`).
  final Color accentText;

  /// Tonal accent pill background and subtle outline.
  final Color accentSoft;
  final Color accentSoftBorder;

  /// Fixed semantic Pixiv heart red (independent of palette).
  final Color bookmarked;

  final Color success;
  final Color onSuccess;
  final Color successSoft;
  final Color warning;
  final Color onWarning;
  final Color warningSoft;
  final Color danger;
  final Color onDanger;
  final Color dangerSoft;
  final Color info;
  final Color onInfo;
  final Color infoSoft;

  final Color hoverOverlay;
  final Color pressOverlay;
  final Color focusRing;
  final Color divider;
  final Color specularBorder;
  final Color scrim;

  /// Structural neutral hairline for chrome borders, cards, overlays, and tracks.
  Color get neutralHairline => divider;

  /// Subtle chrome surface separating persistent sidebars and master panes
  /// from [ParfaitSurfaceSet.pageGallery].
  Color get sidebarSurface => brightness == Brightness.dark
      ? Color.lerp(
          surfaces.pageGallery,
          surfaces.group,
          pureBlack ? 0.50 : 0.42,
        )!
      : surfaces.pageGrouped;

  /// Subtle translucent accent fill and border used by badges and pills.
  Color get brandTint =>
      accentFill.withValues(alpha: brightness == Brightness.dark ? 0.18 : 0.13);

  Color get brandTintStroke => accentGraphic.withValues(
    alpha: brightness == Brightness.dark ? 0.28 : 0.22,
  );

  /// Translucent pill fill floating over artwork (`>= 4.5:1` under white).
  Color get imageControl => const Color(0x8C000000);

  /// High-contrast foreground glyphs over [imageControl] or dark media chrome.
  Color get onImageControl => const Color(0xFFFFFFFF);

  /// Translucent selection / download-mode wash over artwork.
  Color get imageOverlay => const Color(0x3DFFFFFF);

  /// Calibrated semantic tones for network probe diagnostics (`>= 4.5:1`).
  Color get networkProbeDnsWarning => warning;
  ({Color background, Color foreground}) get networkProbeSuccess =>
      (background: success, foreground: onSuccess);
  ({Color background, Color foreground}) get networkProbeWarning =>
      (background: warning, foreground: onWarning);
  ({Color background, Color foreground}) get networkProbeError =>
      (background: danger, foreground: onDanger);
  ({Color background, Color foreground}) get networkProbeEch =>
      (background: info, foreground: onInfo);
  ({Color background, Color foreground}) get networkProbeNoSni =>
      (background: accentFill, foreground: onAccent);
  ({Color background, Color foreground}) get networkProbeNeutral =>
      (background: textSecondary, foreground: surfaces.pageGallery);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ParfaitColorTokens &&
        other.brightness == brightness &&
        other.pureBlack == pureBlack &&
        other.surfaces == surfaces &&
        other.elevatedSurfaces == elevatedSurfaces &&
        other.textPrimary == textPrimary &&
        other.textSecondary == textSecondary &&
        other.textTertiary == textTertiary &&
        other.accentFill == accentFill &&
        other.onAccent == onAccent &&
        other.accentGraphic == accentGraphic &&
        other.accentText == accentText &&
        other.accentSoft == accentSoft &&
        other.accentSoftBorder == accentSoftBorder &&
        other.bookmarked == bookmarked &&
        other.success == success &&
        other.onSuccess == onSuccess &&
        other.successSoft == successSoft &&
        other.warning == warning &&
        other.onWarning == onWarning &&
        other.warningSoft == warningSoft &&
        other.danger == danger &&
        other.onDanger == onDanger &&
        other.dangerSoft == dangerSoft &&
        other.info == info &&
        other.onInfo == onInfo &&
        other.infoSoft == infoSoft &&
        other.hoverOverlay == hoverOverlay &&
        other.pressOverlay == pressOverlay &&
        other.focusRing == focusRing &&
        other.divider == divider &&
        other.specularBorder == specularBorder &&
        other.scrim == scrim;
  }

  @override
  int get hashCode => Object.hashAll([
    brightness,
    pureBlack,
    surfaces,
    elevatedSurfaces,
    textPrimary,
    textSecondary,
    textTertiary,
    accentFill,
    onAccent,
    accentGraphic,
    accentText,
    accentSoft,
    accentSoftBorder,
    bookmarked,
    success,
    onSuccess,
    successSoft,
    warning,
    onWarning,
    warningSoft,
    danger,
    onDanger,
    dangerSoft,
    info,
    onInfo,
    infoSoft,
    hoverOverlay,
    pressOverlay,
    focusRing,
    divider,
    specularBorder,
    scrim,
  ]);
}

/// Pure Dart HCT + WCAG contrast color synthesizer (`THEME-05/06/18`).
abstract final class ParfaitColorEngine {
  static double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final bright = math.max(la, lb);
    final dark = math.min(la, lb);
    return (bright + 0.05) / (dark + 0.05);
  }

  static ParfaitColorTokens resolve({
    required Brightness brightness,
    bool pureBlack = false,
    AccentPalette accentPalette = AccentPalette.sakura,
    int? customAccentArgb,
    ThemeColorStyle colorStyle = ThemeColorStyle.vivid,
    Color? systemAccentSeed,
  }) {
    final dark = brightness == Brightness.dark;
    final rawSeed =
        systemAccentSeed ??
        ParfaitPaletteSeeds.seedFor(
          accentPalette,
          customAccentArgb: customAccentArgb,
        );
    final rawHct = Hct.fromInt(rawSeed.toARGB32());
    final isMono =
        colorStyle == ThemeColorStyle.monochrome ||
        (systemAccentSeed == null && accentPalette == AccentPalette.monochrome);

    final baseSurfaces = _buildSurfaces(
      dark: dark,
      pureBlack: pureBlack,
      hue: rawHct.hue,
      tinted: colorStyle == ThemeColorStyle.tinted && !isMono,
      elevated: false,
    );
    final elevatedSurfaces = dark
        ? _buildSurfaces(
            dark: true,
            pureBlack: pureBlack,
            hue: rawHct.hue,
            tinted: colorStyle == ThemeColorStyle.tinted && !isMono,
            elevated: true,
          )
        : baseSurfaces;

    final targetChroma = isMono
        ? 0.0
        : switch (colorStyle) {
            ThemeColorStyle.soft => math.min(rawHct.chroma * 0.62, 34.0),
            ThemeColorStyle.vivid ||
            ThemeColorStyle.tinted => math.max(rawHct.chroma, 42.0),
            ThemeColorStyle.monochrome => 0.0,
          };

    final (accentFill, onAccent) = _solveFillAndInk(
      hue: rawHct.hue,
      chroma: targetChroma,
      dark: dark,
      isMono: isMono,
    );

    final allSurfaces = [
      baseSurfaces.pageGallery,
      baseSurfaces.pageGrouped,
      baseSurfaces.group,
      baseSurfaces.inset,
      baseSurfaces.insetDeep,
      baseSurfaces.floating,
      if (dark) ...[
        elevatedSurfaces.group,
        elevatedSurfaces.inset,
        elevatedSurfaces.insetDeep,
        elevatedSurfaces.floating,
      ],
    ];

    final accentGraphic = _solveAgainstSurfaces(
      hue: rawHct.hue,
      chroma: isMono ? 0.0 : math.max(targetChroma, 44.0),
      initialTone: isMono ? (dark ? 88.0 : 22.0) : (dark ? 76.0 : 54.0),
      dark: dark,
      backgrounds: allSurfaces,
      minRatio: 3.1,
    );

    final accentText = _solveAgainstSurfaces(
      hue: rawHct.hue,
      chroma: targetChroma,
      initialTone: isMono ? (dark ? 92.0 : 16.0) : (dark ? 80.0 : 44.0),
      dark: dark,
      backgrounds: allSurfaces,
      minRatio: 4.6,
    );

    final textPrimary = dark
        ? const Color(0xFFF5F6F8)
        : const Color(0xFF16181D);
    final textSecondary = dark
        ? const Color(0xFFA8AEB9)
        : const Color(0xFF5A606E);
    final textTertiary = textPrimary.withValues(alpha: dark ? 0.58 : 0.62);

    final danger = dark ? const Color(0xFFFF7A7A) : const Color(0xFFCF2E3B);
    final onDanger = dark ? const Color(0xFF3E050A) : const Color(0xFFFFFFFF);
    final success = dark ? const Color(0xFF5AD49A) : const Color(0xFF178754);
    final onSuccess = dark ? const Color(0xFF04301D) : const Color(0xFFFFFFFF);
    final warning = dark ? const Color(0xFFFFBE5C) : const Color(0xFFB05D00);
    final onWarning = dark ? const Color(0xFF3A1E00) : const Color(0xFFFFFFFF);
    final info = dark ? const Color(0xFF7BB3FF) : const Color(0xFF1D6CE0);
    final onInfo = dark ? const Color(0xFF062149) : const Color(0xFFFFFFFF);

    return ParfaitColorTokens(
      brightness: brightness,
      pureBlack: dark && pureBlack,
      surfaces: baseSurfaces,
      elevatedSurfaces: elevatedSurfaces,
      textPrimary: textPrimary,
      textSecondary: textSecondary,
      textTertiary: textTertiary,
      accentFill: accentFill,
      onAccent: onAccent,
      accentGraphic: accentGraphic,
      accentText: accentText,
      accentSoft: accentGraphic.withValues(alpha: dark ? 0.18 : 0.12),
      accentSoftBorder: accentText.withValues(alpha: dark ? 0.30 : 0.22),
      bookmarked: const Color(0xFFFF4060),
      success: success,
      onSuccess: onSuccess,
      successSoft: success.withValues(alpha: dark ? 0.18 : 0.12),
      warning: warning,
      onWarning: onWarning,
      warningSoft: warning.withValues(alpha: dark ? 0.18 : 0.13),
      danger: danger,
      onDanger: onDanger,
      dangerSoft: danger.withValues(alpha: dark ? 0.18 : 0.12),
      info: info,
      onInfo: onInfo,
      infoSoft: info.withValues(alpha: dark ? 0.18 : 0.12),
      hoverOverlay: textPrimary.withValues(alpha: dark ? 0.10 : 0.075),
      pressOverlay: textPrimary.withValues(alpha: dark ? 0.16 : 0.115),
      focusRing: accentGraphic,
      divider: textPrimary.withValues(alpha: dark ? 0.09 : 0.075),
      specularBorder: dark ? const Color(0x16FFFFFF) : const Color(0x12000000),
      scrim: Color(dark ? 0x99000000 : 0x66000000),
    );
  }

  static ParfaitSurfaceSet _buildSurfaces({
    required bool dark,
    required bool pureBlack,
    required double hue,
    required bool tinted,
    required bool elevated,
  }) {
    if (!tinted) {
      if (!dark) {
        return const ParfaitSurfaceSet(
          pageGallery: Color(0xFFFAFAFA),
          pageGrouped: Color(0xFFF2F3F5),
          group: Color(0xFFFFFFFF),
          inset: Color(0xFFF0F0F2),
          insetDeep: Color(0xFFE6E6EA),
          floating: Color(0xFFFFFFFF),
        );
      }
      if (pureBlack) {
        return elevated
            ? const ParfaitSurfaceSet(
                pageGallery: Color(0xFF0C0C0E),
                pageGrouped: Color(0xFF0C0C0E),
                group: Color(0xFF1E1E21),
                inset: Color(0xFF29292D),
                insetDeep: Color(0xFF36363A),
                floating: Color(0xFF2F2F33),
              )
            : const ParfaitSurfaceSet(
                pageGallery: Color(0xFF000000),
                pageGrouped: Color(0xFF000000),
                group: Color(0xFF161618),
                inset: Color(0xFF222225),
                insetDeep: Color(0xFF2F2F33),
                floating: Color(0xFF28282C),
              );
      }
      return elevated
          ? const ParfaitSurfaceSet(
              pageGallery: Color(0xFF17171A),
              pageGrouped: Color(0xFF17171A),
              group: Color(0xFF27272B),
              inset: Color(0xFF323236),
              insetDeep: Color(0xFF3E3E42),
              floating: Color(0xFF38383C),
            )
          : const ParfaitSurfaceSet(
              pageGallery: Color(0xFF0E0E10),
              pageGrouped: Color(0xFF0E0E10),
              group: Color(0xFF1F1F22),
              inset: Color(0xFF2A2A2E),
              insetDeep: Color(0xFF36363A),
              floating: Color(0xFF303034),
            );
    }

    Color tone(double t, double chroma) {
      var c = chroma.clamp(0.0, kParfaitTintedSurfaceMaxChroma);
      var argb = Hct.from(hue, c, t).toInt();
      // Guard against 8-bit sRGB rounding pushing dark blue-slate tones above
      // the hard HCT chroma ceiling.
      while (c > 0.0 &&
          Hct.fromInt(argb).chroma > kParfaitTintedSurfaceMaxChroma) {
        c = math.max(0.0, c - 1.0);
        argb = Hct.from(hue, c, t).toInt();
      }
      return Color(argb);
    }

    if (!dark) {
      return ParfaitSurfaceSet(
        pageGallery: tone(98.5, 2.0),
        pageGrouped: tone(95.0, 5.5),
        group: tone(99.2, 2.5),
        inset: tone(94.0, 6.5),
        insetDeep: tone(90.5, 7.5),
        floating: tone(99.5, 2.0),
      );
    }
    if (pureBlack) {
      return elevated
          ? ParfaitSurfaceSet(
              pageGallery: tone(3.5, 4.0),
              pageGrouped: tone(3.5, 4.0),
              group: tone(11.5, 6.0),
              inset: tone(16.5, 7.0),
              insetDeep: tone(22.5, 8.0),
              floating: tone(19.5, 7.0),
            )
          : ParfaitSurfaceSet(
              pageGallery: const Color(0xFF000000),
              pageGrouped: const Color(0xFF000000),
              group: tone(7.5, 5.5),
              inset: tone(13.5, 6.5),
              insetDeep: tone(19.5, 7.5),
              floating: tone(16.5, 6.5),
            );
    }
    return elevated
        ? ParfaitSurfaceSet(
            pageGallery: tone(8.0, 5.0),
            pageGrouped: tone(8.0, 5.0),
            group: tone(16.0, 7.0),
            inset: tone(21.0, 7.5),
            insetDeep: tone(26.0, 8.0),
            floating: tone(23.5, 7.5),
          )
        : ParfaitSurfaceSet(
            pageGallery: tone(4.5, 4.5),
            pageGrouped: tone(4.5, 4.5),
            group: tone(12.0, 6.5),
            inset: tone(17.0, 7.5),
            insetDeep: tone(23.0, 8.0),
            floating: tone(20.0, 7.0),
          );
  }

  static (Color fill, Color ink) _solveFillAndInk({
    required double hue,
    required double chroma,
    required bool dark,
    required bool isMono,
  }) {
    if (isMono) {
      return dark
          ? (const Color(0xFFF0F2F5), const Color(0xFF14161A))
          : (const Color(0xFF1C1F26), const Color(0xFFFFFFFF));
    }
    if (dark) {
      final ink = Color(Hct.from(hue, math.min(chroma, 36.0), 12.0).toInt());
      var tone = 78.0;
      var fill = Color(Hct.from(hue, chroma, tone).toInt());
      while (contrastRatio(ink, fill) < 4.6 && tone < 94.0) {
        tone = math.min(94.0, tone + 1.5);
        fill = Color(Hct.from(hue, chroma, tone).toInt());
      }
      return (fill, ink);
    }
    const ink = Color(0xFFFFFFFF);
    var tone = 48.0;
    var fill = Color(Hct.from(hue, chroma, tone).toInt());
    while (contrastRatio(ink, fill) < 4.6 && tone > 18.0) {
      tone = math.max(18.0, tone - 1.0);
      fill = Color(Hct.from(hue, chroma, tone).toInt());
    }
    return (fill, ink);
  }

  static Color _solveAgainstSurfaces({
    required double hue,
    required double chroma,
    required double initialTone,
    required bool dark,
    required List<Color> backgrounds,
    required double minRatio,
  }) {
    var tone = initialTone;
    var candidate = Color(Hct.from(hue, chroma, tone).toInt());
    for (var i = 0; i < 60; i++) {
      final passesAll = backgrounds.every(
        (bg) => contrastRatio(candidate, bg) >= minRatio,
      );
      if (passesAll) return candidate;
      tone = (tone + (dark ? 1.5 : -1.5)).clamp(8.0, 96.0);
      candidate = Color(Hct.from(hue, chroma, tone).toInt());
      if (tone <= 8.0 || tone >= 96.0) break;
    }
    return candidate;
  }
}
