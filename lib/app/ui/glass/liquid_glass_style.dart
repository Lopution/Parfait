import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import '../tokens/parfait_color_engine.dart';

/// Hairline width in dp (`kLine` in `shaders/liquid_glass.frag`).
const double kGlassHairlineWidth = 0.67;

/// Outer rim reach in dp (`kPartReach`, past `kLine + kRimTail` in shader).
const double kGlassRimReach = 10.0;

/// Superellipse-to-circle corner inset gap share (`kCornerGap` in shader).
const double kGlassCornerGap = 0.03;

const _shineAround = [
  (along: 1.53, down: 0.0, lit: 0.68),
  (along: 1.0, down: 0.0, lit: 0.48),
  (along: 0.3, down: 0.3, lit: 0.38),
  (along: 0.0, down: 1.0, lit: 0.17),
  (along: 0.0, down: 1.5, lit: 0.07),
  (along: 0.0, down: 2.0, lit: 0.03),
];

const _shineBands = [
  (depth: 0.0, width: 1 / 3, lit: 1.0),
  (depth: 1 / 3, width: 1 / 3, lit: 0.7),
  (depth: 2 / 3, width: 1 / 3, lit: 0.47),
  (depth: 1.0, width: 2 / 3, lit: 0.18),
  (depth: 5 / 3, width: 2 / 3, lit: 0.12),
  (depth: 7 / 3, width: 2 / 3, lit: 0.085),
  (depth: 3.0, width: 2 / 3, lit: 0.065),
  (depth: 11 / 3, width: 2 / 3, lit: 0.045),
  (depth: 13 / 3, width: 2 / 3, lit: 0.035),
];

const _shineSlots = 12;

/// Maximum depth in dp reached by [LiquidGlassRim] shine bands.
final double kGlassShineMaxDepth =
    _shineBands.last.depth + _shineBands.last.width;

/// Zero-filled uniform slice for panes without a [LiquidGlassRim].
final List<double> kGlassNoShine = List<double>.unmodifiable(
  List<double>.filled(2 * (_shineAround.length + 2) + 2 * _shineSlots, 0),
);

const _darkGlassTintOverCard = 7.0;
const _darkBannerTintOverCard = 18.0;
const _bannerFillAlpha = 0.8;
const _transparent = Color(0x00000000);
const _black = Color(0xFF000000);
const _white = Color(0xFFFFFFFF);

final _shiftedTints = <(int, double), Color>{};

Color _shiftColorTone(Color base, double delta) {
  final argb = base.toARGB32();
  final key = (argb, delta);
  if (_shiftedTints.length > 16) {
    _shiftedTints.clear();
  }
  return _shiftedTints.putIfAbsent(key, () {
    final hct = Hct.fromInt(argb);
    final shifted = Hct.from(
      hct.hue,
      hct.chroma,
      (hct.tone + delta).clamp(0.0, 100.0),
    ).toInt();
    return Color(shifted);
  });
}

/// Dark-mode glass base tint: HCT tone +7 over [ParfaitSurfaceSet.group].
Color darkGlassTint(ParfaitColorTokens colors) =>
    _shiftColorTone(colors.surfaces.group, _darkGlassTintOverCard);

/// Translucent control/field fill over glass (13% black light / white dark).
Color glassFillOf(ParfaitColorTokens colors) =>
    (colors.brightness == Brightness.dark ? _white : _black).withValues(
      alpha: 0.13,
    );

/// Single wide iOS 27 drop shadow for menus and alerts (glass or solid).
List<BoxShadow> glassMenuShadows(
  ParfaitColorTokens colors, [
  double depth = 1,
]) {
  final strength = colors.brightness == Brightness.dark ? 1.5 : 1.0;
  return [
    BoxShadow(
      color: _black.withValues(alpha: 0.118 * strength * depth),
      blurRadius: 29,
      offset: const Offset(0, 8),
    ),
  ];
}

