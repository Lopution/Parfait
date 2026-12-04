import 'dart:ui' show Color;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
// dynamic_color 2.1.0 still returns the CorePalette type that
// material_color_utilities deprecated; its API has no replacement yet, so
// the one deprecated type stays until dynamic_color moves.
// ignore_for_file: deprecated_member_use
import 'package:material_color_utilities/material_color_utilities.dart'
    show CorePalette, Hct, SchemeTonalSpot;

/// The platform's accent color seeds, or null when it has none (Android below
/// 12, desktops without an accent colour).
///
/// Pure Dart + `dart:ui` + `material_color_utilities` — zero `material_ui`
/// dependency.
final systemColorSchemesProvider = FutureProvider<SystemColorSchemes?>((
  ref,
) async {
  // dynamic_color has no iOS implementation, so its channel throws
  // [MissingPluginException] there; that is "no system colours", not a
  // failure (iOS has no Material You palette).
  CorePalette? palette;
  try {
    palette = await DynamicColorPlugin.getCorePalette();
  } on MissingPluginException {
    palette = null;
  }
  if (palette != null) {
    return SystemColorSchemes(
      light: SystemAccentSeed(primary: Color(palette.primary.get(40))),
      dark: SystemAccentSeed(primary: Color(palette.primary.get(80))),
    );
  }
  Color? accent;
  try {
    accent = await DynamicColorPlugin.getAccentColor();
  } on MissingPluginException {
    accent = null;
  }
  if (accent == null) return null;
  return SystemColorSchemes.fromSeed(accent);
});

@immutable
class SystemAccentSeed {
  const SystemAccentSeed({required this.primary});

  final Color primary;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SystemAccentSeed && other.primary == primary;

  @override
  int get hashCode => primary.hashCode;
}

@immutable
class SystemColorSchemes {
  const SystemColorSchemes({required this.light, required this.dark});

  factory SystemColorSchemes.fromSeed(Color accent) {
    final seed = Hct.fromInt(accent.toARGB32());
    final lightScheme = SchemeTonalSpot(
      sourceColorHct: seed,
      isDark: false,
      contrastLevel: 0.0,
    );
    final darkScheme = SchemeTonalSpot(
      sourceColorHct: seed,
      isDark: true,
      contrastLevel: 0.0,
    );
    return SystemColorSchemes(
      light: SystemAccentSeed(
        primary: Color(lightScheme.primaryPalette.get(40)),
      ),
      dark: SystemAccentSeed(primary: Color(darkScheme.primaryPalette.get(80))),
    );
  }

  final SystemAccentSeed light;
  final SystemAccentSeed dark;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SystemColorSchemes && other.light == light && other.dark == dark;

  @override
  int get hashCode => Object.hash(light, dark);
}
