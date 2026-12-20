/// Theme appearance preferences persisted inside [AppSettings] and `.parfait`
/// backups. Pure Dart — zero Flutter/Material dependencies.
library;

/// Curated accent palette presets (`A3`).
enum AccentPalette {
  sakura,
  azure,
  amber,
  emerald,
  iris,
  monochrome,
  custom;

  static AccentPalette tryFromName(Object? value) {
    if (value is! String) return AccentPalette.sakura;
    for (final preset in values) {
      if (preset.name == value) return preset;
    }
    return AccentPalette.sakura;
  }
}

/// Surface and chroma styling applied by `ParfaitColorEngine`.
enum ThemeColorStyle {
  /// Pure neutral surfaces (`HCT C = 0`) with crisp accent — default so
  /// Pixiv artwork colors stay uncontaminated.
  vivid,

  /// Subtle accent wash in neutral surfaces (`HCT C <= 8` hard cap).
  tinted,

  /// Muted pastel accent on calm neutral surfaces.
  soft,

  /// High-contrast monochrome ink accent on neutral surfaces.
  monochrome;

  static ThemeColorStyle tryFromName(Object? value) {
    if (value is! String) return ThemeColorStyle.vivid;
    for (final style in values) {
      if (style.name == value) return style;
    }
    return ThemeColorStyle.vivid;
  }
}

/// Floating chrome translucency tier (`M4`, defaults to [none]).
enum GlassMaterialMode {
  none,
  standard;

  static GlassMaterialMode tryFromName(Object? value) {
    if (value is! String) return GlassMaterialMode.none;
    // Legacy backups/prefs that stored the retired 'ultra' tier fall back to
    // standard frosted glass rather than disabling glass outright (PREF-01).
    if (value == 'ultra') return GlassMaterialMode.standard;
    for (final mode in values) {
      if (mode.name == value) return mode;
    }
    return GlassMaterialMode.none;
  }
}

/// Home branch switch transition style (`M4`, defaults to [slide]).
enum TabTransitionStyle {
  slide,
  fade,
  none;

  static TabTransitionStyle tryFromName(Object? value) {
    if (value is! String) return TabTransitionStyle.slide;
    for (final style in values) {
      if (style.name == value) return style;
    }
    return TabTransitionStyle.slide;
  }
}

/// Immutable bundle of non-secret appearance settings serialized as flat
/// additive JSON keys inside [AppSettings] for seamless forward/backward
/// backup compatibility.
class ThemeAppearanceSettings {
  const ThemeAppearanceSettings({
    this.accentPalette = AccentPalette.sakura,
    this.customAccentArgb,
    this.colorStyle = ThemeColorStyle.vivid,
    this.glassMode = GlassMaterialMode.none,
    this.tabTransition = TabTransitionStyle.slide,
  });

  static const defaults = ThemeAppearanceSettings();

  final AccentPalette accentPalette;
  final int? customAccentArgb;
  final ThemeColorStyle colorStyle;
  final GlassMaterialMode glassMode;
  final TabTransitionStyle tabTransition;

  factory ThemeAppearanceSettings.fromJson(Map<String, dynamic> json) {
    final rawCustom = json['customAccentArgb'];
    final customArgb = rawCustom is int ? (0xFF000000 | rawCustom) : null;
    return ThemeAppearanceSettings(
      accentPalette: AccentPalette.tryFromName(json['accentPalette']),
      customAccentArgb: customArgb,
      colorStyle: ThemeColorStyle.tryFromName(json['themeColorStyle']),
      glassMode: GlassMaterialMode.tryFromName(json['glassMaterialMode']),
      tabTransition: TabTransitionStyle.tryFromName(json['tabTransitionStyle']),
    );
  }

  Map<String, Object?> toJsonFields() => <String, Object?>{
    'accentPalette': accentPalette.name,
    'customAccentArgb': customAccentArgb,
    'themeColorStyle': colorStyle.name,
    'glassMaterialMode': glassMode.name,
    'tabTransitionStyle': tabTransition.name,
  };

  static const _unset = Object();

  ThemeAppearanceSettings copyWith({
    AccentPalette? accentPalette,
    Object? customAccentArgb = _unset,
    ThemeColorStyle? colorStyle,
    GlassMaterialMode? glassMode,
    TabTransitionStyle? tabTransition,
  }) {
    return ThemeAppearanceSettings(
      accentPalette: accentPalette ?? this.accentPalette,
      customAccentArgb: identical(customAccentArgb, _unset)
          ? this.customAccentArgb
          : (customAccentArgb as int?) == null
          ? null
          : (0xFF000000 | (customAccentArgb as int)),
      colorStyle: colorStyle ?? this.colorStyle,
      glassMode: glassMode ?? this.glassMode,
      tabTransition: tabTransition ?? this.tabTransition,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ThemeAppearanceSettings &&
        other.accentPalette == accentPalette &&
        other.customAccentArgb == customAccentArgb &&
        other.colorStyle == colorStyle &&
        other.glassMode == glassMode &&
        other.tabTransition == tabTransition;
  }

  @override
  int get hashCode => Object.hash(
    accentPalette,
    customAccentArgb,
    colorStyle,
    glassMode,
    tabTransition,
  );
}