/// Optical parameters of a liquid glass pane, in logical dp.
///
/// The shader shrinks [bevel] and [refraction] to fit small panes so buttons
/// bend proportionally to bars. Under Parfait's `standard` tier, [toStandard]
/// collapses dual-slot haze into single-pass blur and disables dispersion.
@immutable
class LiquidGlassStyle {
  const LiquidGlassStyle({
    required this.tint,
    this.contrast = 0,
    this.blur = 2.5,
    this.haze = 0,
    this.hazeBlur = 0,
    this.refraction = 60,
    this.bevel = 20,
    this.saturation = 1.5,
    this.brightness = 1,
    this.rim = 0.6,
    this.rimWidth = 1.3,
    this.rimTail = 0,
    this.rimFocus = 0,
    this.rimAdded = 0,
    this.endShade = 0,
    this.dispersion = 0,
    this.ground = _black,
    this.rimBlur = 0,
    this.hairline = 0,
    this.hairlineSide,
  });

  factory LiquidGlassStyle.regular(ParfaitColorTokens colors) {
    final dark = colors.brightness == Brightness.dark;
    return dark
        ? LiquidGlassStyle(
            tint: darkGlassTint(colors).withValues(alpha: 0.62),
            contrast: -0.4,
            saturation: 2.84,
            rim: 0.28,
            rimWidth: 1.2,
            rimTail: 0.17,
            rimFocus: 1,
            rimAdded: 0.38,
            hairlineSide: 0.75,
          )
        : const LiquidGlassStyle(
            tint: Color(0x8AFDFDFD),
            contrast: 0.4,
            saturation: 2.08,
            rim: 0.28,
            rimWidth: 1.2,
            rimTail: 0.17,
            rimFocus: 1,
            rimAdded: 0.38,
            hairline: 0.25,
            hairlineSide: 0.75,
          );
  }

  factory LiquidGlassStyle.pill(ParfaitColorTokens colors) {
    final dark = colors.brightness == Brightness.dark;
    return dark
        ? LiquidGlassStyle(
            tint: darkGlassTint(colors).withValues(alpha: 0.48),
            contrast: -0.4,
            blur: 0,
            haze: 0.72,
            hazeBlur: 15.6,
            saturation: 1.925,
            rim: 0.35,
          )
        : const LiquidGlassStyle(
            tint: Color(0x93F4F4F4),
            contrast: 0.4,
            blur: 0,
            haze: 0.72,
            hazeBlur: 15.6,
            saturation: 2.1,
            hairline: 0.35,
          );
  }

  /// iOS 27 notification banner glass; optional semantic [fill] tints at 80%.
  factory LiquidGlassStyle.banner(ParfaitColorTokens colors, {Color? fill}) {
    final dark = colors.brightness == Brightness.dark;
    final regular = LiquidGlassStyle.regular(colors);
    return LiquidGlassStyle(
      tint:
          fill?.withValues(alpha: _bannerFillAlpha) ??
          (dark
              ? _shiftColorTone(
                  colors.surfaces.group,
                  _darkBannerTintOverCard,
                ).withValues(alpha: 0.42)
              : const Color(0x86F9F9F9)),
      blur: 0,
      haze: 0.72,
      hazeBlur: 15.6,
      saturation: dark ? 1.925 : 2.1,
      rim: regular.rim,
      rimWidth: regular.rimWidth,
      rimTail: regular.rimTail,
      rimFocus: regular.rimFocus,
      rimAdded: regular.rimAdded,
      hairline: regular.hairline,
      hairlineSide: regular.hairlineSide,
    );
  }

  /// Thicker glass for menus; pairs with [LiquidGlassRim.menu].
  factory LiquidGlassStyle.menu(ParfaitColorTokens colors) {
    final dark = colors.brightness == Brightness.dark;
    return dark
        ? LiquidGlassStyle(
            tint: darkGlassTint(colors).withValues(alpha: 0.63),
            contrast: -0.53,
            blur: 12,
            saturation: 1.75,
            brightness: 1.8,
            rim: 0,
          )
        : LiquidGlassStyle(
            tint: colors.surfaces.floating.withValues(alpha: 0.55),
            blur: 12,
            saturation: 2,
            brightness: 1.1,
            rim: 0,
          );
  }

