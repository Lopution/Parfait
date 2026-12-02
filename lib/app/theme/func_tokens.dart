import 'package:material_ui/material_ui.dart';

abstract final class FuncTokens {
  /// The brand pink, a cherry-blossom pink taken from Misono Mika's hair:
  /// fills (filled buttons, the follow button) under white text in both themes.
  static const Color primary = Color(0xFFE077A6);

  /// Light text accent (#A83B68, >= 4.6:1 across all six light neutral tiers)
  /// and dark hair-pink text accent (#EBA6C6, >= 6.7:1 across all dark tiers).
  static const Color lightAccent = Color(0xFFA83B68);
  static const Color darkAccent = Color(0xFFEBA6C6);

  /// Selection (`primaryContainer` / `onPrimaryContainer`): light sakura tint
  /// (#FBEAF1) under deep rose (#782447) on light; deep rose (#3D2230) under
  /// pale sakura (#FDE8F2) on dark.
  static const Color lightPrimaryContainer = Color(0xFFFBEAF1);
  static const Color lightOnPrimaryContainer = Color(0xFF782447);
  static const Color darkPrimaryContainer = Color(0xFF3D2230);
  static const Color darkOnPrimaryContainer = Color(0xFFFDE8F2);

  /// The accent on the inverse surface (a SnackBar's action).
  static const Color lightInversePrimary = darkAccent;
  static const Color darkInversePrimary = lightAccent;

  static const Color white = Color(0xFFFFFFFF);

  /// Pure neutral canvas, ink, and outline ladder (OKLCH C = 0) so artwork
  /// carries zero chromatic cast from the surrounding frame.
  static const Color darkBackground = Color(0xFF121212);
  static const Color darkText = Color(0xFFEDEDED);
  static const Color darkSubdued = Color(0xFF5A5A5E);
  static const Color darkTextSecondary = Color(0xFF9E9E9E);

  static const Color lightBackground = Color(0xFFFAFAFA);
  static const Color lightText = Color(0xFF1C1C1E);
  static const Color lightSubdued = Color(0x331C1C1E);
  static const Color lightTextSecondary = Color(0xFF5C5C60);

  static const Color transparent = Color(0x00000000);
  static const Color imageOverlay = Color(0x3DFFFFFF);

  /// Structural neutral hairlines for chrome borders, cards, overlays, and
  /// progress tracks.
  static const Color lightNeutralHairline = Color(0x14000000);
  static const Color darkNeutralHairline = Color(0x1AFFFFFF);

  /// Faint 1dp inner frame for light-theme artwork thumbnails and covers so
  /// white-ground illustrations hold a crisp edge on neutral paper.
  static const Color lightArtworkHairline = Color(0x14000000);
  static const Color darkArtworkHairline = transparent;

  /// Pure neutral six-tier surface container ladders (strictly monotonic).
  static const Color lightContainerLowest = Color(0xFFFFFFFF);
  static const Color lightContainerLow = Color(0xFFF4F4F4);
  static const Color lightContainer = Color(0xFFEEEEEE);
  static const Color lightContainerHigh = Color(0xFFE8E8E8);
  static const Color lightContainerHighest = Color(0xFFE1E1E1);
  static const Color darkContainerLowest = Color(0xFF0B0B0B);
  static const Color darkContainerLow = Color(0xFF181818);
  static const Color darkContainer = Color(0xFF1F1F1F);
  static const Color darkContainerHigh = Color(0xFF272727);
  static const Color darkContainerHighest = Color(0xFF303030);

  /// Pure black OLED dark ladder: pitch-black canvas (`#000000`) with widened
  /// neutral steps so cards, panels, and floats remain cleanly separated.
  static const Color darkPureBlackBackground = Color(0xFF000000);
  static const Color darkPureBlackContainerLowest = Color(0xFF000000);
  static const Color darkPureBlackContainerLow = Color(0xFF0F0F0F);
  static const Color darkPureBlackContainer = Color(0xFF171717);
  static const Color darkPureBlackContainerHigh = Color(0xFF212121);
  static const Color darkPureBlackContainerHighest = Color(0xFF2C2C2C);

