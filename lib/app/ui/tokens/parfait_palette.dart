import 'dart:ui' show Color;

import '../../../core/settings/theme_appearance_settings.dart';

/// Curated seed colors for Parfait's built-in accent palettes (`A3`).
///
/// Actual fill, graphic, and text accent roles are always derived dynamically
/// through `ParfaitColorEngine`'s HCT + WCAG solver so contrast guarantees
/// hold across every surface tier, brightness, and color style.
abstract final class ParfaitPaletteSeeds {
  /// Default cherry-blossom rose seed (heritage sakura recalibrated clean).
  static const Color sakura = Color(0xFFE55392);

  /// Vivid sapphire blue (FlClash-caliber crisp utility accent).
  static const Color azure = Color(0xFF2F7CF6);

  /// Warm tangerine amber.
  static const Color amber = Color(0xFFEB6E23);

  /// Crisp jade emerald.
  static const Color emerald = Color(0xFF159E76);

  /// Luminous periwinkle iris.
  static const Color iris = Color(0xFF6D56F0);

  /// Pure neutral graphite ink.
  static const Color monochrome = Color(0xFF2B2F36);

  /// Built-in swatches displayed in the Theme Settings palette strip.
  static const List<AccentPalette> presets = <AccentPalette>[
    AccentPalette.sakura,
    AccentPalette.azure,
    AccentPalette.amber,
    AccentPalette.emerald,
    AccentPalette.iris,
    AccentPalette.monochrome,
  ];

  static Color seedFor(AccentPalette palette, {int? customAccentArgb}) =>
      switch (palette) {
        AccentPalette.sakura => sakura,
        AccentPalette.azure => azure,
        AccentPalette.amber => amber,
        AccentPalette.emerald => emerald,
        AccentPalette.iris => iris,
        AccentPalette.monochrome => monochrome,
        AccentPalette.custom =>
          customAccentArgb != null
              ? Color(0xFF000000 | customAccentArgb)
              : sakura,
      };
}