  /// iOS 27 touch-selection edit menu glass.
  factory LiquidGlassStyle.editMenu(ParfaitColorTokens colors) {
    final dark = colors.brightness == Brightness.dark;
    return dark
        ? const LiquidGlassStyle(
            tint: Color(0x85454545),
            contrast: -0.33,
            blur: 0,
            haze: 0.71,
            hazeBlur: 15.6,
            saturation: 1.8,
            brightness: 1.55,
            rim: 0.28,
            rimWidth: 1.2,
            rimTail: 0.17,
            rimFocus: 1,
            rimAdded: 0.38,
            hairlineSide: 0.75,
          )
        : const LiquidGlassStyle(
            tint: Color(0x85FFFFFF),
            blur: 0,
            haze: 0.71,
            hazeBlur: 15.6,
            saturation: 1.97,
            brightness: 0.98,
            rim: 0.28,
            rimWidth: 1.2,
            rimTail: 0.17,
            rimFocus: 1,
            rimAdded: 0.38,
            hairline: 0.25,
            hairlineSide: 0.75,
          );
  }

  /// Alert dialog glass (wider blur than [menu]); pairs with [LiquidGlassRim.alert].
  factory LiquidGlassStyle.alert(ParfaitColorTokens colors) =>
      LiquidGlassStyle.menu(colors).copyWith(blur: 16);

  /// Tinted glass control fill.
  factory LiquidGlassStyle.tinted(ParfaitColorTokens colors, Color color) {
    final dark = colors.brightness == Brightness.dark;
    return LiquidGlassStyle(
      tint: color.withValues(alpha: 0.82),
      saturation: 1.2,
      rim: dark ? 0.14 : 0.2,
      rimWidth: 1.2,
      rimTail: 0.17,
      rimFocus: 1,
      rimAdded: 0.38,
      hairline: dark ? 0 : 0.34,
      hairlineSide: dark ? 0.73 : 0.5,
    );
  }

  /// Clear outward-refracting raised selection lens (dock platter / switch thumb).
  factory LiquidGlassStyle.lens(ParfaitColorTokens colors) {
    final dark = colors.brightness == Brightness.dark;
    return LiquidGlassStyle(
      tint: _transparent,
      blur: 0,
      refraction: -4.3,
      bevel: 5.5,
      saturation: 1,
      brightness: dark ? 1.33 : 1,
      rim: dark ? 0.3 : 0.6,
      rimWidth: 1.1,
      endShade: 0.045,
      dispersion: 6.5,
      rimBlur: 1.5,
      hairline: 0.42,
    );
  }

  /// Companion optical profile for content magnified under a lifted lens.
  factory LiquidGlassStyle.lensContent(ParfaitColorTokens colors) {
    final dark = colors.brightness == Brightness.dark;
    return LiquidGlassStyle(
      tint: _transparent,
      blur: 0,
      refraction: 14,
      bevel: 11.2,
      saturation: 1,
      brightness: dark ? 1.33 : 1,
      rim: 0,
      dispersion: 3.6,
      rimBlur: 2.5,
    );
  }

  final Color tint;

  /// How far [tint] thickens over much darker (or when negative, much lighter)
  /// content behind the pane.
  final double contrast;
  final double blur;

  /// Share of backdrop seen through [hazeBlur] rather than [blur].
  final double haze;
  final double hazeBlur;

  /// Negative for a raised lens bending outward all around its rim.
  final double refraction;
  final double bevel;
  final double saturation;
  final double brightness;

  final double rim;
  final double rimWidth;
  final double rimTail;