  /// Inverted surface for transient chrome (SnackBar).
  static const Color lightInverseSurface = Color(0xFF222222);
  static const Color darkInverseSurface = Color(0xFFEDEDED);

  static const Color lightOnInverseSurface = Color(0xFFF5F5F5);
  static const Color darkOnInverseSurface = Color(0xFF1C1C1E);

  /// Neutral hairline dividers.
  static const Color darkDivider = darkNeutralHairline;
  static const Color lightDivider = lightNeutralHairline;

  /// Soft neutral bar and layer shadows.
  static const List<BoxShadow> lightBarShadow = [
    BoxShadow(color: Color(0x1A000000), offset: Offset(0, -1), blurRadius: 2),
    BoxShadow(color: Color(0x0A000000), offset: Offset(0, -1), blurRadius: 5),
  ];
  static const List<BoxShadow> darkBarShadow = [
    BoxShadow(color: Color(0x47000000), offset: Offset(0, -1), blurRadius: 2),
    BoxShadow(color: Color(0x29000000), offset: Offset(0, -1), blurRadius: 5),
  ];

  static const List<BoxShadow> lightLayerLift = [
    BoxShadow(color: Color(0x14000000), offset: Offset(0, 1), blurRadius: 3),
    BoxShadow(color: Color(0x1F000000), offset: Offset(0, 6), blurRadius: 20),
  ];
  static const List<BoxShadow> darkLayerLift = [
    BoxShadow(color: Color(0x66000000), offset: Offset(0, 1), blurRadius: 3),
    BoxShadow(color: Color(0x8C000000), offset: Offset(0, 8), blurRadius: 24),
  ];

  static const List<BoxShadow> lightCardLift = [
    BoxShadow(color: Color(0x0F000000), offset: Offset(0, 1), blurRadius: 2),
    BoxShadow(color: Color(0x0D000000), offset: Offset(0, 3), blurRadius: 10),
  ];
  static const List<BoxShadow> darkCardLift = [
    BoxShadow(color: Color(0x4D000000), offset: Offset(0, 1), blurRadius: 3),
  ];

  /// `colorScheme.shadow`.
  static const Color lightShadow = Color(0xFF000000);
  static const Color darkShadow = Color(0xFF000000);

  /// Scrim/overlay tone for dimming content under floating surfaces.
  static const Color surfaceOverlay = Color(0x52000000);

  /// Pills floating over artwork (page counters, load progress):
  /// dark enough that white glyphs keep 4.5:1 even over a pure white image.
  static const Color imageControl = Color(0x8C000000);
  static const Color onImageControl = white;

  /// A bookmarked heart and its burst: a state color, not the accent, so it
  /// stays under system colors and in both themes.
  static const Color bookmarked = Color(0xFFFF4060);

  /// Status tones: M3 tone 40 on the light theme, tone 80 on the dark.
  static const Color lightError = Color(0xFFBB1614);
  static const Color darkError = Color(0xFFFFB4A9);
  static const Color lightWarning = Color(0xFF964900);
  static const Color darkWarning = Color(0xFFFFB786);
  static const Color lightSuccess = Color(0xFF106D20);
  static const Color darkSuccess = Color(0xFF82DB7E);

  /// Text on the dark error fill: tone 20 of the same palette. White on
  /// tone 80 read at 1.7:1.
  static const Color darkOnError = Color(0xFF690003);

  static const Color networkProbeDnsWarning = Color(0xFFEF6C00);
  static const Color networkProbeSuccess = Color(0xFF388E3C);
  static const Color networkProbeWarning = Color(0xFFF57C00);
  static const Color networkProbeError = Color(0xFFD32F2F);
  static const Color networkProbeEch = Color(0xFF00796B);
  static const Color networkProbeNoSni = Color(0xFF303F9F);
  static const Color networkProbeNeutral = Color(0xFF616161);
}