  /// `0` dims [rim] round rounded ends like a tab bar; `1` like iOS 27 controls.
  final double rimFocus;

  /// Share of [rim] added as light rather than screened toward white.
  final double rimAdded;

  final double endShade;
  final double dispersion;

  /// Opaque fallback ground color where dispersion reaches past isolated content.
  final Color ground;

  final double rimBlur;
  final double hairline;
  final double? hairlineSide;

  double get effectiveHairlineSide => hairlineSide ?? hairline;

  /// Converts to Parfait's `standard` tier: collapses dual-slot haze into
  /// single-pass blur (`hazeBlur`) and zeroes chromatic dispersion.
  LiquidGlassStyle toStandard() {
    if (haze == 0 && dispersion == 0) {
      return this;
    }
    return copyWith(
      blur: haze > 0 ? hazeBlur : blur,
      haze: 0,
      hazeBlur: 0,
      dispersion: 0,
    );
  }

  /// Eases in from bare air by scaling refraction, tint, frost, and highlights.
  LiquidGlassStyle scale(double t) {
    final amount = t.clamp(0.0, 1.0);
    return copyWith(
      tint: tint.withValues(alpha: tint.a * amount),
      contrast: contrast * amount,
      blur: blur * amount,
      haze: haze * amount,
      refraction: refraction * amount,
      saturation: 1 + (saturation - 1) * amount,
      brightness: 1 + (brightness - 1) * amount,
      rim: rim * amount,
      endShade: endShade * amount,
      dispersion: dispersion * amount,
      rimBlur: rimBlur * amount,
      hairline: hairline * amount,
      hairlineSide: hairlineSide == null ? null : hairlineSide! * amount,
    );
  }

  LiquidGlassStyle copyWith({
    Color? tint,
    double? contrast,
    double? blur,
    double? haze,
    double? hazeBlur,
    double? refraction,
    double? bevel,
    double? saturation,
    double? brightness,
    double? rim,
    double? rimWidth,
    double? rimTail,
    double? rimFocus,
    double? rimAdded,
    double? endShade,
    double? dispersion,
    Color? ground,
    double? rimBlur,
    double? hairline,
    double? hairlineSide,
  }) => LiquidGlassStyle(
    tint: tint ?? this.tint,
    contrast: contrast ?? this.contrast,
    blur: blur ?? this.blur,
    haze: haze ?? this.haze,
    hazeBlur: hazeBlur ?? this.hazeBlur,
    refraction: refraction ?? this.refraction,
    bevel: bevel ?? this.bevel,
    saturation: saturation ?? this.saturation,
    brightness: brightness ?? this.brightness,
    rim: rim ?? this.rim,
    rimWidth: rimWidth ?? this.rimWidth,
    rimTail: rimTail ?? this.rimTail,
    rimFocus: rimFocus ?? this.rimFocus,
    rimAdded: rimAdded ?? this.rimAdded,
    endShade: endShade ?? this.endShade,
    dispersion: dispersion ?? this.dispersion,
    ground: ground ?? this.ground,
    rimBlur: rimBlur ?? this.rimBlur,
    hairline: hairline ?? this.hairline,
    hairlineSide: hairlineSide ?? this.hairlineSide,
  );

  static LiquidGlassStyle lerp(
    LiquidGlassStyle a,
    LiquidGlassStyle b,
    double t,
  ) {
    double between(double x, double y) => ui.lerpDouble(x, y, t)!;
    return LiquidGlassStyle(
      tint: Color.lerp(a.tint, b.tint, t)!,
      contrast: between(a.contrast, b.contrast),
      blur: between(a.blur, b.blur),
      haze: between(a.haze, b.haze),
      hazeBlur: between(a.hazeBlur, b.hazeBlur),
      refraction: between(a.refraction, b.refraction),
      bevel: between(a.bevel, b.bevel),
      saturation: between(a.saturation, b.saturation),
      brightness: between(a.brightness, b.brightness),
      rim: between(a.rim, b.rim),
      rimWidth: between(a.rimWidth, b.rimWidth),
      rimTail: between(a.rimTail, b.rimTail),
      rimFocus: between(a.rimFocus, b.rimFocus),
      rimAdded: between(a.rimAdded, b.rimAdded),
      endShade: between(a.endShade, b.endShade),
      dispersion: between(a.dispersion, b.dispersion),
      ground: Color.lerp(a.ground, b.ground, t)!,
      rimBlur: between(a.rimBlur, b.rimBlur),
      hairline: between(a.hairline, b.hairline),
      hairlineSide: between(a.effectiveHairlineSide, b.effectiveHairlineSide),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassStyle &&
      other.tint == tint &&
      other.contrast == contrast &&
      other.blur == blur &&
      other.haze == haze &&
      other.hazeBlur == hazeBlur &&
      other.refraction == refraction &&
      other.bevel == bevel &&
      other.saturation == saturation &&
      other.brightness == brightness &&
      other.rim == rim &&
      other.rimWidth == rimWidth &&
      other.rimTail == rimTail &&
      other.rimFocus == rimFocus &&
      other.rimAdded == rimAdded &&
      other.endShade == endShade &&
      other.dispersion == dispersion &&
      other.ground == ground &&
      other.rimBlur == rimBlur &&
      other.hairline == hairline &&
      other.hairlineSide == hairlineSide;

  @override
  int get hashCode => Object.hash(
    tint,
    contrast,
    blur,
    haze,
    hazeBlur,
    refraction,
    bevel,
    saturation,
    brightness,
    rim,
    rimWidth,
    rimTail,
    rimFocus,
    rimAdded,
    endShade,
    dispersion,
    ground,
    rimBlur,
    hairline,
    hairlineSide,
  );
}

/// iOS 27 perimeter rim around menu and alert glass: an outer dark hairline
/// painted on the canvas and an additive top/bottom shine drawn in the shader.
@immutable
class LiquidGlassRim {
  const LiquidGlassRim({
    required this.side,
    required this.corner,
    required this.flat,
    required this.shine,
  });

  factory LiquidGlassRim.alert(ParfaitColorTokens colors) =>
      colors.brightness == Brightness.dark
      ? const LiquidGlassRim(side: 0.75, corner: 0.1, flat: 0.03, shine: 0.22)
      : const LiquidGlassRim(side: 0.35, corner: 0.22, flat: 0.12, shine: 0.16);

  factory LiquidGlassRim.menu(ParfaitColorTokens colors) =>
      colors.brightness == Brightness.dark
      ? const LiquidGlassRim(side: 0.27, corner: 0.1, flat: 0.02, shine: 0.22)
      : const LiquidGlassRim(side: 0.25, corner: 0.15, flat: 0.09, shine: 0.16);

  final double side;
  final double corner;
  final double flat;

  /// Added light strength (lifts dark and light panes alike).
  final double shine;

  LiquidGlassRim scale(double t) {
    final amount = t.clamp(0.0, 1.0);
    return LiquidGlassRim(
      side: side * amount,
      corner: corner * amount,
      flat: flat * amount,
      shine: shine * amount,
    );
  }

  /// Paints the outer dark hairline just outside [rect].
  void paintLine(Canvas canvas, Rect rect, double radius) {
    if (rect.isEmpty) {
      return;
    }
    final round = _roundOf(rect.size, radius);
    final shape = BorderRadius.all(
      Radius.circular(round),
    ).toRSuperellipse(rect);
    final across = math.min(round / rect.width, 0.4);
    Color dark(double alpha) => _black.withValues(alpha: alpha);
    canvas.drawRSuperellipse(
      shape.inflate(kGlassHairlineWidth * 0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = kGlassHairlineWidth
        ..shader = LinearGradient(
          colors: [
            dark(side),
            dark(corner),
            dark(flat),
            dark(flat),
            dark(corner),
            dark(side),
          ],
          stops: [0, across * 0.25, across, 1 - across, 1 - across * 0.25, 1],
        ).createShader(rect),
    );
  }

  /// Serializes `uShineTurns`, `uShineLit`, `uShineEnds`, and `uShineShares`.
  List<double> uniforms(Size size, double radius) {
    final turns = _turns(size, _roundOf(size, radius));
    final ends = [for (final band in _shineBands) band.depth + band.width];
    return [
      for (final (turn, _) in turns) turn,
      for (final (_, lit) in turns) shine * lit,
      for (var index = 0; index < _shineSlots; index++)
        ends[math.min(index, ends.length - 1)],
      for (var index = 0; index < _shineSlots; index++)
        index < _shineBands.length ? _shineBands[index].lit : 0.0,
    ];
  }

  /// Skia / fallback multi-band additive shine rings matching shader bands.
  void paintShine(Canvas canvas, Rect rect, double radius) {
    final round = _roundOf(rect.size, radius);
    final shape = BorderRadius.all(
      Radius.circular(round),
    ).toRSuperellipse(rect);
    final around = _sweepStops(rect.size, round);
    final stops = [for (final (stop, _) in around) stop];
    for (final band in _shineBands) {
      final alpha = shine * band.lit;
      // Even-odd ring avoids Impeller widening sub-pixel strokes.
      canvas.drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRSuperellipse(shape.deflate(band.depth))
          ..addRSuperellipse(shape.deflate(band.depth + band.width)),
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = SweepGradient(
            colors: [
              for (final (_, lit) in around)
                _white.withValues(alpha: math.min(alpha * lit, 1)),
            ],
            stops: stops,
          ).createShader(rect),
      );
    }
  }

  static double _roundOf(Size size, double radius) =>
      math.min(math.max(0.0, radius), size.shortestSide * 0.5);

  static List<(double, double)> _turns(Size size, double round) {
    final halfWidth = size.width * 0.5;
    final halfHeight = size.height * 0.5;
    final turns = [(0.0, 1.0)];
    for (final (:along, :down, :lit) in _shineAround) {
      final turn = math.atan2(
        halfWidth - math.min(along * round, halfWidth),
        halfHeight - math.min(down * round, halfHeight),
      );
      turns.add((math.max(turns.last.$1, turn), lit));
    }
    turns.add((math.pi * 0.5, 0));
    return turns;
  }

  static List<(double, double)> _sweepStops(Size size, double round) {
    final turns = _turns(size, round);
    const full = 2 * math.pi;
    return [
      for (final (turn, lit) in turns.reversed)
        ((math.pi * 0.5 - turn) / full, lit),
      for (final (turn, lit) in turns.skip(1))
        ((math.pi * 0.5 + turn) / full, lit),
      for (final (turn, lit) in turns.reversed.skip(1))
        ((math.pi * 1.5 - turn) / full, lit),
      for (final (turn, lit) in turns.skip(1))
        ((math.pi * 1.5 + turn) / full, lit),
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassRim &&
      other.side == side &&
      other.corner == corner &&
      other.flat == flat &&
      other.shine == shine;

  @override
  int get hashCode => Object.hash(side, corner, flat, shine);
}

/// Finger-origin specular glow cast across a pane: [strength] at [center],
/// falling off over [reach] to [wash] of it across the whole pane.
@immutable
class LiquidGlassGlow {
  const LiquidGlassGlow({
    required this.center,
    required this.reach,
    required this.strength,
    this.wash = 0,
  });

  static const none = LiquidGlassGlow(
    center: Offset.zero,
    reach: 1,
    strength: 0,
  );

  final Offset center;
  final double reach;
  final double strength;
  final double wash;

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassGlow &&
      other.center == center &&
      other.reach == reach &&
      other.strength == strength &&
      other.wash == wash;

  @override
  int get hashCode => Object.hash(center, reach, strength, wash);
}
